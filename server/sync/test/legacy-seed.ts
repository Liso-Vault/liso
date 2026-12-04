// Seeds Durable Object storage and D1 rows in the shape written by the Liso 2.0 server
// (before the post-quantum cutover, commit 676d652): AccountDO records without pq_* fields and
// a devices table without pq columns, VaultDO members without pq_invite_sig and the legacy
// revoked_devices table. D1 keeps only the indexes: migration 0006 dropped non-PQ accounts rows.
import { runInDurableObject } from "cloudflare:test";
import { env } from "cloudflare:workers";
import { fileObjectKey } from "../src/hooks/blobstore.ts";
import { b64, bundle, lisoId } from "./helpers.ts";

export interface LegacySeed {
  accountId: string;
  deviceId: string;
  vaultId: string;
  fileId: string;
  /** An R2 object under the vault prefix that no file row lists (left by an older bug). */
  orphanKey: string;
}

const LEGACY_ACCOUNT_DDL = `
  DROP TABLE IF EXISTS meta;
  DROP TABLE IF EXISTS devices;
  DROP TABLE IF EXISTS used_challenges;
  DROP TABLE IF EXISTS vaults;
  DROP TABLE IF EXISTS invites;
  CREATE TABLE meta (key TEXT PRIMARY KEY, value TEXT NOT NULL);
  CREATE TABLE devices (
    device_id TEXT PRIMARY KEY,
    device_pubkey TEXT NOT NULL,
    platform TEXT NOT NULL,
    name TEXT,
    created_at INTEGER NOT NULL,
    last_seen_at INTEGER,
    revoked_at INTEGER,
    statement TEXT NOT NULL,
    identity_signature TEXT NOT NULL
  );
  CREATE TABLE used_challenges (nonce TEXT PRIMARY KEY, expires_at INTEGER NOT NULL);
  CREATE TABLE vaults (
    vault_id TEXT PRIMARY KEY,
    kind TEXT NOT NULL,
    role TEXT NOT NULL,
    status TEXT NOT NULL,
    updated_at INTEGER NOT NULL
  );
  CREATE TABLE invites (vault_id TEXT PRIMARY KEY, payload TEXT NOT NULL, created_at INTEGER NOT NULL);
`;

const LEGACY_VAULT_DDL = `
  DROP TABLE IF EXISTS meta;
  DROP TABLE IF EXISTS records;
  DROP TABLE IF EXISTS record_revisions;
  DROP TABLE IF EXISTS members;
  DROP TABLE IF EXISTS key_epochs;
  DROP TABLE IF EXISTS applied_mutations;
  DROP TABLE IF EXISTS device_revocations;
  DROP TABLE IF EXISTS files;
  CREATE TABLE meta (key TEXT PRIMARY KEY, value TEXT NOT NULL);
  CREATE TABLE records (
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
  CREATE UNIQUE INDEX records_seq ON records (seq);
  CREATE TABLE record_revisions (
    record_id TEXT NOT NULL,
    rev INTEGER NOT NULL,
    key_epoch INTEGER NOT NULL,
    ciphertext BLOB,
    updated_by_device TEXT NOT NULL,
    created_at INTEGER NOT NULL,
    PRIMARY KEY (record_id, rev)
  );
  CREATE TABLE members (
    account_id TEXT PRIMARY KEY,
    role TEXT NOT NULL,
    sealed_vault_keys TEXT NOT NULL,
    invited_by TEXT,
    invite_sig TEXT,
    invite_created_at INTEGER,
    status TEXT NOT NULL,
    updated_at INTEGER NOT NULL
  );
  CREATE TABLE key_epochs (epoch INTEGER PRIMARY KEY, created_at INTEGER NOT NULL, created_by TEXT NOT NULL);
  CREATE TABLE applied_mutations (mutation_id TEXT PRIMARY KEY, result TEXT NOT NULL, created_at INTEGER NOT NULL);
  CREATE TABLE revoked_devices (device_id TEXT PRIMARY KEY, account_id TEXT NOT NULL, revoked_at INTEGER NOT NULL);
  CREATE TABLE files (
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
`;

/**
 * Rewrites the objects' storage to the 2.0 schema and rows, then runs the current `migrate()`
 * the way a wake-up after deploy would (the constructor already ran it on the empty storage).
 */
export async function seedLegacyAccount(): Promise<LegacySeed> {
  const accountId = crypto.randomUUID();
  const deviceId = crypto.randomUUID();
  const vaultId = crypto.randomUUID();
  const fileId = crypto.randomUUID();
  const now = Date.now() - 90 * 86_400_000;

  const account = env.ACCOUNT.get(env.ACCOUNT.idFromName(accountId));
  await runInDurableObject(account, async (instance, state) => {
    const sql = state.storage.sql;
    sql.exec(LEGACY_ACCOUNT_DDL);
    sql.exec(
      "INSERT INTO meta (key, value) VALUES ('account', ?)",
      JSON.stringify({
        account_id: accountId,
        liso_id: lisoId(),
        identity_pubkey: b64(32, 1),
        sharing_pubkey: b64(32, 2),
        recovery_auth_pubkey: b64(32, 3),
        bundle: bundle(),
        bundle_version: 1,
        is_admin: false,
        created_at: now,
      }),
    );
    sql.exec(
      `INSERT INTO devices (device_id, device_pubkey, platform, name, created_at, last_seen_at, revoked_at, statement, identity_signature)
       VALUES (?, ?, 'ios', 'old phone', ?, ?, NULL, ?, ?)`,
      deviceId,
      b64(32, 4),
      now,
      now,
      JSON.stringify({ account_id: accountId, device_id: deviceId }),
      b64(64, 5),
    );
    sql.exec(
      "INSERT INTO vaults (vault_id, kind, role, status, updated_at) VALUES (?, 'personal', 'owner', 'active', ?)",
      vaultId,
      now,
    );
    (instance as unknown as { migrate(): void }).migrate();
  });

  const vault = env.VAULT.get(env.VAULT.idFromName(vaultId));
  await runInDurableObject(vault, async (instance, state) => {
    const sql = state.storage.sql;
    sql.exec(LEGACY_VAULT_DDL);
    sql.exec(
      "INSERT INTO meta (key, value) VALUES ('vault', ?)",
      JSON.stringify({
        vault_id: vaultId,
        kind: "personal",
        owner_account_id: accountId,
        created_at: now,
        current_epoch: 1,
        seq: 1,
      }),
    );
    sql.exec(
      `INSERT INTO members (account_id, role, sealed_vault_keys, invited_by, invite_sig, invite_created_at, status, updated_at)
       VALUES (?, 'owner', ?, NULL, NULL, NULL, 'active', ?)`,
      accountId,
      JSON.stringify({ "1": b64(80) }),
      now,
    );
    sql.exec(
      "INSERT INTO key_epochs (epoch, created_at, created_by) VALUES (1, ?, ?)",
      now,
      accountId,
    );
    sql.exec(
      `INSERT INTO records (record_id, record_type, rev, seq, key_epoch, ciphertext, updated_by_device, updated_at, deleted_at)
       VALUES ('r1', 'login', 1, 1, 1, ?, ?, ?, NULL)`,
      new Uint8Array(48).fill(9),
      deviceId,
      now,
    );
    sql.exec(
      "INSERT INTO revoked_devices (device_id, account_id, revoked_at) VALUES (?, ?, ?)",
      crypto.randomUUID(),
      accountId,
      now,
    );
    sql.exec(
      `INSERT INTO files (file_id, size, status, uploaded, part_size, part_count, upload_id, parts, created_at, committed_at, created_by)
       VALUES (?, 5, 'committed', 1, 8388608, 1, 'legacy-upload', '{}', ?, ?, ?)`,
      fileId,
      now,
      now,
      deviceId,
    );
    (instance as unknown as { migrate(): void }).migrate();
  });

  const orphanKey = fileObjectKey(vaultId, crypto.randomUUID());
  if (env.FILES) {
    await env.FILES.put(fileObjectKey(vaultId, fileId), new Uint8Array(5).fill(1));
    await env.FILES.put(orphanKey, new Uint8Array(3).fill(2));
  }

  await env.DB.batch([
    env.DB.prepare(
      "INSERT INTO vault_index (vault_id, owner_account_id, kind, created_at) VALUES (?, ?, 'personal', ?)",
    ).bind(vaultId, accountId, now),
    env.DB.prepare(
      "INSERT INTO vault_members_index (vault_id, account_id, role, updated_at) VALUES (?, ?, 'owner', ?)",
    ).bind(vaultId, accountId, now),
    env.DB.prepare(
      "INSERT INTO usage_rollups (account_id, day, record_bytes, file_bytes, mutations) VALUES (?, '2026-01-01', 10, 5, 1)",
    ).bind(accountId),
  ]);
  return { accountId, deviceId, vaultId, fileId, orphanKey };
}

/** Number of rows left in every user table of a Durable Object's SQLite storage. */
export async function durableRowCount(ns: "ACCOUNT" | "VAULT", name: string): Promise<number> {
  const stub =
    ns === "ACCOUNT"
      ? env.ACCOUNT.get(env.ACCOUNT.idFromName(name))
      : env.VAULT.get(env.VAULT.idFromName(name));
  return runInDurableObject(stub as DurableObjectStub, async (_instance, state) => {
    const sql = state.storage.sql;
    const tables = sql
      .exec<{ name: string }>(
        "SELECT name FROM sqlite_master WHERE type = 'table' AND name NOT LIKE 'sqlite_%' AND name NOT LIKE '_cf_%'",
      )
      .toArray();
    let n = 0;
    for (const t of tables)
      n += sql.exec<{ n: number }>(`SELECT COUNT(*) AS n FROM "${t.name}"`).one().n;
    return n;
  });
}
