import { runDurableObjectAlarm, runInDurableObject } from "cloudflare:test";
import { env } from "cloudflare:workers";
import { signingBytes, toB64Url } from "@liso/contracts";
import { describe, expect, it } from "vitest";
import type { PairingDO } from "../src/durable/pairing.ts";
import { sha256B64 } from "../src/lib/crypto.ts";
import { b64, call, json, newAccount, openSocket, withTimeout } from "./helpers.ts";

async function codeMac(
  code: string,
  transcript: { pairing_id: string; kem: "xwing"; eph_pub_hash: string; platform: string },
) {
  const key = await crypto.subtle.importKey(
    "raw",
    new TextEncoder().encode(code),
    { name: "HMAC", hash: "SHA-256" },
    false,
    ["sign"],
  );
  return toB64Url(
    new Uint8Array(await crypto.subtle.sign("HMAC", key, signingBytes("pairing_code", transcript))),
  );
}

async function setup() {
  const approver = await newAccount();
  const eph = b64(1216, 42);
  const created = await json(
    call("/v1/pairing", {
      body: { kem: "xwing", eph_pub: eph, platform: "android", device_name: "Pixel" },
    }),
    201,
  );
  expect(created.pairing_id).toMatch(/^[0-9a-f]{64}$/);
  const transcript = {
    pairing_id: created.pairing_id,
    kem: "xwing" as const,
    eph_pub_hash: await sha256B64(eph),
    platform: "android",
  };
  const newDev = await openSocket(`/v1/pairing/${created.pairing_id}/ws`);
  newDev.send({ type: "hello_new", secret: created.secret });
  await newDev.next((m) => m.type === "hello_ok" && m.role === "new");
  const appr = await openSocket(`/v1/pairing/${created.pairing_id}/ws`);
  appr.send({ type: "hello_approver", token: approver.device.token });
  await appr.next((m) => m.type === "hello_ok" && m.role === "approver");
  return { approver, created, transcript, newDev, appr, eph };
}

describe("QR pairing (PLAN §5.3)", () => {
  it("relays the code proof, verifies, delivers the sealed grant, and wipes DO storage (S9c)", async () => {
    const { created, newDev, appr, transcript, eph } = await setup();
    const info = await appr.next((m) => m.type === "peer_info");
    expect(info).toMatchObject({
      kem: "xwing",
      eph_pub: eph,
      platform: "android",
      device_name: "Pixel",
    });
    await newDev.next((m) => m.type === "approver_joined");

    const code = "482913";
    newDev.send({ type: "code_proof", mac: await codeMac(code, transcript) });
    const proof = await appr.next((m) => m.type === "code_proof");
    expect(proof.mac).toBe(await codeMac(code, transcript)); // approver verifies locally
    appr.send({ type: "code_result", ok: true });
    expect(await newDev.next((m) => m.type === "code_verdict")).toMatchObject({ ok: true });
    appr.send({ type: "grant", sealed: b64(120, 5) });
    expect(await newDev.next((m) => m.type === "grant")).toMatchObject({ sealed: b64(120, 5) });
    expect(await newDev.next((m) => m.type === "closed")).toMatchObject({ reason: "completed" });
    await withTimeout(newDev.closed);
    await withTimeout(appr.closed);

    // S9c: closeAll wipes all storage (no permanent tombstone).
    const stub = env.PAIRING.get(env.PAIRING.idFromString(created.pairing_id));
    const remaining = await runInDurableObject(stub, async (_i: PairingDO, state) => {
      return (await state.storage.list()).size;
    });
    expect(remaining).toBe(0);
  });

  it("refuses a grant before verification and closes after 3 failed codes", async () => {
    const { newDev, appr, transcript } = await setup();
    appr.send({ type: "grant", sealed: b64(10) });
    expect(await appr.next((m) => m.type === "error")).toMatchObject({ code: "forbidden" });
    for (let i = 0; i < 3; i++) {
      newDev.send({ type: "code_proof", mac: await codeMac(`00000${i}`, transcript) });
      await appr.next((m) => m.type === "code_proof");
      appr.send({ type: "code_result", ok: false });
      expect(await newDev.next((m) => m.type === "code_verdict")).toMatchObject({
        ok: false,
        attempts_left: 2 - i,
      });
    }
    expect(await newDev.next((m) => m.type === "closed")).toMatchObject({
      reason: "attempts_exhausted",
    });
    await withTimeout(newDev.closed);
  });

  it("rejects a wrong secret, an unauthenticated approver, and expired sessions", async () => {
    const created = await json(
      call("/v1/pairing", { body: { kem: "xwing", eph_pub: b64(1216, 1), platform: "ios" } }),
      201,
    );
    const s = await openSocket(`/v1/pairing/${created.pairing_id}/ws`);
    s.send({ type: "hello_new", secret: b64(32, 0) });
    expect((await withTimeout(s.closed)).code).toBe(4401);
    const a = await openSocket(`/v1/pairing/${created.pairing_id}/ws`);
    a.send({ type: "hello_approver", token: "v1.nope.nope" });
    expect((await withTimeout(a.closed)).code).toBe(4401);

    const stub = env.PAIRING.get(env.PAIRING.idFromString(created.pairing_id));
    await runDurableObjectAlarm(stub);
    // S9c: alarm wipes all storage.
    const remaining = await runInDurableObject(stub, async (_i: PairingDO, state) => {
      return (await state.storage.list()).size;
    });
    expect(remaining).toBe(0);
    const late = await call(`/v1/pairing/${created.pairing_id}/ws`, {
      headers: { Upgrade: "websocket" },
    });
    expect(late.status).toBe(410);
    const bogus = await call(`/v1/pairing/${"0".repeat(64)}/ws`, {
      headers: { Upgrade: "websocket" },
    });
    expect(bogus.status).toBe(404);
  });

  it("expiry closes connected sockets", async () => {
    const { newDev, created } = await setup();
    await runDurableObjectAlarm(env.PAIRING.get(env.PAIRING.idFromString(created.pairing_id)));
    expect(await newDev.next((m) => m.type === "closed")).toMatchObject({ reason: "expired" });
  });

  it("refuses classical x25519 pairing", async () => {
    const res1 = await call("/v1/pairing", {
      body: { eph_pub: b64(32, 1), platform: "ios" },
    });
    expect(res1.status).toBe(400);
    const res2 = await call("/v1/pairing", {
      body: { kem: "x25519", eph_pub: b64(32, 1), platform: "ios" },
    });
    expect(res2.status).toBe(400);
  });

  it("approver-initiated offer pairing relays peer_info with join_mac, rejects a second join, and delivers the grant", async () => {
    // Unauthenticated offer is rejected.
    expect((await call("/v1/pairing/offer", { method: "POST" })).status).toBe(401);

    const acc = await newAccount();
    const offer = await json<{ pairing_id: string; expires_at: number }>(
      call("/v1/pairing/offer", { method: "POST", token: acc.device.token }),
      201,
    );

    const approver = await openSocket(`/v1/pairing/${offer.pairing_id}/ws`);
    approver.send({ type: "hello_approver", token: acc.device.token });
    expect(await approver.next((m) => m.type === "hello_ok")).toMatchObject({ role: "approver" });

    const joinMac = b64(32, 9);
    const ephPub = b64(1216, 4);
    const newDev = await openSocket(`/v1/pairing/${offer.pairing_id}/ws`);
    newDev.send({
      type: "hello_join",
      kem: "xwing",
      eph_pub: ephPub,
      platform: "ios",
      device_name: "iPhone",
      join_mac: joinMac,
    });
    expect(await newDev.next((m) => m.type === "hello_ok")).toMatchObject({ role: "new" });
    expect(await newDev.next((m) => m.type === "approver_joined")).toMatchObject({
      type: "approver_joined",
    });
    expect(await approver.next((m) => m.type === "peer_info")).toMatchObject({
      pairing_id: offer.pairing_id,
      kem: "xwing",
      eph_pub: ephPub,
      platform: "ios",
      device_name: "iPhone",
      join_mac: joinMac,
    });

    // A second device cannot hijack the offer session.
    const second = await openSocket(`/v1/pairing/${offer.pairing_id}/ws`);
    second.send({
      type: "hello_join",
      kem: "xwing",
      eph_pub: b64(1216, 5),
      platform: "android",
      join_mac: b64(32, 10),
    });
    expect((await withTimeout(second.closed)).code).toBe(4409);

    approver.send({ type: "code_result", ok: true });
    expect(await newDev.next((m) => m.type === "code_verdict")).toMatchObject({ ok: true });
    approver.send({ type: "grant", sealed: b64(96, 7) });
    expect(await newDev.next((m) => m.type === "grant")).toMatchObject({ sealed: b64(96, 7) });
    expect(await newDev.next((m) => m.type === "closed")).toMatchObject({ reason: "completed" });
  });
});
