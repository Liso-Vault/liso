import { DurableObject } from "cloudflare:workers";
import {
  type AccountEvent,
  type ErrorCode,
  type FileCreateRequest,
  type FileInfo,
  fromB64Url,
  type KeyRotation,
  LIMITS,
  type MemberInfo,
  type MemberStatus,
  type MembershipChange,
  type Mutation,
  type MutationResult,
  type RecordRevision,
  type SealedKeys,
  toB64Url,
  type VaultCreateRequest,
  type VaultDetail,
  type VaultInvite,
  type VaultInviteRequest,
  type VaultKind,
  type VaultMembersResponse,
  type VaultRecord,
  type VaultRole,
  type VaultSummary,
} from "@liso/contracts";
import type { Env } from "../env.ts";
import {
  type BlobStore,
  blobStoreFromEnv,
  fileObjectKey,
  type UploadedPart,
} from "../hooks/blobstore.ts";
import { systemClock } from "../hooks/clock.ts";
import { staleUploadMs } from "../lib/config.ts";
import { requireHybridStatement } from "../lib/crypto.ts";
import { fail } from "../lib/errors.ts";
import { exposeRpc, rpcStub } from "../lib/rpc.ts";
import type { Caller } from "./account.ts";

const DAY_MS = 86_400_000;
const APPLIED_MUTATION_TTL_MS = 7 * DAY_MS;
const WRITE_ROLES: VaultRole[] = ["owner", "admin", "editor"];
const MANAGE_ROLES: VaultRole[] = ["owner", "admin"];
/**
 * Byte budget for one `/changes` page (S11c). The row cap alone (LIMITS.changesPageSize) allows
 * about 170 MB of base64 ciphertext; clients page with `has_more`, so the cap is server-local.
 */
export const CHANGES_PAGE_BYTES = 4 * 1024 * 1024;
/** Serialized size estimate of one record besides its ciphertext (ids, numbers, JSON keys). */
const CHANGE_ROW_OVERHEAD_BYTES = 512;
/** Crypto-spec §15.5 shared vault key entry v3: 4593 bytes decoded = 6124 base64url chars. */
const V3_SEALED_KEY_LENGTH = 6124;

function requireV3SealedEntries(entries: Iterable<string>): void {
  for (const entry of entries) {
    if (entry.length !== V3_SEALED_KEY_LENGTH) {
      fail("validation_failed", "shared vault key entries must be v3 (4593B)");
    }
  }
}

type RecordRow = {
  record_id: string;
  record_type: string;
  rev: number;
  seq: number;
  key_epoch: number;
  ciphertext: ArrayBuffer | null;
  updated_by_device: string;
  updated_at: number;
  deleted_at: number | null;
};

type MemberRow = {
  account_id: string;
  role: VaultRole;
  sealed_vault_keys: string;
  invited_by: string | null;
  invite_sig: string | null;
  pq_invite_sig: string | null;
  invite_created_at: number | null;
  status: MemberStatus;
  updated_at: number;
};

type FileRow = {
  file_id: string;
  size: number;
  status: "pending" | "committed";
  uploaded: number;
  part_size: number;
  part_count: number;
  upload_id: string;
  parts: string;
  created_at: number;
  committed_at: number | null;
  created_by: string;
};

interface VaultMeta {
  vault_id: string;
  kind: VaultKind;
  owner_account_id: string;
  created_at: number;
  current_epoch: number;
  seq: number;
}

export interface MutationOutcome {
  vault_id: string;
  seq: number;
  results: MutationResult[];
}

/** Members to tidy in D1 / AccountDOs after a structural change. */
export interface MembershipEffects {
  members: VaultMembersResponse;
  /** Accounts whose D1 index row and AccountDO mirror must be dropped. */
  dropped: string[];
}

/**
 * One per vault (PLAN §6.2): records with a `seq` change feed (no sync_log), revisions pruned
 * by alarm, authoritative members and key epochs, idempotent mutations, files, fan-out.
 */
export class VaultDO extends DurableObject<Env> {
  private readonly sql: SqlStorage;
  protected clock = systemClock;

  constructor(ctx: DurableObjectState, env: Env) {
    super(ctx, env);
    this.sql = ctx.storage.sql;
    ctx.blockConcurrencyWhile(async () => this.migrate());
  }

  /** Override to plug in another BlobStore (PLAN §6.8). */
  protected blobStore(): BlobStore | null {
    return blobStoreFromEnv(this.env);
  }

  private migrate(): void {
    this.sql.exec(`
      CREATE TABLE IF NOT EXISTS meta (key TEXT PRIMARY KEY, value TEXT NOT NULL);
      CREATE TABLE IF NOT EXISTS records (
        record_id TEXT PRIMARY KEY,
        record_type TEXT NOT NULL,
        rev INTEGER NOT NULL,
        seq INTEGER NOT NULL,
        key_epoch INTEGER NOT NULL,
        ciphertext BLOB,
        updated_by_device TEXT NOT NULL,
        updated_at INTEGER NOT NULL,
        deleted_at INTEGER
      );
      CREATE UNIQUE INDEX IF NOT EXISTS records_seq ON records (seq);
      CREATE TABLE IF NOT EXISTS record_revisions (
        record_id TEXT NOT NULL,
        rev INTEGER NOT NULL,
        key_epoch INTEGER NOT NULL,
        ciphertext BLOB,
        updated_by_device TEXT NOT NULL,
        created_at INTEGER NOT NULL,
        PRIMARY KEY (record_id, rev)
      );
      CREATE INDEX IF NOT EXISTS record_revisions_created ON record_revisions (created_at);
      CREATE TABLE IF NOT EXISTS members (
        account_id TEXT PRIMARY KEY,
        role TEXT NOT NULL,
        sealed_vault_keys TEXT NOT NULL,
        invited_by TEXT,
        invite_sig TEXT,
        invite_created_at INTEGER,
        status TEXT NOT NULL,
        updated_at INTEGER NOT NULL
      );
      CREATE TABLE IF NOT EXISTS key_epochs (epoch INTEGER PRIMARY KEY, created_at INTEGER NOT NULL, created_by TEXT NOT NULL);
      CREATE TABLE IF NOT EXISTS applied_mutations (mutation_id TEXT PRIMARY KEY, result TEXT NOT NULL, created_at INTEGER NOT NULL);
      CREATE TABLE IF NOT EXISTS device_revocations (
        account_id TEXT NOT NULL,
        device_id TEXT NOT NULL,
        revoked_at INTEGER NOT NULL,
        PRIMARY KEY (account_id, device_id)
      );
      CREATE TABLE IF NOT EXISTS files (
        file_id TEXT PRIMARY KEY,
        size INTEGER NOT NULL,
        status TEXT NOT NULL,
        uploaded INTEGER NOT NULL DEFAULT 0,
        part_size INTEGER NOT NULL,
        part_count INTEGER NOT NULL,
        upload_id TEXT NOT NULL,
        parts TEXT NOT NULL DEFAULT '{}',
        created_at INTEGER NOT NULL,
        committed_at INTEGER,
        created_by TEXT NOT NULL
      );
    `);
    // S5e: revocations used to be keyed by device_id alone, so any member could enroll a
    // victim's (visible) device id in their own account and revoke it. Device ids are only
    // unique per account; copy old rows over under their recorded account (idempotent; the
    // legacy table is no longer read).
    const legacy = this.sql
      .exec("SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = 'revoked_devices'")
      .toArray().length;
    if (legacy) {
      this.sql.exec(
        `INSERT OR IGNORE INTO device_revocations (account_id, device_id, revoked_at)
         SELECT account_id, device_id, revoked_at FROM revoked_devices`,
      );
    }
    // SPEC §10.3: hybrid ML-DSA-65 co-signature on invites from accounts with a PQ identity key.
    const memberCols = this.sql
      .exec<{ name: string }>("PRAGMA table_info(members)")
      .toArray()
      .map((c) => c.name);
    if (!memberCols.includes("pq_invite_sig")) {
      this.sql.exec("ALTER TABLE members ADD COLUMN pq_invite_sig TEXT");
    }
  }

  private recordRevocation(accountId: string, deviceId: string): void {
    this.sql.exec(
      "INSERT OR IGNORE INTO device_revocations (account_id, device_id, revoked_at) VALUES (?, ?, ?)",
      accountId,
      deviceId,
      this.clock.now(),
    );
  }

  private isRevoked(accountId: string, deviceId: string): boolean {
    return (
      this.sql
        .exec(
          "SELECT 1 FROM device_revocations WHERE account_id = ? AND device_id = ?",
          accountId,
          deviceId,
        )
        .toArray().length > 0
    );
  }

  // -------------------------------------------------------------------------------------------
  // Helpers
  // -------------------------------------------------------------------------------------------

  private loadMeta(): VaultMeta | null {
    const row = this.sql
      .exec<{ value: string }>("SELECT value FROM meta WHERE key = 'vault'")
      .toArray()[0];
    return row ? (JSON.parse(row.value) as VaultMeta) : null;
  }

  private requireMeta(): VaultMeta {
    return this.loadMeta() ?? fail("not_found", "vault not found");
  }

  private saveMeta(m: VaultMeta): void {
    this.sql.exec(
      "INSERT INTO meta (key, value) VALUES ('vault', ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value",
      JSON.stringify(m),
    );
  }

  private member(accountId: string): MemberRow | null {
    return (
      this.sql
        .exec<MemberRow>("SELECT * FROM members WHERE account_id = ?", accountId)
        .toArray()[0] ?? null
    );
  }

  private activeMembers(): MemberRow[] {
    return this.sql.exec<MemberRow>("SELECT * FROM members WHERE status = 'active'").toArray();
  }

  /** Active member check plus device revocation check. */
  private authorize(caller: Caller, roles?: VaultRole[]): { meta: VaultMeta; me: MemberRow } {
    const meta = this.requireMeta();
    const me = this.member(caller.accountId);
    if (me?.status !== "active") fail("forbidden", "not a member of this vault");
    if (this.isRevoked(caller.accountId, caller.deviceId)) {
      fail("device_revoked", "device was revoked");
    }
    if (roles && !roles.includes(me.role)) fail("forbidden", `requires role ${roles.join("|")}`);
    return { meta, me };
  }

  private toRecord(r: RecordRow): VaultRecord {
    return {
      record_id: r.record_id,
      record_type: r.record_type,
      rev: r.rev,
      seq: r.seq,
      key_epoch: r.key_epoch,
      ciphertext: r.ciphertext ? toB64Url(new Uint8Array(r.ciphertext)) : null,
      updated_by_device: r.updated_by_device,
      updated_at: r.updated_at,
      deleted_at: r.deleted_at,
    };
  }

  private memberInfo(m: MemberRow, includeKeys: boolean): MemberInfo {
    const info: MemberInfo = {
      account_id: m.account_id,
      role: m.role,
      status: m.status,
      invited_by: m.invited_by,
      invite_sig: m.invite_sig,
      pq_invite_sig: m.pq_invite_sig,
      invite_created_at: m.invite_created_at,
      updated_at: m.updated_at,
    };
    if (includeKeys) info.sealed_vault_keys = JSON.parse(m.sealed_vault_keys) as SealedKeys;
    return info;
  }

  private membersResponse(caller: Caller): VaultMembersResponse {
    const meta = this.requireMeta();
    const rows = this.sql.exec<MemberRow>("SELECT * FROM members ORDER BY updated_at").toArray();
    return {
      vault_id: meta.vault_id,
      current_epoch: meta.current_epoch,
      members: rows.map((m) => this.memberInfo(m, m.account_id === caller.accountId)),
    };
  }

  private detail(meta: VaultMeta, me: MemberRow): VaultDetail {
    return {
      vault_id: meta.vault_id,
      kind: meta.kind,
      owner_account_id: meta.owner_account_id,
      current_epoch: meta.current_epoch,
      seq: meta.seq,
      my_role: me.role,
      my_sealed_vault_keys: JSON.parse(me.sealed_vault_keys) as SealedKeys,
      created_at: meta.created_at,
    };
  }

  summaryFor(meta: VaultMeta, m: MemberRow): VaultSummary {
    return {
      vault_id: meta.vault_id,
      kind: meta.kind,
      role: m.role,
      status: m.status,
      updated_at: m.updated_at,
    };
  }

  /** Sends `event` to each account's AccountDO (RPC). Failures are ignored: clients catch up by `since`. */
  private async fanOut(accountIds: Iterable<string>, event: AccountEvent): Promise<void> {
    const ids = [...new Set(accountIds)];
    await Promise.allSettled(
      ids.map((id) => rpcStub(this.env.ACCOUNT.get(this.env.ACCOUNT.idFromName(id))).notify(event)),
    );
  }

  private async membershipEvent(
    change: MembershipChange,
    accountId: string,
    role: VaultRole | null,
    extraRecipients: string[] = [],
  ): Promise<void> {
    const meta = this.requireMeta();
    const recipients = [...this.activeMembers().map((m) => m.account_id), ...extraRecipients];
    await this.fanOut(recipients, {
      type: "membership_changed",
      vault_id: meta.vault_id,
      kind: meta.kind,
      change,
      account_id: accountId,
      role,
      current_epoch: meta.current_epoch,
    });
  }

  private async ensureAlarm(at: number): Promise<void> {
    const current = await this.ctx.storage.getAlarm();
    if (current === null || current > at) await this.ctx.storage.setAlarm(at);
  }

  // -------------------------------------------------------------------------------------------
  // Vault lifecycle
  // -------------------------------------------------------------------------------------------

  async create(
    caller: Caller,
    req: VaultCreateRequest,
  ): Promise<{ detail: VaultDetail; summary: VaultSummary }> {
    const existing = this.loadMeta();
    if (existing) {
      const me = this.member(caller.accountId);
      if (existing.owner_account_id === caller.accountId && me) {
        return { detail: this.detail(existing, me), summary: this.summaryFor(existing, me) }; // idempotent retry
      }
      fail("conflict", "vault id already exists");
    }
    if (!req.sealed_vault_keys["1"])
      fail("validation_failed", "sealed_vault_keys must contain epoch 1");
    if (req.kind === "shared") requireV3SealedEntries(Object.values(req.sealed_vault_keys));
    const now = this.clock.now();
    const meta: VaultMeta = {
      vault_id: req.vault_id,
      kind: req.kind,
      owner_account_id: caller.accountId,
      created_at: now,
      current_epoch: 1,
      seq: 0,
    };
    this.saveMeta(meta);
    this.sql.exec(
      "INSERT INTO key_epochs (epoch, created_at, created_by) VALUES (1, ?, ?)",
      now,
      caller.accountId,
    );
    this.sql.exec(
      `INSERT INTO members (account_id, role, sealed_vault_keys, invited_by, invite_sig, invite_created_at, status, updated_at)
       VALUES (?, 'owner', ?, NULL, NULL, NULL, 'active', ?)`,
      caller.accountId,
      JSON.stringify(req.sealed_vault_keys),
      now,
    );
    const me = this.member(caller.accountId) as MemberRow;
    await this.membershipEvent("created", caller.accountId, "owner");
    return { detail: this.detail(meta, me), summary: this.summaryFor(meta, me) };
  }

  async get(caller: Caller): Promise<VaultDetail> {
    const { meta, me } = this.authorize(caller);
    return this.detail(meta, me);
  }

  async members(caller: Caller): Promise<VaultMembersResponse> {
    this.authorize(caller);
    return this.membersResponse(caller);
  }

  /**
   * Owner only. Deletes records, files (R2) and storage; returns every account to unlink and
   * how many file rows had their R2 object deleted or upload aborted.
   */
  async deleteVault(caller: Caller | null): Promise<{ accounts: string[]; files: number }> {
    const meta = this.requireMeta();
    if (caller) this.authorize(caller, ["owner"]);
    const all = this.sql.exec<MemberRow>("SELECT * FROM members").toArray();
    const active = all.filter((m) => m.status === "active").map((m) => m.account_id);
    const invited = all.filter((m) => m.status === "invited").map((m) => m.account_id);
    await this.fanOut(active, {
      type: "membership_changed",
      vault_id: meta.vault_id,
      kind: meta.kind,
      change: "deleted",
      account_id: meta.owner_account_id,
      role: null,
      current_epoch: meta.current_epoch,
    });
    await Promise.allSettled(
      invited.map((id) =>
        rpcStub(this.env.ACCOUNT.get(this.env.ACCOUNT.idFromName(id))).removeInvite(meta.vault_id),
      ),
    );
    await Promise.allSettled(
      [...active, ...invited].map((id) =>
        rpcStub(this.env.ACCOUNT.get(this.env.ACCOUNT.idFromName(id))).dropVault(meta.vault_id),
      ),
    );
    const files = await this.deleteFileObjects(meta.vault_id);
    await this.wipeStorage();
    return { accounts: all.map((m) => m.account_id), files };
  }

  /** Deletes (or aborts) the R2 object of every file row; returns how many rows were handled. */
  private async deleteFileObjects(vaultId: string): Promise<number> {
    const store = this.blobStore();
    if (!store) return 0;
    const files = this.sql.exec<FileRow>("SELECT * FROM files").toArray();
    for (const f of files) {
      const key = fileObjectKey(vaultId, f.file_id);
      if (f.uploaded) await store.delete([key]);
      else await store.abortMultipart(key, f.upload_id);
    }
    return files.length;
  }

  private async wipeStorage(): Promise<void> {
    await this.ctx.storage.deleteAlarm();
    await this.ctx.storage.deleteAll();
    this.migrate();
  }

  /**
   * Operator account deletion only (`deleteAccountCascade` with `operator: true`): wipes a vault
   * whose D1 index names the deleted account as owner but whose storage has no vault meta
   * (partial data). Deletes any file objects still listed, then all storage.
   */
  async purgeOrphan(vaultId: string): Promise<{ files: number }> {
    if (this.loadMeta()) fail("conflict", "vault has meta; use removeAccount");
    const files = await this.deleteFileObjects(vaultId);
    await this.wipeStorage();
    return { files };
  }

  // -------------------------------------------------------------------------------------------
  // Membership
  // -------------------------------------------------------------------------------------------

  async invite(
    caller: Caller,
    req: VaultInviteRequest,
    inviterIdentityPub: string,
    inviterPqIdentityPub: string,
  ): Promise<{ members: VaultMembersResponse; invite: VaultInvite }> {
    const { meta, me } = this.authorize(caller, MANAGE_ROLES);
    if (req.role === "owner")
      fail("validation_failed", "invite as owner is not allowed; transfer ownership after joining");
    if (req.role === "admin" && me.role !== "owner")
      fail("forbidden", "only the owner can invite admins");
    if (req.invitee_account_id === caller.accountId)
      fail("validation_failed", "cannot invite yourself");
    const existing = this.member(req.invitee_account_id);
    if (existing?.status === "active") fail("conflict", "already a member");
    if (!req.sealed_vault_keys[String(meta.current_epoch)]) {
      fail(
        "validation_failed",
        `sealed_vault_keys must include the current epoch ${meta.current_epoch}`,
      );
    }
    requireV3SealedEntries(Object.values(req.sealed_vault_keys));
    await requireHybridStatement({
      edPub: inviterIdentityPub,
      edSig: req.invite_sig,
      pqPub: inviterPqIdentityPub,
      pqSig: req.pq_invite_sig,
      purpose: "vault_invite",
      statement: {
        vault_id: meta.vault_id,
        inviter_account_id: caller.accountId,
        invitee_account_id: req.invitee_account_id,
        role: req.role,
        sealed_vault_keys: req.sealed_vault_keys,
        created_at: req.created_at,
      },
      what: "invite signature",
    });
    const now = this.clock.now();
    this.sql.exec(
      `INSERT INTO members (account_id, role, sealed_vault_keys, invited_by, invite_sig, pq_invite_sig, invite_created_at, status, updated_at)
       VALUES (?, ?, ?, ?, ?, ?, ?, 'invited', ?)
       ON CONFLICT(account_id) DO UPDATE SET role = excluded.role, sealed_vault_keys = excluded.sealed_vault_keys,
         invited_by = excluded.invited_by, invite_sig = excluded.invite_sig, pq_invite_sig = excluded.pq_invite_sig,
         invite_created_at = excluded.invite_created_at, status = 'invited', updated_at = excluded.updated_at`,
      req.invitee_account_id,
      req.role,
      JSON.stringify(req.sealed_vault_keys),
      caller.accountId,
      req.invite_sig,
      req.pq_invite_sig,
      req.created_at,
      now,
    );
    const invite: VaultInvite = {
      vault_id: meta.vault_id,
      kind: meta.kind,
      inviter_account_id: caller.accountId,
      invitee_account_id: req.invitee_account_id,
      role: req.role,
      sealed_vault_keys: req.sealed_vault_keys,
      created_at: req.created_at,
      invite_sig: req.invite_sig,
      pq_invite_sig: req.pq_invite_sig,
    };
    await rpcStub(
      this.env.ACCOUNT.get(this.env.ACCOUNT.idFromName(req.invitee_account_id)),
    ).addInvite(invite);
    await this.membershipEvent("invited", req.invitee_account_id, req.role);
    return { members: this.membersResponse(caller), invite };
  }

  async acceptInvite(
    caller: Caller,
    revokedDevices: string[],
  ): Promise<{ detail: VaultDetail; summary: VaultSummary }> {
    const meta = this.requireMeta();
    const m = this.member(caller.accountId);
    if (m?.status !== "invited") fail("not_found", "no pending invite");
    for (const d of revokedDevices) this.recordRevocation(caller.accountId, d);
    if (revokedDevices.includes(caller.deviceId)) fail("device_revoked", "device was revoked");
    this.sql.exec(
      "UPDATE members SET status = 'active', updated_at = ? WHERE account_id = ?",
      this.clock.now(),
      caller.accountId,
    );
    const me = this.member(caller.accountId) as MemberRow;
    await rpcStub(this.env.ACCOUNT.get(this.env.ACCOUNT.idFromName(caller.accountId))).removeInvite(
      meta.vault_id,
    );
    await this.membershipEvent("joined", caller.accountId, me.role);
    return { detail: this.detail(meta, me), summary: this.summaryFor(meta, me) };
  }

  async declineInvite(caller: Caller): Promise<void> {
    await this.decline(caller.accountId);
  }

  /**
   * Declines `accountId`'s pending invite without a device caller. Only account deletion calls
   * it (`deleteAccountCascade`), after the deletion itself was authorized.
   */
  async declineInviteFor(accountId: string): Promise<void> {
    await this.decline(accountId);
  }

  // Public RPC methods are wrapped by exposeRpc (errors become values), so they share this.
  private async decline(accountId: string): Promise<void> {
    const meta = this.requireMeta();
    const m = this.member(accountId);
    if (m?.status !== "invited") fail("not_found", "no pending invite");
    this.sql.exec(
      "UPDATE members SET status = 'declined', updated_at = ? WHERE account_id = ?",
      this.clock.now(),
      accountId,
    );
    await rpcStub(this.env.ACCOUNT.get(this.env.ACCOUNT.idFromName(accountId))).removeInvite(
      meta.vault_id,
    );
    await this.membershipEvent("declined", accountId, null);
  }

  /**
   * Applies a key rotation: `new_epoch == current + 1` and a sealed key for exactly the active
   * members. Pending invites are cancelled (they hold only old-epoch keys).
   */
  private applyRotation(meta: VaultMeta, rotation: KeyRotation, by: string): string[] {
    if (rotation.new_epoch !== meta.current_epoch + 1) {
      fail("stale_key_epoch", `new_epoch must be ${meta.current_epoch + 1}`);
    }
    const active = this.activeMembers();
    const expected = new Set(active.map((m) => m.account_id));
    const given = new Set(Object.keys(rotation.sealed_vault_keys));
    const missing = [...expected].filter((a) => !given.has(a));
    const extra = [...given].filter((a) => !expected.has(a));
    if (missing.length || extra.length) {
      fail("validation_failed", "rotation must seal the new key for exactly the active members", {
        missing,
        extra,
      });
    }
    if (meta.kind === "shared") requireV3SealedEntries(Object.values(rotation.sealed_vault_keys));
    const now = this.clock.now();
    for (const m of active) {
      const keys = JSON.parse(m.sealed_vault_keys) as SealedKeys;
      keys[String(rotation.new_epoch)] = rotation.sealed_vault_keys[m.account_id] as string;
      this.sql.exec(
        "UPDATE members SET sealed_vault_keys = ?, updated_at = ? WHERE account_id = ?",
        JSON.stringify(keys),
        now,
        m.account_id,
      );
    }
    const cancelled = this.sql
      .exec<{ account_id: string }>("SELECT account_id FROM members WHERE status = 'invited'")
      .toArray()
      .map((r) => r.account_id);
    this.sql.exec(
      "UPDATE members SET status = 'removed', updated_at = ? WHERE status = 'invited'",
      now,
    );
    this.sql.exec(
      "INSERT INTO key_epochs (epoch, created_at, created_by) VALUES (?, ?, ?)",
      rotation.new_epoch,
      now,
      by,
    );
    meta.current_epoch = rotation.new_epoch;
    this.saveMeta(meta);
    return cancelled;
  }

  async removeMember(
    caller: Caller,
    target: string,
    rotation: KeyRotation,
  ): Promise<MembershipEffects> {
    const { meta, me } = this.authorize(caller, MANAGE_ROLES);
    const t = this.member(target);
    if (!t || !["active", "invited"].includes(t.status)) fail("not_found", "not a member");
    if (t.role === "owner") fail("forbidden", "the owner cannot be removed");
    if (target === caller.accountId) fail("validation_failed", "use leave to remove yourself");
    if (t.role === "admin" && me.role !== "owner")
      fail("forbidden", "only the owner can remove admins");
    let cancelled: string[] = [];
    this.ctx.storage.transactionSync(() => {
      this.sql.exec(
        "UPDATE members SET status = 'removed', updated_at = ? WHERE account_id = ?",
        this.clock.now(),
        target,
      );
      cancelled = this.applyRotation(meta, rotation, caller.accountId);
    });
    await this.afterRotation(meta, [target, ...cancelled]);
    await this.membershipEvent("removed", target, null, [target]);
    await this.membershipEvent("key_rotated", caller.accountId, null);
    return { members: this.membersResponse(caller), dropped: [target, ...cancelled] };
  }

  async rotate(caller: Caller, rotation: KeyRotation): Promise<MembershipEffects> {
    const { meta } = this.authorize(caller, MANAGE_ROLES);
    let cancelled: string[] = [];
    this.ctx.storage.transactionSync(() => {
      cancelled = this.applyRotation(meta, rotation, caller.accountId);
    });
    await this.afterRotation(meta, cancelled);
    await this.membershipEvent("key_rotated", caller.accountId, null);
    return { members: this.membersResponse(caller), dropped: cancelled };
  }

  private async afterRotation(meta: VaultMeta, unlinked: string[]): Promise<void> {
    await Promise.allSettled(
      unlinked.map((id) =>
        rpcStub(this.env.ACCOUNT.get(this.env.ACCOUNT.idFromName(id))).removeInvite(meta.vault_id),
      ),
    );
  }

  async setRole(
    caller: Caller,
    target: string,
    role: VaultRole,
  ): Promise<{
    members: VaultMembersResponse;
    changed: { accountId: string; summary: VaultSummary }[];
    ownerChanged: boolean;
  }> {
    const { meta, me } = this.authorize(caller, MANAGE_ROLES);
    const t = this.member(target);
    if (t?.status !== "active") fail("not_found", "not an active member");
    const now = this.clock.now();
    const changed: { accountId: string; summary: VaultSummary }[] = [];
    if (role === "owner") {
      if (me.role !== "owner") fail("forbidden", "only the owner can transfer ownership");
      if (target === caller.accountId) fail("validation_failed", "already the owner");
      this.ctx.storage.transactionSync(() => {
        this.sql.exec(
          "UPDATE members SET role = 'owner', updated_at = ? WHERE account_id = ?",
          now,
          target,
        );
        this.sql.exec(
          "UPDATE members SET role = 'admin', updated_at = ? WHERE account_id = ?",
          now,
          caller.accountId,
        );
        meta.owner_account_id = target;
        this.saveMeta(meta);
      });
      await this.membershipEvent("role_changed", target, "owner");
      await this.membershipEvent("role_changed", caller.accountId, "admin");
      changed.push({
        accountId: target,
        summary: this.summaryFor(meta, this.member(target) as MemberRow),
      });
      changed.push({
        accountId: caller.accountId,
        summary: this.summaryFor(meta, this.member(caller.accountId) as MemberRow),
      });
    } else {
      if (t.role === "owner") fail("forbidden", "transfer ownership first");
      if ((role === "admin" || t.role === "admin") && me.role !== "owner")
        fail("forbidden", "only the owner manages admins");
      this.sql.exec(
        "UPDATE members SET role = ?, updated_at = ? WHERE account_id = ?",
        role,
        now,
        target,
      );
      await this.membershipEvent("role_changed", target, role);
      changed.push({
        accountId: target,
        summary: this.summaryFor(meta, this.member(target) as MemberRow),
      });
    }
    return { members: this.membersResponse(caller), changed, ownerChanged: role === "owner" };
  }

  async leave(caller: Caller): Promise<void> {
    const { me } = this.authorize(caller);
    if (me.role === "owner")
      fail("owner_transfer_required", "transfer ownership or delete the vault");
    this.sql.exec(
      "UPDATE members SET status = 'left', updated_at = ? WHERE account_id = ?",
      this.clock.now(),
      caller.accountId,
    );
    await this.membershipEvent("left", caller.accountId, null, [caller.accountId]);
  }

  /**
   * Account deletion (PLAN §5.2): owned vaults are deleted (refused while other active members
   * remain, unless `force`), other memberships are left.
   */
  async removeAccount(
    accountId: string,
    force: boolean,
  ): Promise<{ action: "deleted" | "left" | "none"; accounts: string[]; files: number }> {
    const meta = this.loadMeta();
    if (!meta) return { action: "none", accounts: [], files: 0 };
    // Owner first: a vault the account owns is deleted even if its member row is missing.
    if (meta.owner_account_id === accountId) {
      const others = this.activeMembers().filter((x) => x.account_id !== accountId);
      if (others.length && !force)
        fail("owner_transfer_required", `vault ${meta.vault_id} has other members`);
      const { accounts, files } = await this.deleteVault(null);
      return { action: "deleted", accounts, files };
    }
    const m = this.member(accountId);
    if (!m) return { action: "none", accounts: [], files: 0 };
    if (m.status === "active" || m.status === "invited") {
      this.sql.exec(
        "UPDATE members SET status = 'left', updated_at = ? WHERE account_id = ?",
        this.clock.now(),
        accountId,
      );
      await this.membershipEvent("left", accountId, null);
    }
    return { action: "left", accounts: [accountId], files: 0 };
  }

  /** Read-only check used before account deletion. */
  async ownedWithOtherMembers(accountId: string): Promise<boolean> {
    const meta = this.loadMeta();
    if (!meta || meta.owner_account_id !== accountId) return false;
    return this.activeMembers().some((x) => x.account_id !== accountId);
  }

  /**
   * Revocation is scoped to (account_id, device_id): `accountId` is the authenticated caller
   * whose AccountDO revoked its own device, so it can never affect another account's device.
   */
  async revokeDevice(accountId: string, deviceId: string): Promise<void> {
    this.recordRevocation(accountId, deviceId);
  }

  /**
   * Pre-flight for routes that charge storage (S6q): runs the membership and revocation checks
   * before any policy hook reserves bytes. `canWrite` is false for viewers (their mutations are
   * rejected one by one); `fileExists` is true for an idempotent file-create retry.
   */
  async authorizeStorage(
    caller: Caller,
    fileId?: string,
  ): Promise<{ canWrite: boolean; fileExists: boolean }> {
    const { me } = this.authorize(caller);
    const fileExists =
      fileId !== undefined &&
      this.sql.exec("SELECT 1 FROM files WHERE file_id = ?", fileId).toArray().length > 0;
    return { canWrite: WRITE_ROLES.includes(me.role), fileExists };
  }

  // -------------------------------------------------------------------------------------------
  // Records
  // -------------------------------------------------------------------------------------------

  async mutate(caller: Caller, mutations: Mutation[]): Promise<MutationOutcome> {
    const { meta, me } = this.authorize(caller);
    const canWrite = WRITE_ROLES.includes(me.role);
    const results: MutationResult[] = [];
    const applied: VaultRecord[] = [];
    const now = this.clock.now();

    for (const mu of mutations) {
      const replay = this.sql
        .exec<{ result: string }>(
          "SELECT result FROM applied_mutations WHERE mutation_id = ?",
          mu.mutation_id,
        )
        .toArray()[0];
      if (replay) {
        results.push({ ...(JSON.parse(replay.result) as MutationResult), replayed: true });
        continue;
      }
      const reject = (error: ErrorCode, record: VaultRecord | null = null) =>
        results.push({
          mutation_id: mu.mutation_id,
          record_id: mu.record_id,
          status: "rejected",
          record,
          error,
          replayed: false,
        });
      if (!canWrite) {
        reject("forbidden");
        continue;
      }
      if (mu.delete === true && mu.ciphertext !== undefined) {
        reject("validation_failed");
        continue;
      }
      if (mu.delete !== true && mu.ciphertext === undefined) {
        reject("validation_failed");
        continue;
      }
      if (mu.key_epoch !== meta.current_epoch) {
        reject("stale_key_epoch");
        continue;
      }
      let ct: Uint8Array | null = null;
      if (mu.ciphertext !== undefined) {
        ct = fromB64Url(mu.ciphertext);
        if (ct.length > LIMITS.maxRecordCiphertextBytes) {
          reject("payload_too_large");
          continue;
        }
      }
      const files = mu.file_ids ?? [];
      const fileRows = files.map(
        (id) => this.sql.exec<FileRow>("SELECT * FROM files WHERE file_id = ?", id).toArray()[0],
      );
      if (fileRows.some((f) => !f?.uploaded)) {
        reject("upload_incomplete");
        continue;
      }
      const cur = this.sql
        .exec<RecordRow>("SELECT * FROM records WHERE record_id = ?", mu.record_id)
        .toArray()[0];
      const curRev = cur?.rev ?? 0;
      if (mu.expected_rev !== curRev || (mu.delete === true && (!cur || cur.deleted_at !== null))) {
        results.push({
          mutation_id: mu.mutation_id,
          record_id: mu.record_id,
          status: "conflict",
          record: cur ? this.toRecord(cur) : null,
          error: "rev_conflict",
          replayed: false,
        });
        continue;
      }
      const row: RecordRow = {
        record_id: mu.record_id,
        record_type: mu.record_type,
        rev: curRev + 1,
        seq: meta.seq + 1,
        key_epoch: mu.key_epoch,
        ciphertext: ct ? (ct.slice().buffer as ArrayBuffer) : null,
        updated_by_device: caller.deviceId,
        updated_at: now,
        deleted_at: mu.delete ? now : null,
      };
      const record = this.toRecord(row);
      const result: MutationResult = {
        mutation_id: mu.mutation_id,
        record_id: mu.record_id,
        status: "applied",
        record,
        error: null,
        replayed: false,
      };
      this.ctx.storage.transactionSync(() => {
        this.sql.exec(
          `INSERT INTO records (record_id, record_type, rev, seq, key_epoch, ciphertext, updated_by_device, updated_at, deleted_at)
           VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
           ON CONFLICT(record_id) DO UPDATE SET record_type = excluded.record_type, rev = excluded.rev, seq = excluded.seq,
             key_epoch = excluded.key_epoch, ciphertext = excluded.ciphertext, updated_by_device = excluded.updated_by_device,
             updated_at = excluded.updated_at, deleted_at = excluded.deleted_at`,
          row.record_id,
          row.record_type,
          row.rev,
          row.seq,
          row.key_epoch,
          row.ciphertext,
          row.updated_by_device,
          row.updated_at,
          row.deleted_at,
        );
        this.sql.exec(
          `INSERT OR REPLACE INTO record_revisions (record_id, rev, key_epoch, ciphertext, updated_by_device, created_at)
           VALUES (?, ?, ?, ?, ?, ?)`,
          row.record_id,
          row.rev,
          row.key_epoch,
          row.ciphertext,
          row.updated_by_device,
          now,
        );
        for (const f of fileRows) {
          if (f && f.status !== "committed") {
            this.sql.exec(
              "UPDATE files SET status = 'committed', committed_at = ? WHERE file_id = ?",
              now,
              f.file_id,
            );
          }
        }
        this.sql.exec(
          "INSERT INTO applied_mutations (mutation_id, result, created_at) VALUES (?, ?, ?)",
          mu.mutation_id,
          JSON.stringify(result),
          now,
        );
        meta.seq = row.seq;
        this.saveMeta(meta);
      });
      results.push(result);
      applied.push(record);
    }

    if (applied.length) {
      await this.ensureAlarm(now + DAY_MS);
      const inline = JSON.stringify(applied).length <= LIMITS.inlineEventBytes;
      await this.fanOut(
        this.activeMembers().map((m) => m.account_id),
        {
          type: "vault_changed",
          vault_id: meta.vault_id,
          seq: meta.seq,
          records: inline ? applied : [],
          pull: !inline,
        },
      );
    }
    return { vault_id: meta.vault_id, seq: meta.seq, results };
  }

  /**
   * One page of the change feed: at most `limit` rows and about `maxBytes` of serialized
   * records (always at least one row, so every page makes progress). `has_more` tells the
   * client to ask again from `next_since`.
   */
  async changes(caller: Caller, since: number, limit: number, maxBytes = CHANGES_PAGE_BYTES) {
    const { meta } = this.authorize(caller);
    return this.changePage(meta, since, limit, maxBytes);
  }

  /**
   * Emergency access (view only): the change feed of a vault owned by `grantorAccountId`, for a
   * trusted contact whose grant the route already found released. No membership is involved
   * and nothing here can write. Refused when the vault is gone or now has another owner.
   */
  async emergencyChanges(
    grantorAccountId: string,
    since: number,
    limit: number,
    maxBytes = CHANGES_PAGE_BYTES,
  ) {
    const meta = this.requireMeta();
    if (meta.owner_account_id !== grantorAccountId) {
      fail("forbidden", "the grantor does not own this vault");
    }
    return this.changePage(meta, since, limit, maxBytes);
  }

  private changePage(meta: VaultMeta, since: number, limit: number, maxBytes: number) {
    const records: VaultRecord[] = [];
    let bytes = 0;
    let last = since;
    for (const row of this.sql.exec<RecordRow>(
      "SELECT * FROM records WHERE seq > ? ORDER BY seq LIMIT ?",
      since,
      limit,
    )) {
      const rec = this.toRecord(row);
      const size = (rec.ciphertext?.length ?? 0) + CHANGE_ROW_OVERHEAD_BYTES;
      if (records.length > 0 && bytes + size > maxBytes) break;
      bytes += size;
      records.push(rec);
      last = row.seq;
    }
    return {
      vault_id: meta.vault_id,
      records,
      next_since: Math.max(last, since),
      has_more: last < meta.seq,
      current_seq: meta.seq,
      current_epoch: meta.current_epoch,
    };
  }

  async getRecord(caller: Caller, recordId: string): Promise<VaultRecord> {
    this.authorize(caller);
    const row = this.sql
      .exec<RecordRow>("SELECT * FROM records WHERE record_id = ?", recordId)
      .toArray()[0];
    if (!row) fail("not_found", "record not found");
    return this.toRecord(row);
  }

  async revisions(caller: Caller, recordId: string): Promise<RecordRevision[]> {
    this.authorize(caller);
    return this.sql
      .exec<{
        record_id: string;
        rev: number;
        key_epoch: number;
        ciphertext: ArrayBuffer | null;
        updated_by_device: string;
        created_at: number;
      }>("SELECT * FROM record_revisions WHERE record_id = ? ORDER BY rev DESC", recordId)
      .toArray()
      .map((r) => ({
        record_id: r.record_id,
        rev: r.rev,
        key_epoch: r.key_epoch,
        ciphertext: r.ciphertext ? toB64Url(new Uint8Array(r.ciphertext)) : null,
        updated_by_device: r.updated_by_device,
        created_at: r.created_at,
      }));
  }

  // -------------------------------------------------------------------------------------------
  // Files
  // -------------------------------------------------------------------------------------------

  private fileInfo(meta: VaultMeta, f: FileRow): FileInfo {
    return {
      file_id: f.file_id,
      vault_id: meta.vault_id,
      size: f.size,
      status: f.status,
      uploaded: !!f.uploaded,
      part_size: f.part_size,
      part_count: f.part_count,
      parts_received: Object.keys(JSON.parse(f.parts) as Record<string, string>).length,
      created_at: f.created_at,
      committed_at: f.committed_at,
    };
  }

  private requireStore(): BlobStore {
    return this.blobStore() ?? fail("files_disabled", "this server has no file storage");
  }

  private requireFile(fileId: string): FileRow {
    return (
      this.sql.exec<FileRow>("SELECT * FROM files WHERE file_id = ?", fileId).toArray()[0] ??
      fail("not_found", "file not found")
    );
  }

  async fileCreate(caller: Caller, req: FileCreateRequest): Promise<FileInfo> {
    const { meta } = this.authorize(caller, WRITE_ROLES);
    const store = this.requireStore();
    const existing = this.sql
      .exec<FileRow>("SELECT * FROM files WHERE file_id = ?", req.file_id)
      .toArray()[0];
    if (existing) {
      if (existing.created_by === caller.accountId && existing.size === req.size)
        return this.fileInfo(meta, existing);
      fail("conflict", "file id already exists");
    }
    const partSize = LIMITS.filePartBytes;
    const partCount = Math.ceil(req.size / partSize);
    const uploadId = await store.createMultipart(fileObjectKey(meta.vault_id, req.file_id));
    const now = this.clock.now();
    this.sql.exec(
      `INSERT INTO files (file_id, size, status, uploaded, part_size, part_count, upload_id, parts, created_at, committed_at, created_by)
       VALUES (?, ?, 'pending', 0, ?, ?, ?, '{}', ?, NULL, ?)`,
      req.file_id,
      req.size,
      partSize,
      partCount,
      uploadId,
      now,
      caller.accountId,
    );
    await this.ensureAlarm(now + staleUploadMs(this.env));
    return this.fileInfo(meta, this.requireFile(req.file_id));
  }

  /** Authorizes one part upload; the Worker streams the body to the BlobStore. */
  async filePartTarget(
    caller: Caller,
    fileId: string,
    partNumber: number,
  ): Promise<{ key: string; uploadId: string; expectedSize: number }> {
    const { meta } = this.authorize(caller, WRITE_ROLES);
    this.requireStore();
    const f = this.requireFile(fileId);
    if (f.uploaded) fail("conflict", "upload already completed");
    if (!Number.isInteger(partNumber) || partNumber < 1 || partNumber > f.part_count) {
      fail("validation_failed", `part_number must be 1..${f.part_count}`);
    }
    const expectedSize =
      partNumber < f.part_count ? f.part_size : f.size - f.part_size * (f.part_count - 1);
    return { key: fileObjectKey(meta.vault_id, fileId), uploadId: f.upload_id, expectedSize };
  }

  async filePartDone(caller: Caller, fileId: string, part: UploadedPart): Promise<void> {
    this.authorize(caller, WRITE_ROLES);
    const f = this.requireFile(fileId);
    const parts = JSON.parse(f.parts) as Record<string, string>;
    parts[String(part.partNumber)] = part.etag;
    this.sql.exec("UPDATE files SET parts = ? WHERE file_id = ?", JSON.stringify(parts), fileId);
  }

  async fileComplete(caller: Caller, fileId: string): Promise<FileInfo> {
    const { meta } = this.authorize(caller, WRITE_ROLES);
    const store = this.requireStore();
    const f = this.requireFile(fileId);
    if (f.uploaded) return this.fileInfo(meta, f);
    const parts = JSON.parse(f.parts) as Record<string, string>;
    const list: UploadedPart[] = [];
    for (let n = 1; n <= f.part_count; n++) {
      const etag = parts[String(n)];
      if (!etag) fail("upload_incomplete", `part ${n} missing`);
      list.push({ partNumber: n, etag });
    }
    await store.completeMultipart(fileObjectKey(meta.vault_id, fileId), f.upload_id, list);
    this.sql.exec("UPDATE files SET uploaded = 1 WHERE file_id = ?", fileId);
    return this.fileInfo(meta, this.requireFile(fileId));
  }

  async fileGet(caller: Caller, fileId: string): Promise<{ info: FileInfo; key: string }> {
    const { meta } = this.authorize(caller);
    this.requireStore();
    const f = this.requireFile(fileId);
    return { info: this.fileInfo(meta, f), key: fileObjectKey(meta.vault_id, fileId) };
  }

  async fileDelete(caller: Caller, fileId: string): Promise<void> {
    const { meta } = this.authorize(caller, WRITE_ROLES);
    const store = this.requireStore();
    const f = this.requireFile(fileId);
    const key = fileObjectKey(meta.vault_id, fileId);
    if (f.uploaded) await store.delete([key]);
    else await store.abortMultipart(key, f.upload_id);
    this.sql.exec("DELETE FROM files WHERE file_id = ?", fileId);
  }

  // -------------------------------------------------------------------------------------------
  // Maintenance
  // -------------------------------------------------------------------------------------------

  /**
   * Prunes revisions (keep the newest 20 per record, drop older than 90 days), old applied
   * mutation ids and stale pending uploads; re-arms while there is anything left to watch.
   */
  async alarm(): Promise<void> {
    const meta = this.loadMeta();
    if (!meta) return;
    const now = this.clock.now();
    this.sql.exec(
      `DELETE FROM record_revisions WHERE rowid IN (
         SELECT rowid FROM (
           SELECT rowid, ROW_NUMBER() OVER (PARTITION BY record_id ORDER BY rev DESC) AS rn FROM record_revisions
         ) WHERE rn > ?
       )`,
      LIMITS.revisionsPerRecord,
    );
    this.sql.exec(
      "DELETE FROM record_revisions WHERE created_at < ?",
      now - LIMITS.revisionMaxAgeDays * DAY_MS,
    );
    this.sql.exec(
      "DELETE FROM applied_mutations WHERE created_at < ?",
      now - APPLIED_MUTATION_TTL_MS,
    );

    const staleBefore = now - staleUploadMs(this.env);
    const stale = this.sql
      .exec<FileRow>(
        "SELECT * FROM files WHERE status = 'pending' AND created_at <= ?",
        staleBefore,
      )
      .toArray();
    const store = this.blobStore();
    for (const f of stale) {
      const key = fileObjectKey(meta.vault_id, f.file_id);
      if (store) {
        if (f.uploaded) await store.delete([key]);
        else await store.abortMultipart(key, f.upload_id);
      }
      this.sql.exec("DELETE FROM files WHERE file_id = ?", f.file_id);
    }

    const nextPending = this.sql
      .exec<{ t: number | null }>("SELECT MIN(created_at) AS t FROM files WHERE status = 'pending'")
      .one().t;
    const hasRevisions =
      this.sql.exec("SELECT 1 FROM record_revisions LIMIT 1").toArray().length > 0;
    const candidates: number[] = [];
    if (nextPending !== null) candidates.push(nextPending + staleUploadMs(this.env));
    if (hasRevisions) candidates.push(now + DAY_MS);
    if (candidates.length)
      await this.ctx.storage.setAlarm(Math.max(now + 1000, Math.min(...candidates)));
  }
}

exposeRpc(VaultDO, [
  "create",
  "get",
  "members",
  "deleteVault",
  "invite",
  "acceptInvite",
  "declineInvite",
  "declineInviteFor",
  "removeMember",
  "rotate",
  "setRole",
  "leave",
  "removeAccount",
  "purgeOrphan",
  "ownedWithOtherMembers",
  "revokeDevice",
  "authorizeStorage",
  "mutate",
  "changes",
  "emergencyChanges",
  "getRecord",
  "revisions",
  "fileCreate",
  "filePartTarget",
  "filePartDone",
  "fileComplete",
  "fileGet",
  "fileDelete",
]);
