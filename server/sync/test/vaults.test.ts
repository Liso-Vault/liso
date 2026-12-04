import { createExecutionContext, runDurableObjectAlarm, runInDurableObject } from "cloudflare:test";
import { env } from "cloudflare:workers";
import { MutationBatchResponse, WS_CLOSE } from "@liso/contracts";
import { describe, expect, it } from "vitest";
import { createSyncApp } from "../src/app.ts";
import type { VaultDO } from "../src/durable/vault.ts";
import {
  type MemberAddContext,
  type PolicyDecision,
  UnrestrictedSelfHostPolicy,
} from "../src/hooks/policy.ts";
import {
  accountSocket,
  addDevice,
  BASE,
  b64,
  call,
  createVault,
  invite,
  json,
  mutation,
  newAccount,
  pqSign,
  sign,
  type TestAccount,
  v3SealedKey,
  withTimeout,
} from "./helpers.ts";

describe("records, conflicts and idempotency", () => {
  it("applies mutations, returns 409 with the server record on conflict", async () => {
    const acc = await newAccount();
    const vaultId = await createVault(acc);
    const first = MutationBatchResponse.parse(
      await json(
        call(`/v1/vaults/${vaultId}/mutations`, {
          token: acc.device.token,
          body: { mutations: [mutation("item1", 0)] },
        }),
        200,
      ),
    );
    expect(first.results[0]?.status).toBe("applied");
    expect(first.results[0]?.record).toMatchObject({ rev: 1, seq: 1, key_epoch: 1 });

    const stale = await json(
      call(`/v1/vaults/${vaultId}/mutations`, {
        token: acc.device.token,
        body: { mutations: [mutation("item1", 0, { ct: b64(10, 9) })] },
      }),
      409,
    );
    expect(stale.results[0]).toMatchObject({ status: "conflict", error: "rev_conflict" });
    expect(stale.results[0].record).toEqual(first.results[0]?.record);

    const mixed = await json(
      call(`/v1/vaults/${vaultId}/mutations`, {
        token: acc.device.token,
        body: { mutations: [mutation("item1", 1), mutation("item2", 5)] },
      }),
      409,
    );
    expect(mixed.results.map((r: any) => r.status)).toEqual(["applied", "conflict"]);
    expect(mixed.results[1].record).toBeNull();
    expect(mixed.seq).toBe(2);
  });

  it("is idempotent by mutation_id", async () => {
    const acc = await newAccount();
    const vaultId = await createVault(acc);
    const m = mutation("idem", 0);
    const a = await json(
      call(`/v1/vaults/${vaultId}/mutations`, {
        token: acc.device.token,
        body: { mutations: [m] },
      }),
      200,
    );
    const b = await json(
      call(`/v1/vaults/${vaultId}/mutations`, {
        token: acc.device.token,
        body: { mutations: [m] },
      }),
      200,
    );
    expect(b.results[0].replayed).toBe(true);
    expect(b.results[0].record).toEqual(a.results[0].record);
    const changes = await json(
      call(`/v1/vaults/${vaultId}/changes?since=0`, { token: acc.device.token }),
      200,
    );
    expect(changes.records).toHaveLength(1);
    expect(changes.current_seq).toBe(1);
  });

  it("serves the change feed with tombstones and pagination, plus revisions", async () => {
    const acc = await newAccount();
    const vaultId = await createVault(acc);
    const t = acc.device.token;
    await json(
      call(`/v1/vaults/${vaultId}/mutations`, {
        token: t,
        body: { mutations: [mutation("a", 0), mutation("b", 0), mutation("c", 0)] },
      }),
      200,
    );
    await json(
      call(`/v1/vaults/${vaultId}/mutations`, {
        token: t,
        body: { mutations: [mutation("a", 1, { del: true })] },
      }),
      200,
    );
    const p1 = await json(call(`/v1/vaults/${vaultId}/changes?since=0&limit=2`, { token: t }), 200);
    expect(p1.records.map((r: any) => r.record_id)).toEqual(["b", "c"]);
    expect(p1.has_more).toBe(true);
    const p2 = await json(
      call(`/v1/vaults/${vaultId}/changes?since=${p1.next_since}&limit=2`, { token: t }),
      200,
    );
    expect(p2.records).toHaveLength(1);
    expect(p2.records[0]).toMatchObject({ record_id: "a", rev: 2, ciphertext: null });
    expect(p2.records[0].deleted_at).toBeTypeOf("number");
    expect(p2.has_more).toBe(false);
    const revs = await json(call(`/v1/vaults/${vaultId}/records/a/revisions`, { token: t }), 200);
    expect(revs.revisions.map((r: any) => r.rev)).toEqual([2, 1]);
  });

  it("caps /changes pages by bytes and continues with has_more (S11c)", async () => {
    const acc = await newAccount();
    const vaultId = await createVault(acc);
    const t = acc.device.token;
    // 30 records of 200 KiB ciphertext (about 8 MiB of base64) in batches that fit the body cap.
    for (let batch = 0; batch < 3; batch++) {
      const mutations = Array.from({ length: 10 }, (_, i) =>
        mutation(`big-${batch}-${i}`, 0, { ct: b64(200 * 1024, i + 1) }),
      );
      await json(call(`/v1/vaults/${vaultId}/mutations`, { token: t, body: { mutations } }), 200);
    }
    const { CHANGES_PAGE_BYTES } = await import("../src/durable/vault.ts");
    let since = 0;
    let pages = 0;
    const seen = new Set<string>();
    for (;;) {
      const res = await call(`/v1/vaults/${vaultId}/changes?since=${since}`, { token: t });
      const text = await res.text();
      expect(res.status).toBe(200);
      expect(text.length).toBeLessThanOrEqual(CHANGES_PAGE_BYTES + 4096);
      const page = JSON.parse(text);
      expect(page.records.length).toBeGreaterThan(0);
      for (const r of page.records) seen.add(r.record_id);
      since = page.next_since;
      pages++;
      if (!page.has_more) break;
    }
    expect(pages).toBeGreaterThan(1);
    expect(seen.size).toBe(30);
    expect(since).toBe(30);
  });

  it("refuses stale key epochs, viewers and non-members", async () => {
    const owner = await newAccount();
    const viewer = await newAccount();
    const stranger = await newAccount();
    const vaultId = await createVault(owner);
    const r = await json(
      call(`/v1/vaults/${vaultId}/mutations`, {
        token: owner.device.token,
        body: { mutations: [mutation("x", 0, { epoch: 2 })] },
      }),
      409,
    );
    expect(r.results[0]).toMatchObject({ status: "rejected", error: "stale_key_epoch" });
    await json(invite(owner, vaultId, viewer, "viewer"), 201);
    await json(
      call(`/v1/vaults/${vaultId}/invites/accept`, { token: viewer.device.token, body: {} }),
      200,
    );
    const v = await json(
      call(`/v1/vaults/${vaultId}/mutations`, {
        token: viewer.device.token,
        body: { mutations: [mutation("x", 0)] },
      }),
      409,
    );
    expect(v.results[0]).toMatchObject({ status: "rejected", error: "forbidden" });
    await json(call(`/v1/vaults/${vaultId}/changes`, { token: viewer.device.token }), 200);
    expect(
      (await json(call(`/v1/vaults/${vaultId}/changes`, { token: stranger.device.token }), 403))
        .error.code,
    ).toBe("forbidden");
  });

  it("prunes revisions to the newest 20 and drops ones older than 90 days", async () => {
    const acc = await newAccount();
    const vaultId = await createVault(acc);
    for (let rev = 0; rev < 25; rev++) {
      await json(
        call(`/v1/vaults/${vaultId}/mutations`, {
          token: acc.device.token,
          body: { mutations: [mutation("hot", rev)] },
        }),
        200,
      );
    }
    await json(
      call(`/v1/vaults/${vaultId}/mutations`, {
        token: acc.device.token,
        body: { mutations: [mutation("cold", 0)] },
      }),
      200,
    );
    const stub = env.VAULT.get(env.VAULT.idFromName(vaultId));
    await runInDurableObject(stub, (_i: VaultDO, state) => {
      state.storage.sql.exec(
        "UPDATE record_revisions SET created_at = ? WHERE record_id = 'cold'",
        Date.now() - 91 * 86_400_000,
      );
    });
    expect(await runDurableObjectAlarm(stub)).toBe(true);
    const hot = await json(
      call(`/v1/vaults/${vaultId}/records/hot/revisions`, { token: acc.device.token }),
      200,
    );
    expect(hot.revisions).toHaveLength(20);
    expect(hot.revisions[0].rev).toBe(25);
    expect(hot.revisions.at(-1).rev).toBe(6);
    const cold = await json(
      call(`/v1/vaults/${vaultId}/records/cold/revisions`, { token: acc.device.token }),
      200,
    );
    expect(cold.revisions).toHaveLength(0);
    // the record itself is untouched
    await json(call(`/v1/vaults/${vaultId}/records/cold`, { token: acc.device.token }), 200);
  });
});

describe("AccountDO fan-out", () => {
  it("delivers vault_changed to every authenticated socket of every member", async () => {
    const owner = await newAccount();
    const phone = await addDevice(owner, "ios");
    const member = await newAccount();
    const vaultId = await createVault(owner);
    await json(invite(owner, vaultId, member), 201);
    await json(
      call(`/v1/vaults/${vaultId}/invites/accept`, { token: member.device.token, body: {} }),
      200,
    );

    const s1 = await accountSocket(owner);
    const s2 = await accountSocket(owner, phone);
    const s3 = await accountSocket(member);
    await json(
      call(`/v1/vaults/${vaultId}/mutations`, {
        token: owner.device.token,
        body: { mutations: [mutation("live", 0)] },
      }),
      200,
    );
    for (const s of [s1, s2, s3]) {
      const ev = await s.next((m) => m.type === "vault_changed");
      expect(ev).toMatchObject({ vault_id: vaultId, seq: 1, pull: false });
      expect(ev.records[0].record_id).toBe("live");
    }
    // large batches send a pull hint instead of inline records
    const big = Array.from({ length: 3 }, (_, i) => mutation(`big${i}`, 0, { ct: b64(8000, i) }));
    await json(
      call(`/v1/vaults/${vaultId}/mutations`, {
        token: owner.device.token,
        body: { mutations: big },
      }),
      200,
    );
    const hint = await s1.next((m) => m.type === "vault_changed" && m.seq === 4);
    expect(hint).toMatchObject({ pull: true, records: [] });
    // ping/pong after auth
    s1.send({ type: "ping", id: "p1" });
    expect(await s1.next((m) => m.type === "pong")).toMatchObject({ id: "p1" });
    for (const s of [s1, s2, s3]) s.ws.close(1000);
  });

  it("closes sockets that do not authenticate first", async () => {
    const acc = await newAccount();
    const { openSocket } = await import("./helpers.ts");
    const s = await openSocket(
      `/v1/ws?account_id=${acc.accountId}&device_id=${acc.device.deviceId}`,
    );
    s.send({ type: "ping" });
    expect((await withTimeout(s.closed)).code).toBe(WS_CLOSE.authFailed);
    const s2 = await openSocket(
      `/v1/ws?account_id=${acc.accountId}&device_id=${acc.device.deviceId}`,
    );
    s2.send({ type: "auth", token: "v1.bad.token" });
    expect((await withTimeout(s2.closed)).code).toBe(WS_CLOSE.authFailed);
  });
});

describe("device revocation (PLAN §6.5)", () => {
  it("refuses a revoked device's live token on lookup, invite decline and sends (S5b)", async () => {
    const acc = await newAccount();
    const laptop = await addDevice(acc, "linux");
    const owner = await newAccount();
    const vaultId = await createVault(owner);
    await json(invite(owner, vaultId, acc), 201);
    const send = await json(
      call("/v1/sends", {
        token: acc.device.token,
        body: { ciphertext: "eyJ2IjoxLCJjdCI6ImFiY2QifQ", has_password: false, ttl_seconds: 3600 },
      }),
      201,
    );
    // Works before revocation.
    await json(call(`/v1/accounts/lookup?liso_id=${owner.lisoId}`, { token: laptop.token }), 200);

    await json(
      call(`/v1/devices/${laptop.deviceId}/revoke`, { token: acc.device.token, body: {} }),
      200,
    );
    const refused = async (res: Promise<Response>) =>
      expect((await json(res, 403)).error.code).toBe("device_revoked");
    await refused(call(`/v1/accounts/lookup?liso_id=${owner.lisoId}`, { token: laptop.token }));
    await refused(
      call(`/v1/accounts/lookup?account_id=${owner.accountId}`, { token: laptop.token }),
    );
    // An unknown id gets the same answer, so a revoked device learns nothing.
    await refused(
      call(`/v1/accounts/lookup?account_id=${crypto.randomUUID()}`, { token: laptop.token }),
    );
    await refused(call(`/v1/vaults/${vaultId}/invites/decline`, { token: laptop.token, body: {} }));
    await refused(
      call("/v1/sends", {
        token: laptop.token,
        body: { ciphertext: "eyJ2IjoxLCJjdCI6ImFiY2QifQ", has_password: false, ttl_seconds: 3600 },
      }),
    );
    await refused(call("/v1/sends", { token: laptop.token }));
    await refused(call(`/v1/sends/${send.id}`, { method: "DELETE", token: laptop.token }));

    // The invite is still pending and the send still exists; the active device can act.
    await json(
      call(`/v1/vaults/${vaultId}/invites/decline`, { token: acc.device.token, body: {} }),
      200,
    );
    await json(call(`/v1/sends/${send.id}`, { method: "DELETE", token: acc.device.token }), 200);
  });

  it("closes the socket with 4001, refuses writes and renewal", async () => {
    const acc = await newAccount();
    const laptop = await addDevice(acc, "linux");
    const vaultId = await createVault(acc);
    const sock = await accountSocket(acc, laptop);
    const watcher = await accountSocket(acc);

    const r = await json(
      call(`/v1/devices/${laptop.deviceId}/revoke`, { token: acc.device.token, body: {} }),
      200,
    );
    expect(r.device.revoked_at).toBeTypeOf("number");
    expect(await sock.next((m) => m.type === "device_revoked")).toMatchObject({
      device_id: laptop.deviceId,
    });
    expect((await withTimeout(sock.closed)).code).toBe(WS_CLOSE.deviceRevoked);
    expect(await watcher.next((m) => m.type === "device_revoked")).toMatchObject({
      device_id: laptop.deviceId,
    });

    // the still-valid access token can no longer write
    const w = await json(
      call(`/v1/vaults/${vaultId}/mutations`, {
        token: laptop.token,
        body: { mutations: [mutation("r", 0)] },
      }),
      403,
    );
    expect(w.error.code).toBe("device_revoked");
    expect((await json(call("/v1/account", { token: laptop.token }), 403)).error.code).toBe(
      "device_revoked",
    );

    // renewal is refused
    const { challenge, sign } = await import("./helpers.ts");
    const ch = await challenge();
    const sig = await sign(laptop.key, "auth", {
      challenge: ch,
      account_id: acc.accountId,
      device_id: laptop.deviceId,
    });
    const renew = await json(
      call("/v1/auth/session", {
        body: {
          account_id: acc.accountId,
          device_id: laptop.deviceId,
          challenge: ch,
          signature: sig,
          pq_signature: pqSign(laptop.pqKey, "auth", {
            challenge: ch,
            account_id: acc.accountId,
            device_id: laptop.deviceId,
          }),
        },
      }),
      403,
    );
    expect(renew.error.code).toBe("device_revoked");

    // reconnecting tells the device to wipe and closes with 4001
    const { openSocket } = await import("./helpers.ts");
    const again = await openSocket(
      `/v1/ws?account_id=${acc.accountId}&device_id=${laptop.deviceId}`,
    );
    again.send({ type: "auth", token: laptop.token });
    await again.next((m) => m.type === "device_revoked");
    expect((await withTimeout(again.closed)).code).toBe(WS_CLOSE.deviceRevoked);

    // other devices keep working
    await json(
      call(`/v1/vaults/${vaultId}/mutations`, {
        token: acc.device.token,
        body: { mutations: [mutation("ok", 0)] },
      }),
      200,
    );
    watcher.ws.close(1000);
  });

  it("scopes revocations to the revoking account (S5e)", async () => {
    const victim = await newAccount();
    const attacker = await newAccount();
    const vaultId = await createVault(victim);
    await json(invite(victim, vaultId, attacker, "editor"), 201);
    await json(
      call(`/v1/vaults/${vaultId}/invites/accept`, { token: attacker.device.token, body: {} }),
      200,
    );
    // The victim's device id is visible to members (records.updated_by_device).
    await json(
      call(`/v1/vaults/${vaultId}/mutations`, {
        token: victim.device.token,
        body: { mutations: [mutation("seen", 0)] },
      }),
      200,
    );
    const seen = await json(
      call(`/v1/vaults/${vaultId}/changes`, { token: attacker.device.token }),
      200,
    );
    const stolenId = seen.records[0].updated_by_device as string;
    expect(stolenId).toBe(victim.device.deviceId);

    // The attacker enrolls the same device id in their own account and revokes it.
    const { deviceEnrollment } = await import("./helpers.ts");
    const e = await deviceEnrollment(
      attacker.accountId,
      attacker.identity,
      attacker.pqIdentity,
      "linux",
    );
    const statement = { ...e.statement, device_id: stolenId };
    await json(
      call("/v1/devices/enroll", {
        body: {
          statement,
          identity_signature: await sign(attacker.identity, "device_enroll", statement as never),
          device_signature: await sign(e.key, "device_possession", statement as never),
          pq_identity_signature: pqSign(attacker.pqIdentity, "device_enroll", statement as never),
          pq_device_signature: pqSign(e.pqKey, "device_possession", statement as never),
        },
      }),
      201,
    );
    await json(
      call(`/v1/devices/${stolenId}/revoke`, { token: attacker.device.token, body: {} }),
      200,
    );

    // The victim's device keeps full access to the shared vault.
    await json(
      call(`/v1/vaults/${vaultId}/mutations`, {
        token: victim.device.token,
        body: { mutations: [mutation("still-mine", 0)] },
      }),
      200,
    );
    await json(call(`/v1/vaults/${vaultId}/changes`, { token: victim.device.token }), 200);
  });

  it("carries legacy device_id-keyed revocations over per account", async () => {
    const acc = await newAccount();
    const other = await newAccount();
    const vaultId = await createVault(acc);
    const stub = env.VAULT.get(env.VAULT.idFromName(vaultId));
    await runInDurableObject(stub, async (instance: VaultDO, state) => {
      state.storage.sql.exec(
        "CREATE TABLE revoked_devices (device_id TEXT PRIMARY KEY, account_id TEXT NOT NULL, revoked_at INTEGER NOT NULL)",
      );
      state.storage.sql.exec(
        "INSERT INTO revoked_devices VALUES (?, ?, 1), (?, ?, 1)",
        acc.device.deviceId,
        other.accountId,
        "legacy-own",
        acc.accountId,
      );
      (instance as unknown as { migrate(): void }).migrate();
      const rows = state.storage.sql
        .exec<{ account_id: string; device_id: string }>(
          "SELECT account_id, device_id FROM device_revocations ORDER BY device_id",
        )
        .toArray();
      expect(rows).toEqual([
        { account_id: other.accountId, device_id: acc.device.deviceId },
        { account_id: acc.accountId, device_id: "legacy-own" },
      ]);
    });
    // A row recorded under another account does not lock out acc's device.
    await json(call(`/v1/vaults/${vaultId}/changes`, { token: acc.device.token }), 200);
  });
});

describe("membership, invites and key epochs", () => {
  it("invites with a verified signature, delivers to the inbox and socket, accepts", async () => {
    const owner = await newAccount();
    const bob = await newAccount();
    const vaultId = await createVault(owner);
    const bobSock = await accountSocket(bob);

    // forged invite signature
    const forged = await call(`/v1/vaults/${vaultId}/invites`, {
      token: owner.device.token,
      body: {
        invitee_account_id: bob.accountId,
        role: "editor",
        sealed_vault_keys: { "1": v3SealedKey() },
        created_at: Date.now(),
        invite_sig: b64(64),
        pq_invite_sig: b64(3309),
      },
    });
    expect(forged.status).toBe(401);

    const members = await json(invite(owner, vaultId, bob), 201);
    expect(members.members.find((m: any) => m.account_id === bob.accountId).status).toBe("invited");
    const ev = await bobSock.next((m) => m.type === "invite");
    expect(ev.invite).toMatchObject({
      vault_id: vaultId,
      inviter_account_id: owner.accountId,
      role: "editor",
    });
    const inbox = await json(call("/v1/account/invites", { token: bob.device.token }), 200);
    expect(inbox.invites).toHaveLength(1);

    const detail = await json(
      call(`/v1/vaults/${vaultId}/invites/accept`, { token: bob.device.token, body: {} }),
      200,
    );
    expect(detail).toMatchObject({
      my_role: "editor",
      my_sealed_vault_keys: { "1": v3SealedKey(3) },
    });
    await bobSock.next((m) => m.type === "membership_changed" && m.change === "joined");
    expect(
      (await json(call("/v1/account/invites", { token: bob.device.token }), 200)).invites,
    ).toHaveLength(0);
    const list = await json(call("/v1/vaults", { token: bob.device.token }), 200);
    expect(list.vaults.map((v: any) => v.vault_id)).toContain(vaultId);
    const idx = await env.DB.prepare(
      "SELECT role FROM vault_members_index WHERE vault_id = ? AND account_id = ?",
    )
      .bind(vaultId, bob.accountId)
      .first();
    expect(idx).toEqual({ role: "editor" });
    bobSock.ws.close(1000);
  });

  it("removing a member rotates the key epoch and cuts access", async () => {
    const owner = await newAccount();
    const bob = await newAccount();
    const carol = await newAccount();
    const dave = await newAccount();
    const vaultId = await createVault(owner);
    for (const m of [bob, carol]) {
      await json(invite(owner, vaultId, m), 201);
      await json(
        call(`/v1/vaults/${vaultId}/invites/accept`, { token: m.device.token, body: {} }),
        200,
      );
    }
    await json(invite(owner, vaultId, dave), 201); // pending invite is cancelled by rotation
    const carolSock = await accountSocket(carol);
    const bobSock = await accountSocket(bob);

    // incomplete rotation (missing carol) is refused
    const bad = await json(
      call(`/v1/vaults/${vaultId}/members/${bob.accountId}/remove`, {
        token: owner.device.token,
        body: {
          rotation: { new_epoch: 2, sealed_vault_keys: { [owner.accountId]: v3SealedKey(5) } },
        },
      }),
      400,
    );
    expect(bad.error.details.missing).toEqual([carol.accountId]);

    const res = await json(
      call(`/v1/vaults/${vaultId}/members/${bob.accountId}/remove`, {
        token: owner.device.token,
        body: {
          rotation: {
            new_epoch: 2,
            sealed_vault_keys: {
              [owner.accountId]: v3SealedKey(5),
              [carol.accountId]: v3SealedKey(6),
            },
          },
        },
      }),
      200,
    );
    expect(res.current_epoch).toBe(2);
    expect(res.members.find((m: any) => m.account_id === bob.accountId).status).toBe("removed");
    expect(res.members.find((m: any) => m.account_id === dave.accountId).status).toBe("removed");
    expect(
      await bobSock.next((m) => m.type === "membership_changed" && m.change === "removed"),
    ).toMatchObject({ account_id: bob.accountId });
    expect(
      await carolSock.next((m) => m.type === "membership_changed" && m.change === "key_rotated"),
    ).toMatchObject({ current_epoch: 2 });

    const carolView = await json(call(`/v1/vaults/${vaultId}`, { token: carol.device.token }), 200);
    expect(carolView.my_sealed_vault_keys).toEqual({
      "1": v3SealedKey(3),
      "2": v3SealedKey(6),
    });
    expect(
      (await json(call(`/v1/vaults/${vaultId}/changes`, { token: bob.device.token }), 403)).error
        .code,
    ).toBe("forbidden");
    expect((await json(call("/v1/vaults", { token: bob.device.token }), 200)).vaults).toHaveLength(
      0,
    );
    expect(
      (await json(call("/v1/account/invites", { token: dave.device.token }), 200)).invites,
    ).toHaveLength(0);

    // old-epoch writes are refused, new-epoch writes work
    const old = await json(
      call(`/v1/vaults/${vaultId}/mutations`, {
        token: carol.device.token,
        body: { mutations: [mutation("n", 0, { epoch: 1 })] },
      }),
      409,
    );
    expect(old.results[0].error).toBe("stale_key_epoch");
    await json(
      call(`/v1/vaults/${vaultId}/mutations`, {
        token: carol.device.token,
        body: { mutations: [mutation("n", 0, { epoch: 2 })] },
      }),
      200,
    );
    carolSock.ws.close(1000);
    bobSock.ws.close(1000);
  });

  it("supports explicit rotation, role changes, ownership transfer and leaving", async () => {
    const owner = await newAccount();
    const bob = await newAccount();
    const vaultId = await createVault(owner);
    await json(invite(owner, vaultId, bob), 201);
    await json(
      call(`/v1/vaults/${vaultId}/invites/accept`, { token: bob.device.token, body: {} }),
      200,
    );
    const rot = await json(
      call(`/v1/vaults/${vaultId}/rotate`, {
        token: owner.device.token,
        body: {
          rotation: {
            new_epoch: 2,
            sealed_vault_keys: {
              [owner.accountId]: v3SealedKey(1),
              [bob.accountId]: v3SealedKey(2),
            },
          },
        },
      }),
      200,
    );
    expect(rot.current_epoch).toBe(2);
    expect(
      (
        await json(
          call(`/v1/vaults/${vaultId}/rotate`, {
            token: owner.device.token,
            body: { rotation: { new_epoch: 2, sealed_vault_keys: {} } },
          }),
          409,
        )
      ).error.code,
    ).toBe("stale_key_epoch");
    // editors cannot manage
    expect(
      (
        await json(
          call(`/v1/vaults/${vaultId}/members/${owner.accountId}/role`, {
            token: bob.device.token,
            body: { role: "viewer" },
          }),
          403,
        )
      ).error.code,
    ).toBe("forbidden");
    // owner cannot leave without transfer
    expect(
      (
        await json(
          call(`/v1/vaults/${vaultId}/leave`, { token: owner.device.token, body: {} }),
          409,
        )
      ).error.code,
    ).toBe("owner_transfer_required");
    const t = await json(
      call(`/v1/vaults/${vaultId}/members/${bob.accountId}/role`, {
        token: owner.device.token,
        body: { role: "owner" },
      }),
      200,
    );
    expect(t.members.find((m: any) => m.account_id === bob.accountId).role).toBe("owner");
    expect(t.members.find((m: any) => m.account_id === owner.accountId).role).toBe("admin");
    const idx = await env.DB.prepare("SELECT owner_account_id FROM vault_index WHERE vault_id = ?")
      .bind(vaultId)
      .first();
    expect(idx).toEqual({ owner_account_id: bob.accountId });
    await json(call(`/v1/vaults/${vaultId}/leave`, { token: owner.device.token, body: {} }), 200);
    expect(
      (await json(call("/v1/vaults", { token: owner.device.token }), 200)).vaults,
    ).toHaveLength(0);
  });

  it("declines invites and lets the owner delete the vault", async () => {
    const owner = await newAccount();
    const bob = await newAccount();
    const vaultId = await createVault(owner);
    await json(invite(owner, vaultId, bob), 201);
    await json(
      call(`/v1/vaults/${vaultId}/invites/decline`, { token: bob.device.token, body: {} }),
      200,
    );
    expect(
      (
        await json(
          call(`/v1/vaults/${vaultId}/invites/accept`, { token: bob.device.token, body: {} }),
          404,
        )
      ).error.code,
    ).toBe("not_found");
    await json(call(`/v1/vaults/${vaultId}`, { method: "DELETE", token: owner.device.token }), 200);
    expect(
      (await json(call(`/v1/vaults/${vaultId}`, { token: owner.device.token }), 404)).error.code,
    ).toBe("not_found");
    expect(
      await env.DB.prepare("SELECT 1 FROM vault_index WHERE vault_id = ?").bind(vaultId).first(),
    ).toBeNull();
  });
});

describe("canAddMember policy hook", () => {
  async function postInvite(
    app: ReturnType<typeof createSyncApp>,
    owner: TestAccount,
    vaultId: string,
    invitee: TestAccount,
  ) {
    const created_at = Date.now();
    const sealed_vault_keys = { "1": v3SealedKey(3) };
    const statement = {
      vault_id: vaultId,
      inviter_account_id: owner.accountId,
      invitee_account_id: invitee.accountId,
      role: "editor",
      sealed_vault_keys,
      created_at,
    };
    return app.fetch(
      new Request(`${BASE}/v1/vaults/${vaultId}/invites`, {
        method: "POST",
        headers: {
          Authorization: `Bearer ${owner.device.token}`,
          "Content-Type": "application/json",
        },
        body: JSON.stringify({
          invitee_account_id: invitee.accountId,
          role: "editor",
          sealed_vault_keys,
          created_at,
          invite_sig: await sign(owner.identity, "vault_invite", statement),
          pq_invite_sig: pqSign(owner.pqIdentity, "vault_invite", statement),
        }),
      }),
      env,
      createExecutionContext(),
    );
  }

  it("self-host default allows any number of members", async () => {
    const owner = await newAccount();
    const vaultId = await createVault(owner);
    for (let i = 0; i < 3; i++) await json(invite(owner, vaultId, await newAccount()), 201);
  });

  it("passes a member count and returns the hook's denial with details", async () => {
    const owner = await newAccount();
    const a = await newAccount();
    const b = await newAccount();
    const stranger = await newAccount();
    const vaultId = await createVault(owner);
    const seen: MemberAddContext[] = [];
    class OneMember extends UnrestrictedSelfHostPolicy {
      override async canAddMember(ctx: MemberAddContext): Promise<PolicyDecision> {
        seen.push(ctx);
        return ctx.otherMembers < 1
          ? { allow: true }
          : {
              allow: false,
              code: "quota_exceeded",
              message: "one member",
              details: { reason: "test_limit" },
            };
      }
    }
    const app = createSyncApp({ policy: new OneMember() });
    expect((await postInvite(app, owner, vaultId, a)).status).toBe(201);
    // Re-inviting the same account does not count it twice.
    expect((await postInvite(app, owner, vaultId, a)).status).toBe(201);
    const denied = await postInvite(app, owner, vaultId, b);
    expect(denied.status).toBe(402);
    expect((await denied.json<any>()).error).toEqual({
      code: "quota_exceeded",
      message: "one member",
      details: { reason: "test_limit" },
    });
    expect(seen.map((s) => s.otherMembers)).toEqual([0, 0, 1]);
    expect(seen[2]).toMatchObject({
      accountId: owner.accountId,
      vaultId,
      inviteeAccountId: b.accountId,
      role: "editor",
    });
    // Outsiders are refused before the hook runs.
    const before = seen.length;
    expect((await postInvite(app, stranger, vaultId, b)).status).toBe(403);
    expect(seen.length).toBe(before);
  });
});
