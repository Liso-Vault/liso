import { runDurableObjectAlarm } from "cloudflare:test";
import { env } from "cloudflare:workers";
import { signingBytes, toB64Url } from "@liso/contracts";
import { describe, expect, it } from "vitest";
import { b64, call, json, newAccount, openSocket, withTimeout } from "./helpers.ts";

async function codeMac(
  code: string,
  transcript: { pairing_id: string; eph_pub: string; platform: string },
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
  const eph = b64(32, 42);
  const created = await json(
    call("/v1/pairing", { body: { eph_pub: eph, platform: "android", device_name: "Pixel" } }),
    201,
  );
  expect(created.pairing_id).toMatch(/^[0-9a-f]{64}$/);
  const transcript = { pairing_id: created.pairing_id, eph_pub: eph, platform: "android" };
  const newDev = await openSocket(`/v1/pairing/${created.pairing_id}/ws`);
  newDev.send({ type: "hello_new", secret: created.secret });
  await newDev.next((m) => m.type === "hello_ok" && m.role === "new");
  const appr = await openSocket(`/v1/pairing/${created.pairing_id}/ws`);
  appr.send({ type: "hello_approver", token: approver.device.token });
  await appr.next((m) => m.type === "hello_ok" && m.role === "approver");
  return { approver, created, transcript, newDev, appr, eph };
}

describe("QR pairing (PLAN §5.3)", () => {
  it("relays the code proof, verifies, and delivers the sealed grant", async () => {
    const { newDev, appr, transcript, eph } = await setup();
    const info = await appr.next((m) => m.type === "peer_info");
    expect(info).toMatchObject({ eph_pub: eph, platform: "android", device_name: "Pixel" });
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
      call("/v1/pairing", { body: { eph_pub: b64(32, 1), platform: "ios" } }),
      201,
    );
    const s = await openSocket(`/v1/pairing/${created.pairing_id}/ws`);
    s.send({ type: "hello_new", secret: b64(32, 0) });
    expect((await withTimeout(s.closed)).code).toBe(4401);
    const a = await openSocket(`/v1/pairing/${created.pairing_id}/ws`);
    a.send({ type: "hello_approver", token: "v1.nope.nope" });
    expect((await withTimeout(a.closed)).code).toBe(4401);

    await runDurableObjectAlarm(env.PAIRING.get(env.PAIRING.idFromString(created.pairing_id)));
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
});
