import { describe, expect, it } from "vitest";
import { lisoIdFor } from "../src/lib/crypto.ts";
import {
  call,
  challenge,
  createVault,
  json,
  keypair,
  mutation,
  newAccount,
  pqKeypair,
  pqSign,
  registerBody,
  seedInviteCode,
  sign,
  type TestAccount,
  type TestDevice,
} from "./helpers.ts";

const TARGET = "https://api.lisovault.com";

async function movedBody(acc: TestAccount, toServer = TARGET, movedAt = Date.now()) {
  const ch = await challenge();
  const stmt = { challenge: ch, account_id: acc.accountId, to_server: toServer, moved_at: movedAt };
  return {
    challenge: ch,
    to_server: toServer,
    moved_at: movedAt,
    signature: await sign(acc.identity, "account_moved", stmt),
    pq_signature: pqSign(acc.pqIdentity, "account_moved", stmt),
  };
}

async function session(acc: TestAccount, dev: TestDevice = acc.device) {
  const ch = await challenge();
  const stmt = { challenge: ch, account_id: acc.accountId, device_id: dev.deviceId };
  return call("/v1/auth/session", {
    body: {
      account_id: acc.accountId,
      device_id: dev.deviceId,
      challenge: ch,
      signature: await sign(dev.key, "auth", stmt),
      pq_signature: pqSign(dev.pqKey, "auth", stmt),
    },
  });
}

async function deleteBody(acc: TestAccount) {
  const ch = await challenge();
  const stmt = { challenge: ch, account_id: acc.accountId };
  return {
    challenge: ch,
    signature: await sign(acc.identity, "account_delete", stmt),
    pq_signature: pqSign(acc.pqIdentity, "account_delete", stmt),
  };
}

describe("Liso ID binding (crypto-spec §9.2)", () => {
  it("computes the spec Liso ID shape", async () => {
    const k = await keypair();
    const pq = pqKeypair();
    const id = await lisoIdFor(k.pub, pq.pub);
    expect(id).toMatch(/^[A-Z2-7]{16}$/);
    expect(await lisoIdFor(k.pub, pq.pub)).toBe(id);
    expect(await lisoIdFor("AAAA", pq.pub)).toBeNull();
  });

  it("refuses a Liso ID that does not match the identity keys", async () => {
    await newAccount(); // the setup code is spent; later accounts use invites
    const r = await registerBody({ inviteCode: await seedInviteCode() });
    const other = await registerBody({ inviteCode: await seedInviteCode() });
    const res = await json(call("/v1/accounts", { body: { ...r.body, liso_id: other.lisoId } }), 400);
    expect(res.error.code).toBe("validation_failed");
    await json(call("/v1/accounts", { body: r.body }), 201);
  });
});

describe("account moved (crypto-spec §15.10)", () => {
  it("reports the capability", async () => {
    const meta = await json(call("/v1/meta"), 200);
    expect(meta.capabilities.moved_notice).toBe(true);
  });

  it("needs both identity signatures", async () => {
    const acc = await newAccount();
    const body = await movedBody(acc);
    const forged = { ...body, signature: await sign(acc.device.key, "account_moved", {}) };
    const r = await json(call("/v1/account/moved", { token: acc.device.token, body: forged }), 401);
    expect(r.error.code).toBe("invalid_signature");
    expect(
      (await json(call("/v1/account/moved", { token: acc.device.token }), 200)).moved,
    ).toBeNull();
  });

  it("refuses non-https targets", async () => {
    const acc = await newAccount();
    const body = await movedBody(acc, "http://evil.example");
    const r = await json(call("/v1/account/moved", { token: acc.device.token, body }), 400);
    expect(r.error.code).toBe("validation_failed");
  });

  it("freezes writes, keeps reads and deletion, and outlives the account", async () => {
    const acc = await newAccount();
    const vaultId = await createVault(acc);
    await json(
      call(`/v1/vaults/${vaultId}/mutations`, {
        token: acc.device.token,
        body: { mutations: [mutation(crypto.randomUUID(), 0)] },
      }),
      200,
    );
    const body = await movedBody(acc);
    const res = await json(call("/v1/account/moved", { token: acc.device.token, body }), 200);
    expect(res.moved.to_server).toBe(TARGET);
    expect(res.moved.account_id).toBe(acc.accountId);

    // A session issued after the move carries the moved claim.
    const s = await json<{ access_token: string }>(session(acc), 200);
    const refused = await json(
      call(`/v1/vaults/${vaultId}/mutations`, {
        token: s.access_token,
        body: { mutations: [mutation(crypto.randomUUID(), 0)] },
      }),
      409,
    );
    expect(refused.error.code).toBe("account_moved");
    expect(refused.error.details.notice.to_server).toBe(TARGET);

    // Reads still work, and the notice can be read back.
    await json(call(`/v1/vaults/${vaultId}/changes?since=0`, { token: s.access_token }), 200);
    const got = await json(call("/v1/account/moved", { token: s.access_token }), 200);
    expect(got.moved.signature).toBe(body.signature);

    // New devices cannot enroll on the old server.
    const k = await keypair();
    const pq = pqKeypair();
    const st = {
      account_id: acc.accountId,
      device_id: crypto.randomUUID(),
      device_pubkey: k.pub,
      pq_device_pubkey: pq.pub,
      platform: "ios",
      created_at: Date.now(),
      name: "late device",
    };
    const enroll = await json(
      call("/v1/devices/enroll", {
        body: {
          statement: st,
          identity_signature: await sign(acc.identity, "device_enroll", st),
          pq_identity_signature: pqSign(acc.pqIdentity, "device_enroll", st),
          device_signature: await sign(k, "device_possession", st),
          pq_device_signature: pqSign(pq, "device_possession", st),
        },
      }),
      409,
    );
    expect(enroll.error.code).toBe("account_moved");

    // The account can still be deleted, and the notice stays for its other devices.
    await json(
      call("/v1/account", { method: "DELETE", token: s.access_token, body: await deleteBody(acc) }),
      200,
    );
    const late = await json(session(acc), 409);
    expect(late.error.code).toBe("account_moved");
    expect(late.error.details.notice.to_server).toBe(TARGET);

    // Knowing the account id is not enough: a caller without the device key gets the uniform 401.
    const stranger = await keypair();
    const strangerPq = pqKeypair();
    const sch = await challenge();
    const sstmt = { challenge: sch, account_id: acc.accountId, device_id: acc.device.deviceId };
    const probe = await json(
      call("/v1/auth/session", {
        body: {
          account_id: acc.accountId,
          device_id: acc.device.deviceId,
          challenge: sch,
          signature: await sign(stranger, "auth", sstmt),
          pq_signature: pqSign(strangerPq, "auth", sstmt),
        },
      }),
      401,
    );
    expect(probe.error.code).toBe("unauthorized");
    expect(JSON.stringify(probe)).not.toContain(TARGET);

    // A recovery key the caller can't sign with reveals nothing either.
    const fch = await challenge();
    const fstmt = { challenge: fch, recovery_auth_pubkey: acc.recovery.pub };
    const forged = await json(
      call("/v1/auth/recovery", {
        body: {
          recovery_auth_pubkey: acc.recovery.pub,
          pq_recovery_auth_pubkey: acc.pqRecovery.pub,
          challenge: fch,
          signature: await sign(stranger, "recovery_auth", fstmt),
          pq_signature: pqSign(strangerPq, "recovery_auth", fstmt),
        },
      }),
      401,
    );
    expect(forged.error.code).toBe("unauthorized");

    // A recovery login (an old Emergency Kit) learns where the account went.
    const ch = await challenge();
    const rstmt = { challenge: ch, recovery_auth_pubkey: acc.recovery.pub };
    const rec = await json(
      call("/v1/auth/recovery", {
        body: {
          recovery_auth_pubkey: acc.recovery.pub,
          pq_recovery_auth_pubkey: acc.pqRecovery.pub,
          challenge: ch,
          signature: await sign(acc.recovery, "recovery_auth", rstmt),
          pq_signature: pqSign(acc.pqRecovery, "recovery_auth", rstmt),
        },
      }),
      409,
    );
    expect(rec.error.code).toBe("account_moved");
  });

  it("accepts the moved notice as an ordinary encrypted settings record before the move", async () => {
    const acc = await newAccount();
    const vaultId = await createVault(acc, acc.device.token, "personal");
    const r = await json(
      call(`/v1/vaults/${vaultId}/mutations`, {
        token: acc.device.token,
        body: {
          mutations: [
            { ...mutation("00000000-0000-0000-0000-000000000002", 0), record_type: "settings" },
          ],
        },
      }),
      200,
    );
    expect(r.results[0].status).toBe("applied");
  });
});
