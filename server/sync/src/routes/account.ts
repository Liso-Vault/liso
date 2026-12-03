import {
  AccountDeleteRequest,
  type AccountDeleteResponse,
  AccountId,
  type AccountLookupResponse,
  BundleUpdateRequest,
  DeviceId,
  type DeviceListResponse,
  type DeviceResponse,
  type InviteListResponse,
  RegistrationInviteCreateRequest,
  type RegistrationInviteResponse,
} from "@liso/contracts";
import type { Hono } from "hono";
import { registrationMode } from "../lib/config.ts";
import { checkChallenge, randomBytes, requireSecret, sha256B64 } from "../lib/crypto.ts";
import { fail } from "../lib/errors.ts";
import { type AppEnv, accountStub, param, parseJson, requireAuth, vaultStub } from "../lib/http.ts";
import { deleteEmergencyAccessFor, deleteEmergencyKeysForVault } from "./emergency.ts";

const BASE32 = "ABCDEFGHJKLMNPQRSTUVWXYZ23456789";

function inviteCode(): string {
  const bytes = randomBytes(15);
  let out = "";
  for (const b of bytes) out += BASE32[b % 32];
  return `LISO-${out.slice(0, 5)}-${out.slice(5, 10)}-${out.slice(10, 15)}`;
}

export function registerAccountRoutes(app: Hono<AppEnv>): void {
  app.get("/v1/account", async (c) => {
    const caller = await requireAuth(c);
    return c.json(await accountStub(c.env, caller.accountId).getAccount(caller));
  });

  app.put("/v1/account/bundle", async (c) => {
    const caller = await requireAuth(c);
    const req = await parseJson(c, BundleUpdateRequest);
    const checked = req.recovery_rotation
      ? await checkChallenge(
          requireSecret(c.env.TOKEN_SECRET),
          req.recovery_rotation.challenge,
          c.var.deps.clock.now(),
        )
      : null;
    const info = await accountStub(c.env, caller.accountId).updateBundle(caller, req, checked);
    if (req.recovery_rotation) {
      try {
        await c.env.DB.prepare("UPDATE accounts SET recovery_auth_pubkey = ? WHERE account_id = ?")
          .bind(info.recovery_auth_pubkey, caller.accountId)
          .run();
      } catch {
        fail("conflict", "recovery key already registered to another account");
      }
    }
    return c.json(info);
  });

  app.get("/v1/account/invites", async (c) => {
    const caller = await requireAuth(c);
    const invites = await accountStub(c.env, caller.accountId).listInvites(caller);
    return c.json({ invites } satisfies InviteListResponse);
  });

  app.get("/v1/accounts/lookup", async (c) => {
    await requireAuth(c);
    const lisoId = c.req.query("liso_id");
    const accountId = c.req.query("account_id");
    let row: AccountLookupResponse | null = null;
    if (lisoId) {
      row = await c.env.DB.prepare(
        "SELECT account_id, liso_id, identity_pubkey, sharing_pubkey FROM accounts WHERE liso_id = ?",
      )
        .bind(lisoId.toUpperCase())
        .first<AccountLookupResponse>();
    } else if (accountId && AccountId.safeParse(accountId).success) {
      row = await c.env.DB.prepare(
        "SELECT account_id, liso_id, identity_pubkey, sharing_pubkey FROM accounts WHERE account_id = ?",
      )
        .bind(accountId)
        .first<AccountLookupResponse>();
    } else {
      fail("validation_failed", "pass liso_id or account_id");
    }
    if (!row) fail("not_found", "account not found");
    return c.json(row);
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
    return c.json({ device } satisfies DeviceResponse);
  });

  /**
   * Account deletion (PLAN §5.2, Apple 5.1.1(v)): requires a fresh identity signature. Deletes
   * owned vaults (with their files), leaves shared ones, declines pending invites, removes D1
   * rows (and the deployment's own per-account rows via PolicyHook.accountDeleted) and wipes
   * the AccountDO.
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
    await account.verifyDeletion(caller, req.challenge, checked, req.signature);
    const force = req.delete_owned_shared_vaults === true;

    const mirrored = await account.vaultIds();
    const indexed = await c.env.DB.prepare(
      "SELECT vault_id FROM vault_members_index WHERE account_id = ?",
    )
      .bind(caller.accountId)
      .all<{ vault_id: string }>();
    const vaultIds = [...new Set([...mirrored, ...indexed.results.map((r) => r.vault_id)])];

    if (!force) {
      const blocked: string[] = [];
      for (const v of vaultIds) {
        if (await vaultStub(c.env, v).ownedWithOtherMembers(caller.accountId)) blocked.push(v);
      }
      if (blocked.length)
        fail("owner_transfer_required", "transfer ownership of shared vaults first", {
          vaults: blocked,
        });
    }

    const deleted: string[] = [];
    const left: string[] = [];
    for (const v of vaultIds) {
      const r = await vaultStub(c.env, v).removeAccount(caller.accountId, force);
      if (r.action === "deleted") {
        deleted.push(v);
        await c.env.DB.batch([
          c.env.DB.prepare("DELETE FROM vault_index WHERE vault_id = ?").bind(v),
          c.env.DB.prepare("DELETE FROM vault_members_index WHERE vault_id = ?").bind(v),
          deleteEmergencyKeysForVault(c, v),
        ]);
      } else if (r.action === "left") {
        left.push(v);
      }
    }
    for (const inv of await account.listInvites(caller)) {
      try {
        await vaultStub(c.env, inv.vault_id).declineInvite(caller);
      } catch {}
    }
    await c.env.DB.batch([
      c.env.DB.prepare("DELETE FROM vault_members_index WHERE account_id = ?").bind(
        caller.accountId,
      ),
      c.env.DB.prepare("DELETE FROM usage_rollups WHERE account_id = ?").bind(caller.accountId),
      c.env.DB.prepare("DELETE FROM sends WHERE owner_account_id = ?").bind(caller.accountId),
      c.env.DB.prepare("DELETE FROM accounts WHERE account_id = ?").bind(caller.accountId),
      // Keep the code spent (used_by stays non-NULL) but drop the link to the deleted account.
      c.env.DB.prepare(
        "UPDATE registration_invites SET used_by = 'deleted' WHERE used_by = ?",
      ).bind(caller.accountId),
    ]);
    await deleteEmergencyAccessFor(c, caller.accountId);
    await c.var.deps.policy.accountDeleted?.(caller.accountId, c.env);
    await account.destroy();
    return c.json({
      deleted: true,
      vaults_deleted: deleted,
      vaults_left: left,
    } satisfies AccountDeleteResponse);
  });
}
