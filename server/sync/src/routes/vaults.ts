import {
  AccountId,
  type ChangesResponse,
  LIMITS,
  MemberRemoveRequest,
  MemberRoleRequest,
  MutationBatchRequest,
  type MutationBatchResponse,
  type OkResponse,
  RecordId,
  type RecordResponse,
  type RevisionListResponse,
  VaultCreateRequest,
  VaultId,
  VaultInviteRequest,
  type VaultListResponse,
  VaultRotateRequest,
  type VaultSummary,
} from "@liso/contracts";
import type { Hono } from "hono";
import { sweepVaultObjects } from "../lib/account-deletion.ts";
import { fail } from "../lib/errors.ts";
import {
  type AppEnv,
  accountStub,
  type Ctx,
  param,
  parseJson,
  requireActiveAuth,
  requireAuth,
  vaultStub,
} from "../lib/http.ts";
import { deleteEmergencyKeysForVault } from "./emergency.ts";

async function indexMembership(c: Ctx, s: VaultSummary, accountId: string): Promise<void> {
  await c.env.DB.prepare(
    `INSERT INTO vault_members_index (vault_id, account_id, role, updated_at) VALUES (?, ?, ?, ?)
     ON CONFLICT(vault_id, account_id) DO UPDATE SET role = excluded.role, updated_at = excluded.updated_at`,
  )
    .bind(s.vault_id, accountId, s.role, s.updated_at)
    .run();
}

async function unindex(c: Ctx, vaultId: string, accountIds: string[]): Promise<void> {
  if (!accountIds.length) return;
  await c.env.DB.batch(
    accountIds.map((a) =>
      c.env.DB.prepare(
        "DELETE FROM vault_members_index WHERE vault_id = ? AND account_id = ?",
      ).bind(vaultId, a),
    ),
  );
}

export function registerVaultRoutes(app: Hono<AppEnv>): void {
  app.post("/v1/vaults", async (c) => {
    const caller = await requireAuth(c);
    const req = await parseJson(c, VaultCreateRequest);
    if (!(await accountStub(c.env, caller.accountId).isDeviceActive(caller.deviceId))) {
      fail("device_revoked", "device was revoked");
    }
    const decision = await c.var.deps.policy.canCreateVault(caller.accountId, c.env);
    if (!decision.allow) fail(decision.code, decision.message, decision.details);
    const { detail, summary } = await vaultStub(c.env, req.vault_id).create(caller, req);
    await c.env.DB.prepare(
      "INSERT OR IGNORE INTO vault_index (vault_id, owner_account_id, kind, created_at) VALUES (?, ?, ?, ?)",
    )
      .bind(detail.vault_id, caller.accountId, detail.kind, detail.created_at)
      .run();
    await indexMembership(c, summary, caller.accountId);
    return c.json(detail, 201);
  });

  app.get("/v1/vaults", async (c) => {
    const caller = await requireAuth(c);
    const vaults = await accountStub(c.env, caller.accountId).listVaults(caller);
    return c.json({ vaults } satisfies VaultListResponse);
  });

  app.get("/v1/vaults/:vault_id", async (c) => {
    const caller = await requireAuth(c);
    return c.json(await vaultStub(c.env, param(c, "vault_id", VaultId)).get(caller));
  });

  app.delete("/v1/vaults/:vault_id", async (c) => {
    const caller = await requireAuth(c);
    const vaultId = param(c, "vault_id", VaultId);
    await vaultStub(c.env, vaultId).deleteVault(caller);
    await c.env.DB.batch([
      c.env.DB.prepare("DELETE FROM vault_index WHERE vault_id = ?").bind(vaultId),
      c.env.DB.prepare("DELETE FROM vault_members_index WHERE vault_id = ?").bind(vaultId),
      deleteEmergencyKeysForVault(c, vaultId),
    ]);
    // Uploads that finished while the vault was being deleted are no longer referenced by any
    // manifest; sweep the vault's prefix so they do not stay in R2 forever (best effort).
    await sweepVaultObjects(c.env, vaultId).catch(() => 0);
    return c.json({ ok: true } satisfies OkResponse);
  });

  app.get("/v1/vaults/:vault_id/members", async (c) => {
    const caller = await requireAuth(c);
    return c.json(await vaultStub(c.env, param(c, "vault_id", VaultId)).members(caller));
  });

  app.post("/v1/vaults/:vault_id/invites", async (c) => {
    const caller = await requireAuth(c);
    const vaultId = param(c, "vault_id", VaultId);
    const req = await parseJson(c, VaultInviteRequest);
    const inviter = await accountStub(c.env, caller.accountId).publicKeys();
    if (!inviter) fail("unauthorized", "unknown account");
    const invitee = await accountStub(c.env, req.invitee_account_id).publicKeys();
    if (!invitee) fail("not_found", "invitee account not found");
    const vault = vaultStub(c.env, vaultId);
    const policy = c.var.deps.policy;
    if (policy.canAddMember) {
      // Membership first, so the deployment's policy never answers for outsiders (S6q).
      const { members: current } = await vault.members(caller);
      const otherMembers = current.filter(
        (m) =>
          m.role !== "owner" &&
          m.account_id !== req.invitee_account_id &&
          (m.status === "active" || m.status === "invited"),
      ).length;
      const decision = await policy.canAddMember(
        {
          accountId: caller.accountId,
          vaultId,
          inviteeAccountId: req.invitee_account_id,
          role: req.role,
          otherMembers,
        },
        c.env,
      );
      if (!decision.allow) fail(decision.code, decision.message, decision.details);
    }
    const { members } = await vault.invite(
      caller,
      req,
      inviter.identity_pubkey,
      inviter.pq_identity_pubkey,
    );
    return c.json(members, 201);
  });

  app.post("/v1/vaults/:vault_id/invites/accept", async (c) => {
    const caller = await requireAuth(c);
    const vaultId = param(c, "vault_id", VaultId);
    const revoked = await accountStub(c.env, caller.accountId).revokedDeviceIds();
    const { detail, summary } = await vaultStub(c.env, vaultId).acceptInvite(caller, revoked);
    await indexMembership(c, summary, caller.accountId);
    return c.json(detail);
  });

  app.post("/v1/vaults/:vault_id/invites/decline", async (c) => {
    const caller = await requireActiveAuth(c);
    await vaultStub(c.env, param(c, "vault_id", VaultId)).declineInvite(caller);
    return c.json({ ok: true } satisfies OkResponse);
  });

  app.post("/v1/vaults/:vault_id/members/:account_id/remove", async (c) => {
    const caller = await requireAuth(c);
    const vaultId = param(c, "vault_id", VaultId);
    const target = param(c, "account_id", AccountId);
    const req = await parseJson(c, MemberRemoveRequest);
    const { members, dropped } = await vaultStub(c.env, vaultId).removeMember(
      caller,
      target,
      req.rotation,
    );
    await unindex(c, vaultId, dropped);
    return c.json(members);
  });

  app.post("/v1/vaults/:vault_id/members/:account_id/role", async (c) => {
    const caller = await requireAuth(c);
    const vaultId = param(c, "vault_id", VaultId);
    const target = param(c, "account_id", AccountId);
    const req = await parseJson(c, MemberRoleRequest);
    const { members, changed, ownerChanged } = await vaultStub(c.env, vaultId).setRole(
      caller,
      target,
      req.role,
    );
    for (const ch of changed) await indexMembership(c, ch.summary, ch.accountId);
    if (ownerChanged) {
      // Emergency keys the old owner sealed for this vault no longer apply.
      await c.env.DB.batch([
        c.env.DB.prepare("UPDATE vault_index SET owner_account_id = ? WHERE vault_id = ?").bind(
          target,
          vaultId,
        ),
        deleteEmergencyKeysForVault(c, vaultId),
      ]);
    }
    return c.json(members);
  });

  app.post("/v1/vaults/:vault_id/leave", async (c) => {
    const caller = await requireAuth(c);
    const vaultId = param(c, "vault_id", VaultId);
    await vaultStub(c.env, vaultId).leave(caller);
    await unindex(c, vaultId, [caller.accountId]);
    return c.json({ ok: true } satisfies OkResponse);
  });

  app.post("/v1/vaults/:vault_id/rotate", async (c) => {
    const caller = await requireAuth(c);
    const vaultId = param(c, "vault_id", VaultId);
    const req = await parseJson(c, VaultRotateRequest);
    const { members, dropped } = await vaultStub(c.env, vaultId).rotate(caller, req.rotation);
    await unindex(c, vaultId, dropped);
    return c.json(members);
  });

  app.post("/v1/vaults/:vault_id/mutations", async (c) => {
    const caller = await requireAuth(c);
    const vaultId = param(c, "vault_id", VaultId);
    const req = await parseJson(c, MutationBatchRequest, LIMITS.maxMutationBodyBytes);
    const bytes = req.mutations.reduce(
      (n, m) => n + Math.floor(((m.ciphertext?.length ?? 0) * 3) / 4),
      0,
    );
    const vault = vaultStub(c.env, vaultId);
    // Authorize before the policy hook charges anything (S6q). Viewers get per-mutation
    // `forbidden` results from mutate() and are never charged.
    const pre = await vault.authorizeStorage(caller);
    if (pre.canWrite) {
      const decision = await c.var.deps.policy.checkStorage(
        caller.accountId,
        vaultId,
        bytes,
        c.env,
        "records",
      );
      if (!decision.allow) fail(decision.code, decision.message, decision.details);
    }
    const out = await vault.mutate(caller, req.mutations);
    const allApplied = out.results.every((r) => r.status === "applied");
    if (out.results.some((r) => r.status === "applied" && !r.replayed)) {
      const day = new Date(c.var.deps.clock.now()).toISOString().slice(0, 10);
      c.executionCtx.waitUntil(
        c.env.DB.prepare(
          `INSERT INTO usage_rollups (account_id, day, record_bytes, mutations) VALUES (?, ?, ?, ?)
           ON CONFLICT(account_id, day) DO UPDATE SET record_bytes = record_bytes + excluded.record_bytes, mutations = mutations + excluded.mutations`,
        )
          .bind(caller.accountId, day, bytes, req.mutations.length)
          .run()
          .catch(() => {}),
      );
    }
    return c.json(out satisfies MutationBatchResponse, allApplied ? 200 : 409);
  });

  app.get("/v1/vaults/:vault_id/changes", async (c) => {
    const caller = await requireAuth(c);
    const vaultId = param(c, "vault_id", VaultId);
    const since = Number(c.req.query("since") ?? "0");
    const limit = Number(c.req.query("limit") ?? String(LIMITS.changesPageSize));
    if (!Number.isSafeInteger(since) || since < 0)
      fail("validation_failed", "since must be a non-negative integer");
    if (!Number.isSafeInteger(limit) || limit < 1 || limit > LIMITS.changesPageSize) {
      fail("validation_failed", `limit must be 1..${LIMITS.changesPageSize}`);
    }
    const res: ChangesResponse = await vaultStub(c.env, vaultId).changes(caller, since, limit);
    return c.json(res);
  });

  app.get("/v1/vaults/:vault_id/records/:record_id", async (c) => {
    const caller = await requireAuth(c);
    const record = await vaultStub(c.env, param(c, "vault_id", VaultId)).getRecord(
      caller,
      param(c, "record_id", RecordId),
    );
    return c.json({ record } satisfies RecordResponse);
  });

  app.get("/v1/vaults/:vault_id/records/:record_id/revisions", async (c) => {
    const caller = await requireAuth(c);
    const recordId = param(c, "record_id", RecordId);
    const revisions = await vaultStub(c.env, param(c, "vault_id", VaultId)).revisions(
      caller,
      recordId,
    );
    return c.json({ record_id: recordId, revisions } satisfies RevisionListResponse);
  });
}
