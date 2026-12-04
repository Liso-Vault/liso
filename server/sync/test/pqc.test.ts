import { env } from "cloudflare:workers";
import { describe, expect, it } from "vitest";
import { verifyMlDsa65Statement } from "../src/lib/crypto.ts";
import {
  b64,
  bundle,
  call,
  challenge,
  createVault,
  deviceEnrollment,
  invite,
  json,
  keypair,
  newAccount,
  openSocket,
  pqKeypair,
  pqSign,
  registerBody,
  sign,
  v3SealedKey,
} from "./helpers.ts";

/** Flips one character in the middle of a base64url signature, keeping its length. */
function tamper(sigB64: string): string {
  const i = Math.floor(sigB64.length / 2);
  return sigB64.slice(0, i) + (sigB64[i] === "A" ? "B" : "A") + sigB64.slice(i + 1);
}

describe("ML-DSA-65 verification", () => {
  it("verifies valid statements and rejects wrong key, wrong purpose, tampered sig, bad lengths", async () => {
    const k = pqKeypair();
    const other = pqKeypair();
    const st = { challenge: "abc", account_id: crypto.randomUUID() };
    const sig = pqSign(k, "auth", st);
    expect(await verifyMlDsa65Statement(k.pub, sig, "auth", st)).toBe(true);
    expect(await verifyMlDsa65Statement(other.pub, sig, "auth", st)).toBe(false);
    expect(await verifyMlDsa65Statement(k.pub, sig, "account_delete", st)).toBe(false);
    expect(await verifyMlDsa65Statement(k.pub, tamper(sig), "auth", st)).toBe(false);
    expect(await verifyMlDsa65Statement(b64(32), sig, "auth", st)).toBe(false);
    expect(await verifyMlDsa65Statement(k.pub, b64(64), "auth", st)).toBe(false);
  });
});

describe("PQ-only enforcement", () => {
  it("removed PUT /v1/account/keys completely", async () => {
    const acc = await newAccount();
    const res = await call("/v1/account/keys", {
      method: "PUT",
      token: acc.device.token,
      body: {},
    });
    expect(res.status).toBe(404);
  });

  it("registers PQ-only accounts, mirrors PQ keys to D1, and refuses classical-only or tampered registrations", async () => {
    const acc = await newAccount();

    // D1 accounts table has all PQ keys and no sharing_pubkey column.
    const row = await env.DB.prepare(
      `SELECT pq_sharing_pubkey, pq_identity_pubkey, pq_recovery_auth_pubkey, key_binding_sig, pq_key_binding_sig
       FROM accounts WHERE account_id = ?`,
    )
      .bind(acc.accountId)
      .first();
    expect(row).toEqual({
      pq_sharing_pubkey: acc.pqSharingPub,
      pq_identity_pubkey: acc.pqIdentity.pub,
      pq_recovery_auth_pubkey: acc.pqRecovery.pub,
      key_binding_sig: acc.keyBindingSig,
      pq_key_binding_sig: acc.pqKeyBindingSig,
    });

    // Classical-only registration (missing PQ keys/sigs) is refused.
    const r = await registerBody({ inviteCode: "unused" });
    const {
      pq_sharing_pubkey: _1,
      pq_identity_pubkey: _2,
      pq_recovery_auth_pubkey: _3,
      key_binding_sig: _4,
      pq_key_binding_sig: _5,
      pq_recovery_signature: _6,
      ...classical
    } = r.body;
    expect((await call("/v1/accounts", { body: classical })).status).toBe(400);

    // Tampered key_binding_sig -> 401 invalid_signature.
    const r2 = await registerBody({ inviteCode: "unused" });
    const badKb = await json(
      call("/v1/accounts", {
        body: { ...r2.body, key_binding_sig: tamper(r2.body.key_binding_sig) },
      }),
      401,
    );
    expect(badKb.error.code).toBe("invalid_signature");

    // Tampered pq_key_binding_sig -> 401 invalid_signature.
    const r3 = await registerBody({ inviteCode: "unused" });
    const badPqKb = await json(
      call("/v1/accounts", {
        body: { ...r3.body, pq_key_binding_sig: tamper(r3.body.pq_key_binding_sig) },
      }),
      401,
    );
    expect(badPqKb.error.code).toBe("invalid_signature");

    // Tampered pq_recovery_signature -> 401 invalid_signature.
    const r4 = await registerBody({ inviteCode: "unused" });
    const badPqRec = await json(
      call("/v1/accounts", {
        body: { ...r4.body, pq_recovery_signature: tamper(r4.body.pq_recovery_signature) },
      }),
      401,
    );
    expect(badPqRec.error.code).toBe("invalid_signature");
  });

  it("refuses classical-only device enrollment and tampered PQ signatures", async () => {
    const acc = await newAccount();
    const e = await deviceEnrollment(acc.accountId, acc.identity, acc.pqIdentity);

    // Missing PQ fields -> 400 validation_failed.
    const { pq_device_pubkey: _p, ...classicalStmt } = e.statement;
    expect(
      (
        await call("/v1/devices/enroll", {
          body: {
            statement: classicalStmt,
            identity_signature: e.request.identity_signature,
            device_signature: e.request.device_signature,
          },
        })
      ).status,
    ).toBe(400);

    // Tampered pq_identity_signature -> 401 invalid_signature.
    const badId = await json(
      call("/v1/devices/enroll", {
        body: {
          ...e.request,
          pq_identity_signature: tamper(e.request.pq_identity_signature),
        },
      }),
      401,
    );
    expect(badId.error.code).toBe("invalid_signature");

    // Tampered pq_device_signature -> 401 invalid_signature.
    const badDev = await json(
      call("/v1/devices/enroll", {
        body: {
          ...e.request,
          pq_device_signature: tamper(e.request.pq_device_signature),
        },
      }),
      401,
    );
    expect(badDev.error.code).toBe("invalid_signature");
  });

  it("requires valid PQ signatures on session renewal, recovery login, rotation, and deletion", async () => {
    const acc = await newAccount();
    const other = await newAccount();

    // Session renewal: missing pq_signature -> 400; tampered pq_signature -> 401 unauthorized.
    const ch1 = await challenge();
    const authStmt = { challenge: ch1, account_id: acc.accountId, device_id: acc.device.deviceId };
    const edAuthSig = await sign(acc.device.key, "auth", authStmt);
    const pqAuthSig = pqSign(acc.device.pqKey, "auth", authStmt);
    expect(
      (
        await call("/v1/auth/session", {
          body: {
            account_id: acc.accountId,
            device_id: acc.device.deviceId,
            challenge: ch1,
            signature: edAuthSig,
          },
        })
      ).status,
    ).toBe(400);
    const badSess = await json(
      call("/v1/auth/session", {
        body: {
          account_id: acc.accountId,
          device_id: acc.device.deviceId,
          challenge: ch1,
          signature: edAuthSig,
          pq_signature: tamper(pqAuthSig),
        },
      }),
      401,
    );
    expect(badSess.error.code).toBe("unauthorized");

    // Recovery login: missing pq_signature -> 400; tampered pq_signature -> 401 unauthorized.
    const ch2 = await challenge();
    const recStmt = { challenge: ch2, recovery_auth_pubkey: acc.recovery.pub };
    const edRecSig = await sign(acc.recovery, "recovery_auth", recStmt);
    const pqRecSig = pqSign(acc.pqRecovery, "recovery_auth", recStmt);
    expect(
      (
        await call("/v1/auth/recovery", {
          body: {
            recovery_auth_pubkey: acc.recovery.pub,
            challenge: ch2,
            signature: edRecSig,
          },
        })
      ).status,
    ).toBe(400);
    const badRec = await json(
      call("/v1/auth/recovery", {
        body: {
          recovery_auth_pubkey: acc.recovery.pub,
          pq_recovery_auth_pubkey: acc.pqRecovery.pub,
          challenge: ch2,
          signature: edRecSig,
          pq_signature: tamper(pqRecSig),
        },
      }),
      401,
    );
    expect(badRec.error.code).toBe("unauthorized");

    // Recovery rotation: missing PQ fields -> 400; duplicate PQ recovery key -> 409; tampered pq_signature -> 401.
    const newRec = await keypair();
    const newPqRec = pqKeypair();
    const ch3 = await challenge();
    const rotStmt = {
      challenge: ch3,
      account_id: acc.accountId,
      new_recovery_auth_pubkey: newRec.pub,
      new_pq_recovery_auth_pubkey: newPqRec.pub,
    };
    expect(
      (
        await call("/v1/account/bundle", {
          method: "PUT",
          token: acc.device.token,
          body: {
            expected_version: 1,
            bundle: bundle("v2"),
            recovery_rotation: {
              new_recovery_auth_pubkey: newRec.pub,
              challenge: ch3,
              signature: await sign(newRec, "recovery_rotate", rotStmt),
            },
          },
        })
      ).status,
    ).toBe(400);

    const badRot = await json(
      call("/v1/account/bundle", {
        method: "PUT",
        token: acc.device.token,
        body: {
          expected_version: 1,
          bundle: bundle("v2"),
          recovery_rotation: {
            new_recovery_auth_pubkey: newRec.pub,
            new_pq_recovery_auth_pubkey: newPqRec.pub,
            challenge: ch3,
            signature: await sign(newRec, "recovery_rotate", rotStmt),
            pq_signature: tamper(pqSign(newPqRec, "recovery_rotate", rotStmt)),
          },
        },
      }),
      401,
    );
    expect(badRot.error.code).toBe("invalid_signature");

    const dupRotStmt = {
      challenge: ch3,
      account_id: acc.accountId,
      new_recovery_auth_pubkey: newRec.pub,
      new_pq_recovery_auth_pubkey: other.pqRecovery.pub,
    };
    const dupRot = await json(
      call("/v1/account/bundle", {
        method: "PUT",
        token: acc.device.token,
        body: {
          expected_version: 1,
          bundle: bundle("v2"),
          recovery_rotation: {
            new_recovery_auth_pubkey: newRec.pub,
            new_pq_recovery_auth_pubkey: other.pqRecovery.pub,
            challenge: ch3,
            signature: await sign(newRec, "recovery_rotate", dupRotStmt),
            pq_signature: pqSign(other.pqRecovery, "recovery_rotate", dupRotStmt),
          },
        },
      }),
      409,
    );
    expect(dupRot.error.code).toBe("conflict");

    // Account deletion: missing pq_signature -> 400; tampered pq_signature -> 401; valid -> 200.
    const ch4 = await challenge();
    const delStmt = { challenge: ch4, account_id: acc.accountId };
    const edDelSig = await sign(acc.identity, "account_delete", delStmt);
    const pqDelSig = pqSign(acc.pqIdentity, "account_delete", delStmt);
    expect(
      (
        await call("/v1/account", {
          method: "DELETE",
          token: acc.device.token,
          body: { challenge: ch4, signature: edDelSig },
        })
      ).status,
    ).toBe(400);
    const badDel = await json(
      call("/v1/account", {
        method: "DELETE",
        token: acc.device.token,
        body: { challenge: ch4, signature: edDelSig, pq_signature: tamper(pqDelSig) },
      }),
      401,
    );
    expect(badDel.error.code).toBe("invalid_signature");
    await json(
      call("/v1/account", {
        method: "DELETE",
        token: acc.device.token,
        body: { challenge: ch4, signature: edDelSig, pq_signature: pqDelSig },
      }),
      200,
    );
  });

  it("enforces v3 sealed key entries and PQ invite signatures on shared vaults", async () => {
    const alice = await newAccount();
    const bob = await newAccount();

    // Shared vault creation rejects v1 (169B) and v2 (1284B) entries.
    for (const bytes of [80, 169, 1284]) {
      expect(
        (
          await call("/v1/vaults", {
            token: alice.device.token,
            body: {
              vault_id: crypto.randomUUID(),
              kind: "shared",
              sealed_vault_keys: { "1": b64(bytes) },
            },
          })
        ).status,
      ).toBe(400);
    }

    const vaultId = await createVault(alice);

    // Invite without pq_invite_sig -> 400.
    const created_at = Date.now();
    const keys = { "1": v3SealedKey(4) };
    const invStmt = {
      vault_id: vaultId,
      inviter_account_id: alice.accountId,
      invitee_account_id: bob.accountId,
      role: "editor",
      sealed_vault_keys: keys,
      created_at,
    };
    const edInvSig = await sign(alice.identity, "vault_invite", invStmt);
    const pqInvSig = pqSign(alice.pqIdentity, "vault_invite", invStmt);
    expect(
      (
        await call(`/v1/vaults/${vaultId}/invites`, {
          token: alice.device.token,
          body: {
            invitee_account_id: bob.accountId,
            role: "editor",
            sealed_vault_keys: keys,
            created_at,
            invite_sig: edInvSig,
          },
        })
      ).status,
    ).toBe(400);

    // Invite with non-v3 sealed key -> 400.
    const badKeys = { "1": b64(169, 4) };
    const badKeyStmt = { ...invStmt, sealed_vault_keys: badKeys };
    expect(
      (
        await call(`/v1/vaults/${vaultId}/invites`, {
          token: alice.device.token,
          body: {
            invitee_account_id: bob.accountId,
            role: "editor",
            sealed_vault_keys: badKeys,
            created_at,
            invite_sig: await sign(alice.identity, "vault_invite", badKeyStmt),
            pq_invite_sig: pqSign(alice.pqIdentity, "vault_invite", badKeyStmt),
          },
        })
      ).status,
    ).toBe(400);

    // Invite with tampered pq_invite_sig -> 401.
    const badPqInv = await json(
      call(`/v1/vaults/${vaultId}/invites`, {
        token: alice.device.token,
        body: {
          invitee_account_id: bob.accountId,
          role: "editor",
          sealed_vault_keys: keys,
          created_at,
          invite_sig: edInvSig,
          pq_invite_sig: tamper(pqInvSig),
        },
      }),
      401,
    );
    expect(badPqInv.error.code).toBe("invalid_signature");

    // Valid invite & accept, then rotation refuses non-v3 keys and accepts v3 keys.
    await json(invite(alice, vaultId, bob), 201);
    await json(
      call(`/v1/vaults/${vaultId}/invites/accept`, { token: bob.device.token, body: {} }),
      200,
    );
    expect(
      (
        await call(`/v1/vaults/${vaultId}/rotate`, {
          token: alice.device.token,
          body: {
            rotation: {
              new_epoch: 2,
              sealed_vault_keys: {
                [alice.accountId]: b64(1284, 1),
                [bob.accountId]: b64(1284, 2),
              },
            },
          },
        })
      ).status,
    ).toBe(400);
    await json(
      call(`/v1/vaults/${vaultId}/rotate`, {
        token: alice.device.token,
        body: {
          rotation: {
            new_epoch: 2,
            sealed_vault_keys: {
              [alice.accountId]: v3SealedKey(1),
              [bob.accountId]: v3SealedKey(2),
            },
          },
        },
      }),
      200,
    );
  });

  it("enforces X-Wing pairing and relays kem in peer_info", async () => {
    const approver = await newAccount();
    const eph = b64(1216, 11);
    const created = await json(
      call("/v1/pairing", { body: { kem: "xwing", eph_pub: eph, platform: "macos" } }),
      201,
    );
    const appr = await openSocket(`/v1/pairing/${created.pairing_id}/ws`);
    appr.send({ type: "hello_approver", token: approver.device.token });
    await appr.next((m) => m.type === "hello_ok");
    const info = await appr.next((m) => m.type === "peer_info");
    expect(info).toMatchObject({ kem: "xwing", eph_pub: eph });
    appr.ws.close(1000);
  });
});
