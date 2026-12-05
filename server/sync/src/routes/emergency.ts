import {
  type ChangesResponse,
  EMERGENCY_LIMITS,
  type EmergencyGrant,
  type EmergencyGrantListResponse,
  type EmergencyGrantResponse,
  EmergencyInviteRequest,
  type EmergencyKeyEntry,
  EmergencyKeysRequest,
  type EmergencyStatus,
  type EmergencyVault,
  type EmergencyVaultListResponse,
  EmergencyWaitRequest,
  LIMITS,
  type OkResponse,
  Uuid,
  VaultId,
  type VaultKind,
} from "@liso/contracts";
import type { Hono } from "hono";
import type { Caller } from "../durable/account.ts";
import type { Env } from "../env.ts";
import { fail } from "../lib/errors.ts";
import {
  type AppEnv,
  accountStub,
  type Ctx,
  emitServerEvent,
  param,
  parseJson,
  requireAuth,
  vaultStub,
} from "../lib/http.ts";

const DAY_MS = 86_400_000;

/** Crypto-spec §15.5 / §15.9 v3 entry: 4593 bytes decoded = 6124 base64url chars. */
const V3_ENTRY_B64_LENGTH = 6124;
const EMERGENCY_KEYS_BODY_LIMIT = 4 * 1024 * 1024;

type GrantRow = {
  grant_id: string;
  grantor_account_id: string;
  grantee_account_id: string;
  status: EmergencyStatus;
  access_type: "view";
  wait_days: number;
  created_at: number;
  updated_at: number;
  requested_at: number | null;
  approved_at: number | null;
};

type Side = "grantor" | "grantee";

function releaseAt(row: GrantRow): number | null {
  return row.requested_at === null ? null : row.requested_at + row.wait_days * DAY_MS;
}

function toGrant(row: GrantRow, keys?: { vault_id: string; epoch: number }[]): EmergencyGrant {
  const g: EmergencyGrant = {
    grant_id: row.grant_id,
    grantor_account_id: row.grantor_account_id,
    grantee_account_id: row.grantee_account_id,
    status: row.status,
    access_type: row.access_type,
    wait_days: row.wait_days,
    created_at: row.created_at,
    updated_at: row.updated_at,
    requested_at: row.requested_at,
    release_at: releaseAt(row),
    approved_at: row.approved_at,
  };
  if (keys) g.keys = keys;
  return g;
}

/** Authenticated caller whose device is still enrolled (tokens outlive a revocation by minutes). */
async function caller(c: Ctx): Promise<Caller> {
  const who = await requireAuth(c);
  if (!(await accountStub(c.env, who.accountId).isDeviceActive(who.deviceId))) {
    fail("device_revoked", "device was revoked");
  }
  return who;
}

/**
 * The lazy timer: a request whose wait has passed without a rejection becomes approved, at the
 * moment the wait ended. Conditional on the status, so a concurrent reject wins cleanly.
 */
async function settle(c: Ctx, row: GrantRow): Promise<GrantRow> {
  const release = releaseAt(row);
  if (row.status !== "recovery_requested" || release === null) return row;
  const now = c.var.deps.clock.now();
  if (now < release) return row;
  await c.env.DB.prepare(
    `UPDATE emergency_grants SET status = 'recovery_approved', approved_at = ?, updated_at = ?
     WHERE grant_id = ? AND status = 'recovery_requested'`,
  )
    .bind(release, now, row.grant_id)
    .run();
  return (await findGrant(c, row.grant_id)) ?? row;
}

async function findGrant(c: Ctx, grantId: string): Promise<GrantRow | null> {
  return c.env.DB.prepare("SELECT * FROM emergency_grants WHERE grant_id = ?")
    .bind(grantId)
    .first<GrantRow>();
}

/** The grant as seen from one side; anyone else gets `not_found` (existence is not leaked). */
async function grantFor(c: Ctx, side: Side, accountId: string): Promise<GrantRow> {
  const grantId = param(c, "grant_id", Uuid);
  const row = await findGrant(c, grantId);
  const mine =
    row && (side === "grantor" ? row.grantor_account_id : row.grantee_account_id) === accountId;
  if (!row || !mine) fail("not_found", "emergency access grant not found");
  return settle(c, row);
}

async function keyRefs(c: Ctx, grantId: string): Promise<{ vault_id: string; epoch: number }[]> {
  const { results } = await c.env.DB.prepare(
    "SELECT vault_id, epoch FROM emergency_keys WHERE grant_id = ? ORDER BY vault_id, epoch",
  )
    .bind(grantId)
    .all<{ vault_id: string; epoch: number }>();
  return results;
}

async function grantorView(c: Ctx, row: GrantRow): Promise<EmergencyGrant> {
  return toGrant(row, await keyRefs(c, row.grant_id));
}

async function setStatus(
  c: Ctx,
  row: GrantRow,
  status: EmergencyStatus,
  fields: { requested_at?: number | null; approved_at?: number | null } = {},
): Promise<GrantRow> {
  const now = c.var.deps.clock.now();
  const requested = "requested_at" in fields ? fields.requested_at : row.requested_at;
  const approved = "approved_at" in fields ? fields.approved_at : row.approved_at;
  await c.env.DB.prepare(
    `UPDATE emergency_grants SET status = ?, requested_at = ?, approved_at = ?, updated_at = ?
     WHERE grant_id = ?`,
  )
    .bind(status, requested ?? null, approved ?? null, now, row.grant_id)
    .run();
  return (await findGrant(c, row.grant_id)) as GrantRow;
}

/**
 * Stores sealed key entries. Every vault must be owned by the grantor (vault_index); the server
 * cannot check the seal or signature (the contact does, with the grantor's verified identity
 * key), only the shape.
 */
async function storeKeys(c: Ctx, row: GrantRow, keys: EmergencyKeyEntry[]): Promise<void> {
  if (!keys.length) return;
  for (const k of keys) {
    if (k.entry.length !== V3_ENTRY_B64_LENGTH) {
      fail("validation_failed", "each entry must be a v3 (4593B) sealed, signed vault key");
    }
  }
  const vaultIds = [...new Set(keys.map((k) => k.vault_id))];
  const placeholders = vaultIds.map(() => "?").join(",");
  const { results: owned } = await c.env.DB.prepare(
    `SELECT vault_id FROM vault_index WHERE owner_account_id = ? AND vault_id IN (${placeholders})`,
  )
    .bind(row.grantor_account_id, ...vaultIds)
    .all<{ vault_id: string }>();
  const ownedSet = new Set(owned.map((o) => o.vault_id));
  const foreign = vaultIds.filter((v) => !ownedSet.has(v));
  if (foreign.length) {
    fail("forbidden", "emergency access covers only vaults you own", { vaults: foreign });
  }
  const existing = await c.env.DB.prepare(
    "SELECT COUNT(*) AS n FROM emergency_keys WHERE grant_id = ?",
  )
    .bind(row.grant_id)
    .first<{ n: number }>();
  if ((existing?.n ?? 0) + keys.length > EMERGENCY_LIMITS.maxKeysPerGrant) {
    fail("payload_too_large", `a grant holds at most ${EMERGENCY_LIMITS.maxKeysPerGrant} keys`);
  }
  const now = c.var.deps.clock.now();
  await c.env.DB.batch(
    keys.map((k) =>
      c.env.DB.prepare(
        `INSERT INTO emergency_keys (grant_id, vault_id, epoch, entry, created_at) VALUES (?, ?, ?, ?, ?)
         ON CONFLICT(grant_id, vault_id, epoch) DO UPDATE SET entry = excluded.entry, created_at = excluded.created_at`,
      ).bind(row.grant_id, k.vault_id, k.epoch, k.entry, now),
    ),
  );
}

async function deleteGrant(c: Ctx, grantId: string): Promise<void> {
  await c.env.DB.batch([
    c.env.DB.prepare("DELETE FROM emergency_keys WHERE grant_id = ?").bind(grantId),
    c.env.DB.prepare("DELETE FROM emergency_grants WHERE grant_id = ?").bind(grantId),
  ]);
}

/** A released grant, from the contact's side; everything else is `forbidden`. */
async function releasedGrant(c: Ctx, accountId: string): Promise<GrantRow> {
  const row = await grantFor(c, "grantee", accountId);
  if (row.status !== "recovery_approved") {
    fail("forbidden", "emergency access has not been granted");
  }
  return row;
}

/** Removes every grant and key that involves `accountId` (account deletion). */
export async function deleteEmergencyAccessFor(
  c: { env: Pick<Env, "DB"> },
  accountId: string,
): Promise<void> {
  await c.env.DB.batch([
    c.env.DB.prepare(
      `DELETE FROM emergency_keys WHERE grant_id IN (
         SELECT grant_id FROM emergency_grants WHERE grantor_account_id = ? OR grantee_account_id = ?)`,
    ).bind(accountId, accountId),
    c.env.DB.prepare(
      "DELETE FROM emergency_grants WHERE grantor_account_id = ? OR grantee_account_id = ?",
    ).bind(accountId, accountId),
  ]);
}

/** Drops released key material for a vault that was deleted or changed owner. */
export function deleteEmergencyKeysForVault(c: { env: Pick<Env, "DB"> }, vaultId: string) {
  return c.env.DB.prepare("DELETE FROM emergency_keys WHERE vault_id = ?").bind(vaultId);
}

/**
 * Emergency access, view only (Bitwarden-style). The server stores sealed vault keys and serves
 * them, plus the matching vaults' change feeds, to the trusted contact only once a request was
 * approved early or its wait passed without a rejection. Deployments gate naming a contact
 * through `PolicyHook.canInviteEmergencyContact` (default allow).
 */
export function registerEmergencyRoutes(app: Hono<AppEnv>): void {
  // ------------------------------------------------------------------ grantor

  app.get("/v1/emergency/contacts", async (c) => {
    const me = await caller(c);
    const { results } = await c.env.DB.prepare(
      "SELECT * FROM emergency_grants WHERE grantor_account_id = ? ORDER BY created_at",
    )
      .bind(me.accountId)
      .all<GrantRow>();
    const grants: EmergencyGrant[] = [];
    for (const r of results) grants.push(await grantorView(c, await settle(c, r)));
    return c.json({ grants } satisfies EmergencyGrantListResponse);
  });

  app.post("/v1/emergency/contacts", async (c) => {
    const me = await caller(c);
    const req = await parseJson(c, EmergencyInviteRequest);
    if (req.grantee_account_id === me.accountId) {
      fail("validation_failed", "you cannot be your own trusted contact");
    }
    const grantee = await c.env.DB.prepare("SELECT 1 AS ok FROM accounts WHERE account_id = ?")
      .bind(req.grantee_account_id)
      .first<{ ok: number }>();
    if (!grantee) fail("not_found", "account not found");
    const dup = await c.env.DB.prepare(
      "SELECT 1 AS ok FROM emergency_grants WHERE grantor_account_id = ? AND grantee_account_id = ?",
    )
      .bind(me.accountId, req.grantee_account_id)
      .first<{ ok: number }>();
    if (dup) fail("conflict", "this account is already a trusted contact");
    const count = await c.env.DB.prepare(
      "SELECT COUNT(*) AS n FROM emergency_grants WHERE grantor_account_id = ?",
    )
      .bind(me.accountId)
      .first<{ n: number }>();
    const contacts = count?.n ?? 0;
    if (contacts >= EMERGENCY_LIMITS.maxContacts) {
      fail("validation_failed", `at most ${EMERGENCY_LIMITS.maxContacts} trusted contacts`, {
        reason: "emergency_contact_limit",
        limit: EMERGENCY_LIMITS.maxContacts,
      });
    }
    const policy = c.var.deps.policy;
    if (policy.canInviteEmergencyContact) {
      const decision = await policy.canInviteEmergencyContact(
        { accountId: me.accountId, granteeAccountId: req.grantee_account_id, contacts },
        c.env,
      );
      if (!decision.allow) fail(decision.code, decision.message, decision.details);
    }
    const now = c.var.deps.clock.now();
    const grantId = crypto.randomUUID();
    await c.env.DB.prepare(
      `INSERT INTO emergency_grants (grant_id, grantor_account_id, grantee_account_id, status,
         access_type, wait_days, created_at, updated_at, requested_at, approved_at)
       VALUES (?, ?, ?, 'invited', 'view', ?, ?, ?, NULL, NULL)`,
    )
      .bind(grantId, me.accountId, req.grantee_account_id, req.wait_days, now, now)
      .run();
    const row = (await findGrant(c, grantId)) as GrantRow;
    emitServerEvent(c, "emergency.invited", me.accountId);
    return c.json({ grant: await grantorView(c, row) } satisfies EmergencyGrantResponse, 201);
  });

  app.post("/v1/emergency/contacts/:grant_id/confirm", async (c) => {
    const me = await caller(c);
    const row = await grantFor(c, "grantor", me.accountId);
    const req = await parseJson(c, EmergencyKeysRequest, EMERGENCY_KEYS_BODY_LIMIT);
    if (row.status !== "accepted") {
      fail("conflict", `only an accepted grant can be confirmed (status ${row.status})`);
    }
    await storeKeys(c, row, req.keys);
    const out = await setStatus(c, row, "confirmed");
    return c.json({ grant: await grantorView(c, out) } satisfies EmergencyGrantResponse);
  });

  app.post("/v1/emergency/contacts/:grant_id/keys", async (c) => {
    const me = await caller(c);
    const row = await grantFor(c, "grantor", me.accountId);
    const req = await parseJson(c, EmergencyKeysRequest, EMERGENCY_KEYS_BODY_LIMIT);
    if (row.status === "invited" || row.status === "accepted") {
      fail("conflict", "confirm the trusted contact first");
    }
    await storeKeys(c, row, req.keys);
    return c.json({ grant: await grantorView(c, row) } satisfies EmergencyGrantResponse);
  });

  app.post("/v1/emergency/contacts/:grant_id/wait", async (c) => {
    const me = await caller(c);
    const row = await grantFor(c, "grantor", me.accountId);
    const req = await parseJson(c, EmergencyWaitRequest);
    await c.env.DB.prepare(
      "UPDATE emergency_grants SET wait_days = ?, updated_at = ? WHERE grant_id = ?",
    )
      .bind(req.wait_days, c.var.deps.clock.now(), row.grant_id)
      .run();
    const out = await settle(c, (await findGrant(c, row.grant_id)) as GrantRow);
    return c.json({ grant: await grantorView(c, out) } satisfies EmergencyGrantResponse);
  });

  app.post("/v1/emergency/contacts/:grant_id/approve", async (c) => {
    const me = await caller(c);
    const row = await grantFor(c, "grantor", me.accountId);
    let out = row;
    if (row.status === "recovery_requested") {
      out = await setStatus(c, row, "recovery_approved", {
        approved_at: c.var.deps.clock.now(),
      });
      emitServerEvent(c, "emergency.approved", me.accountId);
    } else if (row.status !== "recovery_approved") {
      fail("conflict", "there is no open request to approve");
    }
    return c.json({ grant: await grantorView(c, out) } satisfies EmergencyGrantResponse);
  });

  app.post("/v1/emergency/contacts/:grant_id/reject", async (c) => {
    const me = await caller(c);
    const row = await grantFor(c, "grantor", me.accountId);
    if (row.status !== "recovery_requested" && row.status !== "recovery_approved") {
      fail("conflict", "there is no open request to reject");
    }
    const out = await setStatus(c, row, "confirmed", { requested_at: null, approved_at: null });
    emitServerEvent(c, "emergency.rejected", me.accountId);
    return c.json({ grant: await grantorView(c, out) } satisfies EmergencyGrantResponse);
  });

  app.delete("/v1/emergency/contacts/:grant_id", async (c) => {
    const me = await caller(c);
    const row = await grantFor(c, "grantor", me.accountId);
    await deleteGrant(c, row.grant_id);
    return c.json({ ok: true } satisfies OkResponse);
  });

  // ------------------------------------------------------------------ trusted contact

  app.get("/v1/emergency/granted", async (c) => {
    const me = await caller(c);
    const { results } = await c.env.DB.prepare(
      "SELECT * FROM emergency_grants WHERE grantee_account_id = ? ORDER BY created_at",
    )
      .bind(me.accountId)
      .all<GrantRow>();
    const grants: EmergencyGrant[] = [];
    for (const r of results) grants.push(toGrant(await settle(c, r)));
    return c.json({ grants } satisfies EmergencyGrantListResponse);
  });

  app.post("/v1/emergency/granted/:grant_id/accept", async (c) => {
    const me = await caller(c);
    const row = await grantFor(c, "grantee", me.accountId);
    let out = row;
    if (row.status === "invited") out = await setStatus(c, row, "accepted");
    return c.json({ grant: toGrant(out) } satisfies EmergencyGrantResponse);
  });

  app.post("/v1/emergency/granted/:grant_id/request", async (c) => {
    const me = await caller(c);
    const row = await grantFor(c, "grantee", me.accountId);
    let out = row;
    if (row.status === "confirmed") {
      out = await settle(
        c,
        await setStatus(c, row, "recovery_requested", {
          requested_at: c.var.deps.clock.now(),
          approved_at: null,
        }),
      );
      emitServerEvent(c, "emergency.requested", me.accountId);
    } else if (row.status === "invited" || row.status === "accepted") {
      fail("conflict", "the grantor has not confirmed you yet");
    }
    return c.json({ grant: toGrant(out) } satisfies EmergencyGrantResponse);
  });

  app.delete("/v1/emergency/granted/:grant_id", async (c) => {
    const me = await caller(c);
    const row = await grantFor(c, "grantee", me.accountId);
    await deleteGrant(c, row.grant_id);
    return c.json({ ok: true } satisfies OkResponse);
  });

  app.get("/v1/emergency/granted/:grant_id/vaults", async (c) => {
    const me = await caller(c);
    const row = await releasedGrant(c, me.accountId);
    const { results } = await c.env.DB.prepare(
      `SELECT k.vault_id AS vault_id, k.epoch AS epoch, k.entry AS entry, v.kind AS kind
       FROM emergency_keys k JOIN vault_index v ON v.vault_id = k.vault_id
       WHERE k.grant_id = ? AND v.owner_account_id = ?
       ORDER BY k.vault_id, k.epoch`,
    )
      .bind(row.grant_id, row.grantor_account_id)
      .all<{ vault_id: string; epoch: number; entry: string; kind: VaultKind }>();
    const byVault = new Map<string, EmergencyVault>();
    for (const r of results) {
      let v = byVault.get(r.vault_id);
      if (!v) {
        v = { vault_id: r.vault_id, kind: r.kind, sealed_vault_keys: {} };
        byVault.set(r.vault_id, v);
      }
      v.sealed_vault_keys[String(r.epoch)] = r.entry;
    }
    return c.json({
      grant_id: row.grant_id,
      grantor_account_id: row.grantor_account_id,
      vaults: [...byVault.values()],
    } satisfies EmergencyVaultListResponse);
  });

  app.get("/v1/emergency/granted/:grant_id/vaults/:vault_id/changes", async (c) => {
    const me = await caller(c);
    const row = await releasedGrant(c, me.accountId);
    const vaultId = param(c, "vault_id", VaultId);
    const since = Number(c.req.query("since") ?? "0");
    const limit = Number(c.req.query("limit") ?? String(LIMITS.changesPageSize));
    if (!Number.isSafeInteger(since) || since < 0)
      fail("validation_failed", "since must be a non-negative integer");
    if (!Number.isSafeInteger(limit) || limit < 1 || limit > LIMITS.changesPageSize) {
      fail("validation_failed", `limit must be 1..${LIMITS.changesPageSize}`);
    }
    const covered = await c.env.DB.prepare(
      `SELECT 1 AS ok FROM emergency_keys k JOIN vault_index v ON v.vault_id = k.vault_id
       WHERE k.grant_id = ? AND k.vault_id = ? AND v.owner_account_id = ? LIMIT 1`,
    )
      .bind(row.grant_id, vaultId, row.grantor_account_id)
      .first<{ ok: number }>();
    if (!covered) fail("forbidden", "this vault is not covered by the grant");
    const res: ChangesResponse = await vaultStub(c.env, vaultId).emergencyChanges(
      row.grantor_account_id,
      since,
      limit,
    );
    return c.json(res);
  });
}
