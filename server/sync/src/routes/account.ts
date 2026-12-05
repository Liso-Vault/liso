import {
  AccountDeleteRequest,
  type AccountDeleteResponse,
  AccountId,
  type AccountLookupResponse,
  AccountMovedRequest,
  type AccountMovedResponse,
  BundleUpdateRequest,
  DeviceId,
  type DeviceListResponse,
  type DeviceResponse,
  type InviteListResponse,
  RegistrationInviteCreateRequest,
  type RegistrationInviteResponse,
} from "@liso/contracts";
import type { Hono } from "hono";
import { deleteAccountCascade } from "../lib/account-deletion.ts";
import { registrationMode } from "../lib/config.ts";
import {
  checkChallenge,
  randomBytes,
  requireHybridStatement,
  requireSecret,
  sha256B64,
} from "../lib/crypto.ts";
import { fail } from "../lib/errors.ts";
import {
  type AppEnv,
  accountStub,
  type Ctx,
  emitServerEvent,
  param,
  parseJson,
  requireActiveAuth,
  requireAuth,
  vaultStub,
} from "../lib/http.ts";
import { saveMovedTombstone } from "../lib/moved.ts";

const BASE32 = "ABCDEFGHJKLMNPQRSTUVWXYZ23456789";

function inviteCode(): string {
  const bytes = randomBytes(15);
  let out = "";
  for (const b of bytes) out += BASE32[b % 32];
  return `LISO-${out.slice(0, 5)}-${out.slice(5, 10)}-${out.slice(10, 15)}`;
}

/**
 * 409 before any state changes when another account already holds one of these recovery keys.
 * The D1 unique indexes stay as the backstop for races.
 */
async function requireUnclaimedRecoveryKeys(
  c: Ctx,
  accountId: string,
  keys: { recovery: string; pqRecovery: string },
): Promise<void> {
  const taken = await c.env.DB.prepare(
    "SELECT 1 AS taken FROM accounts WHERE recovery_auth_pubkey = ? AND account_id != ?",
  )
    .bind(keys.recovery, accountId)
    .first();
  if (taken) fail("conflict", "recovery key already registered to another account");
  const pqTaken = await c.env.DB.prepare(
    "SELECT 1 AS taken FROM accounts WHERE pq_recovery_auth_pubkey = ? AND account_id != ?",
  )
    .bind(keys.pqRecovery, accountId)
    .first();
  if (pqTaken) {
    fail("conflict", "post-quantum recovery key already registered to another account");
  }
}

export function registerAccountRoutes(app: Hono<AppEnv>): void {
  /**
   * Account moved to another server (crypto-spec §15.10), signed by both identity keys. The
   * account becomes read-only here and the notice outlives account deletion for a year.
   */
  app.post("/v1/account/moved", async (c) => {
    const caller = await requireAuth(c);
    const req = await parseJson(c, AccountMovedRequest);
    const now = c.var.deps.clock.now();
    const checked = await checkChallenge(requireSecret(c.env.TOKEN_SECRET), req.challenge, now);
    let target: URL;
    try {
      target = new URL(req.to_server);
    } catch {
      fail("validation_failed", "to_server is not a URL");
    }
    if (
      target.protocol !== "https:" &&
      target.hostname !== "localhost" &&
      target.hostname !== "127.0.0.1"
    )
      fail("validation_failed", "to_server must use https");
    const r = await accountStub(c.env, caller.accountId).markMoved(caller, req, checked);
    // The notice already lives in the account; the tombstone only matters after the account is
    // deleted. A server that skipped migration 0007 must not leave the move half done.
    try {
      await saveMovedTombstone(c.env, {
        accountId: caller.accountId,
        recoveryAuthPubkey: r.recovery_auth_pubkey,
        pqRecoveryAuthPubkey: r.pq_recovery_auth_pubkey,
        notice: r.notice,
        devices: r.devices,
        now,
      });
    } catch {
      // moved_accounts missing: the notice still freezes the account and answers GET
    }
    emitServerEvent(c, "account.moved", caller.accountId);
    return c.json({ moved: r.notice } satisfies AccountMovedResponse);
  });

  app.get("/v1/account/moved", async (c) => {
    const caller = await requireAuth(c);
    const moved = await accountStub(c.env, caller.accountId).getMoved(caller);
    return c.json({ moved } satisfies AccountMovedResponse);
  });

  app.get("/v1/account", async (c) => {
    const caller = await requireAuth(c);
    return c.json(await accountStub(c.env, caller.accountId).getAccount(caller));
  });

  app.put("/v1/account/bundle", async (c) => {
    const caller = await requireAuth(c);
    const req = await parseJson(c, BundleUpdateRequest);
    if (!req.recovery_rotation) {
      const info = await accountStub(c.env, caller.accountId).updateBundle(caller, req, null);
      return c.json(info);
    }
    const rot = req.recovery_rotation;
    // S5b: refuse a revoked device before the rotation touches D1 (the DO would reject it later).
    if (!(await accountStub(c.env, caller.accountId).isDeviceActive(caller.deviceId))) {
      fail("device_revoked", "device was revoked");
    }
    const checked = await checkChallenge(
      requireSecret(c.env.TOKEN_SECRET),
      rot.challenge,
      c.var.deps.clock.now(),
    );
    // S7b: verify signatures before touching D1, then update D1 before the DO so a D1 failure
    // never leaves the DO rotated with a stale D1 index; compensate D1 if the DO rejects.
    await requireHybridStatement({
      edPub: rot.new_recovery_auth_pubkey,
      edSig: rot.signature,
      pqPub: rot.new_pq_recovery_auth_pubkey,
      pqSig: rot.pq_signature,
      purpose: "recovery_rotate",
      statement: {
        challenge: rot.challenge,
        account_id: caller.accountId,
        new_recovery_auth_pubkey: rot.new_recovery_auth_pubkey,
        new_pq_recovery_auth_pubkey: rot.new_pq_recovery_auth_pubkey,
      },
      what: "recovery rotation signature",
    });
    await requireUnclaimedRecoveryKeys(c, caller.accountId, {
      recovery: rot.new_recovery_auth_pubkey,
      pqRecovery: rot.new_pq_recovery_auth_pubkey,
    });
    const prev = await c.env.DB.prepare(
      "SELECT recovery_auth_pubkey, pq_recovery_auth_pubkey FROM accounts WHERE account_id = ?",
    )
      .bind(caller.accountId)
      .first<{ recovery_auth_pubkey: string; pq_recovery_auth_pubkey: string }>();
    if (!prev) fail("not_found", "account not found");
    try {
      await c.env.DB.prepare(
        "UPDATE accounts SET recovery_auth_pubkey = ?, pq_recovery_auth_pubkey = ? WHERE account_id = ?",
      )
        .bind(rot.new_recovery_auth_pubkey, rot.new_pq_recovery_auth_pubkey, caller.accountId)
        .run();
    } catch {
      fail("conflict", "recovery key already registered to another account");
    }
    try {
      const info = await accountStub(c.env, caller.accountId).updateBundle(caller, req, checked);
      return c.json(info);
    } catch (err) {
      // Compensate D1 to whatever the DO actually holds, not to the `prev` read at the start:
      // a concurrent or retried rotation may have committed in the DO meanwhile (or this one
      // committed and only the reply was lost), and restoring `prev` would leave D1 and the DO
      // disagreeing, which breaks recovery login for good.
      let keys = {
        recovery: prev.recovery_auth_pubkey,
        pqRecovery: prev.pq_recovery_auth_pubkey,
      };
      try {
        const current = await accountStub(c.env, caller.accountId).getAccount(caller);
        keys = {
          recovery: current.recovery_auth_pubkey,
          pqRecovery: current.pq_recovery_auth_pubkey,
        };
      } catch {
        // DO unreachable: fall back to the previous keys.
      }
      await c.env.DB.prepare(
        "UPDATE accounts SET recovery_auth_pubkey = ?, pq_recovery_auth_pubkey = ? WHERE account_id = ?",
      )
        .bind(keys.recovery, keys.pqRecovery, caller.accountId)
        .run()
        .catch(() => {});
      throw err;
    }
  });

  app.get("/v1/account/invites", async (c) => {
    const caller = await requireAuth(c);
    const invites = await accountStub(c.env, caller.accountId).listInvites(caller);
    return c.json({ invites } satisfies InviteListResponse);
  });

  app.get("/v1/accounts/lookup", async (c) => {
    await requireActiveAuth(c);
    const lisoId = c.req.query("liso_id");
    const accountId = c.req.query("account_id");
    let row: { account_id: string } | null = null;
    if (lisoId) {
      row = await c.env.DB.prepare("SELECT account_id FROM accounts WHERE liso_id = ?")
        .bind(lisoId.toUpperCase())
        .first<{ account_id: string }>();
    } else if (accountId && AccountId.safeParse(accountId).success) {
      row = await c.env.DB.prepare("SELECT account_id FROM accounts WHERE account_id = ?")
        .bind(accountId)
        .first<{ account_id: string }>();
    } else {
      fail("validation_failed", "pass liso_id or account_id");
    }
    if (!row) fail("not_found", "account not found");
    // Keys come from the AccountDO, which verified them; the D1 columns are only a mirror.
    const keys = await accountStub(c.env, row.account_id).publicKeys();
    if (!keys) fail("not_found", "account not found");
    return c.json(keys satisfies AccountLookupResponse);
  });

  app.post("/v1/registration-invites", async (c) => {
    const caller = await requireAuth(c);
    const req = await parseJson(c, RegistrationInviteCreateRequest);
    const mode = registrationMode(c.env);
    if (mode === "owner") {
      const row = await c.env.DB.prepare("SELECT is_admin FROM accounts WHERE account_id = ?")
        .bind(caller.accountId)
        .first<{ is_admin: number }>();
      if (!row?.is_admin) fail("forbidden", "only the server admin can mint invite codes");
    }
    if (!(await accountStub(c.env, caller.accountId).isDeviceActive(caller.deviceId))) {
      fail("device_revoked", "device was revoked");
    }
    const code = inviteCode();
    const now = c.var.deps.clock.now();
    const expiresAt = now + (req.expires_in_seconds ?? 7 * 86400) * 1000;
    await c.env.DB.prepare(
      "INSERT INTO registration_invites (code_hash, created_by, created_at, expires_at) VALUES (?, ?, ?, ?)",
    )
      .bind(await sha256B64(code), caller.accountId, now, expiresAt)
      .run();
    return c.json({ code, expires_at: expiresAt } satisfies RegistrationInviteResponse, 201);
  });

  app.get("/v1/devices", async (c) => {
    const caller = await requireAuth(c);
    const devices = await accountStub(c.env, caller.accountId).listDevices(caller);
    return c.json({ devices } satisfies DeviceListResponse);
  });

  /** PLAN §6.5: revoke, close its socket (4001), tell every vault to refuse its writes. */
  app.post("/v1/devices/:device_id/revoke", async (c) => {
    const caller = await requireAuth(c);
    const target = param(c, "device_id", DeviceId);
    const { device, vaultIds } = await accountStub(c.env, caller.accountId).revokeDevice(
      caller,
      target,
    );
    // S5d: the AccountDO mirror can miss a vault the D1 index knows about; tell both.
    const indexed = await c.env.DB.prepare(
      "SELECT vault_id FROM vault_members_index WHERE account_id = ?",
    )
      .bind(caller.accountId)
      .all<{ vault_id: string }>();
    const all = [...new Set([...vaultIds, ...indexed.results.map((r) => r.vault_id)])];
    await Promise.all(all.map((v) => vaultStub(c.env, v).revokeDevice(caller.accountId, target)));
    emitServerEvent(c, "device.revoked", caller.accountId);
    return c.json({ device } satisfies DeviceResponse);
  });

  /**
   * Account deletion (PLAN §5.2, Apple 5.1.1(v)): requires a fresh identity signature. Deletes
   * owned vaults (with their files), leaves shared ones, declines pending invites, removes D1
   * rows (and the deployment's own per-account rows via PolicyHook.accountDeleted) and wipes
   * the AccountDO. The cascade is `deleteAccountCascade`, shared with operator deletion.
   */
  app.delete("/v1/account", async (c) => {
    const caller = await requireAuth(c);
    const req = await parseJson(c, AccountDeleteRequest);
    const checked = await checkChallenge(
      requireSecret(c.env.TOKEN_SECRET),
      req.challenge,
      c.var.deps.clock.now(),
    );
    const account = accountStub(c.env, caller.accountId);
    await account.verifyDeletion(caller, req.challenge, checked, req.signature, req.pq_signature);
    const result = await deleteAccountCascade(c.env, c.var.deps.policy, caller.accountId, {
      force: req.delete_owned_shared_vaults === true,
    });
    return c.json({
      deleted: true,
      vaults_deleted: result.vaults_deleted,
      vaults_left: result.vaults_left,
    } satisfies AccountDeleteResponse);
  });
}
