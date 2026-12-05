import { DurableObject } from "cloudflare:workers";
import {
  type AccountBundle,
  type AccountEvent,
  type AccountInfo,
  type AccountMovedNotice,
  type AccountMovedRequest,
  type AgentApprovalOutcome,
  type ApprovalAnswerRequest,
  type ApprovalCreateRequest,
  type ApprovalInfo,
  type ApprovalState,
  type ApprovalWaitResponse,
  type BundleUpdateRequest,
  type DeviceEnrollRequest,
  type DeviceInfo,
  type DeviceNetwork,
  fromB64Url,
  LIMITS,
  normalizeClientHint,
  type PushRegistrationRequest,
  type SessionResponse,
  type VaultInvite,
  type VaultSummary,
  WS_CLOSE,
  WsClientMessage,
} from "@liso/contracts";
import type { Env } from "../env.ts";
import { systemClock } from "../hooks/clock.ts";
import type { PushHook, PushPayload, PushTarget } from "../hooks/push.ts";
import { defaultPushHook } from "../hooks/push-relay.ts";
import { approvalSigningStatement, approvalStatementError } from "../lib/approvals.ts";
import {
  type CheckedChallenge,
  issueAccessToken,
  requireHybridStatement,
  requireSecret,
  verifyAccessToken,
} from "../lib/crypto.ts";
import { ApiError, fail, toApiError } from "../lib/errors.ts";
import { failMoved, type MovedDeviceKey } from "../lib/moved.ts";
import { decodeNetworkHeader, NETWORK_HEADER, type ObservedNetwork } from "../lib/network.ts";
import { exposeRpc } from "../lib/rpc.ts";

/** Unauthenticated account sockets are closed after this long (also used by the Worker, S4b). */
export const AUTH_TIMEOUT_MS = 10_000;

/** Closed approval rows (state and timestamps only) are kept this long after expiry. */
export const APPROVAL_RETENTION_MS = 10 * 60_000;

type ApprovalRow = {
  approval_id: string;
  requester_device_id: string;
  nonce: string | null;
  ciphertext: string | null;
  expires_at: number;
  created_at: number;
  state: ApprovalState;
  /** JSON `ApprovalAnswerRequest` once answered. */
  answer: string | null;
  approver_device_id: string | null;
  closed_at: number | null;
  /** Normalized, unauthenticated `client_hint` (display only, for the `aa` push). */
  client_hint: string | null;
};

type PushRow = {
  device_id: string;
  provider: PushTarget["provider"];
  token: string | null;
  endpoint: string | null;
  /** JSON `WebPushKeys`, or null. */
  keys: string | null;
  env: string | null;
  /** APNs ActivityKit push-to-start token, or null. */
  live_activity_token: string | null;
  updated_at: number;
  last_push_at: number | null;
  deferred_approval_id: string | null;
  deferred_at: number | null;
};

interface SocketAttachment {
  deviceId: string;
  authed: boolean;
  connectedAt: number;
  /** Where the socket connected from (set by the Worker), recorded on auth. */
  net?: ObservedNetwork | null;
}

type DeviceRow = {
  device_id: string;
  device_pubkey: string;
  pq_device_pubkey: string;
  platform: string;
  name: string | null;
  created_at: number;
  last_seen_at: number | null;
  revoked_at: number | null;
  statement: string;
  identity_signature: string;
  pq_identity_signature: string;
  /** JSON `DeviceNetwork` of the first connection, or null. */
  first_net: string | null;
  /** JSON `DeviceNetwork` of the latest sign-in or socket auth, or null. */
  last_net: string | null;
};

export interface AccountRecord {
  account_id: string;
  liso_id: string;
  identity_pubkey: string;
  recovery_auth_pubkey: string;
  pq_sharing_pubkey: string;
  pq_identity_pubkey: string;
  pq_recovery_auth_pubkey: string;
  key_binding_sig: string;
  pq_key_binding_sig: string;
  bundle: AccountBundle;
  bundle_version: number;
  is_admin: boolean;
  created_at: number;
}

export interface Caller {
  accountId: string;
  deviceId: string;
}

/**
 * One per account (PLAN §6.1): account bundle, devices, sessions, vault list mirror, invites
 * inbox and the hibernated socket hub (one socket per device, tag `device:<id>`).
 */
export class AccountDO extends DurableObject<Env> {
  private readonly sql: SqlStorage;
  protected clock = systemClock;

  constructor(ctx: DurableObjectState, env: Env) {
    super(ctx, env);
    this.sql = ctx.storage.sql;
    ctx.blockConcurrencyWhile(async () => this.migrate());
  }

  private migrate(): void {
    this.sql.exec(`
      CREATE TABLE IF NOT EXISTS meta (key TEXT PRIMARY KEY, value TEXT NOT NULL);
      CREATE TABLE IF NOT EXISTS devices (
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
      CREATE TABLE IF NOT EXISTS used_challenges (nonce TEXT PRIMARY KEY, expires_at INTEGER NOT NULL);
      CREATE TABLE IF NOT EXISTS vaults (
        vault_id TEXT PRIMARY KEY,
        kind TEXT NOT NULL,
        role TEXT NOT NULL,
        status TEXT NOT NULL,
        updated_at INTEGER NOT NULL
      );
      CREATE TABLE IF NOT EXISTS invites (
        vault_id TEXT PRIMARY KEY,
        payload TEXT NOT NULL,
        created_at INTEGER NOT NULL
      );
      CREATE TABLE IF NOT EXISTS approvals (
        approval_id TEXT PRIMARY KEY,
        requester_device_id TEXT NOT NULL,
        nonce TEXT,
        ciphertext TEXT,
        expires_at INTEGER NOT NULL,
        created_at INTEGER NOT NULL,
        state TEXT NOT NULL,
        answer TEXT,
        approver_device_id TEXT,
        closed_at INTEGER
      );
      CREATE INDEX IF NOT EXISTS approvals_by_state ON approvals (state, expires_at);
      CREATE TABLE IF NOT EXISTS push_registrations (
        device_id TEXT PRIMARY KEY,
        provider TEXT NOT NULL,
        token TEXT,
        endpoint TEXT,
        keys TEXT,
        env TEXT,
        updated_at INTEGER NOT NULL,
        last_push_at INTEGER,
        deferred_approval_id TEXT,
        deferred_at INTEGER
      );
      CREATE TABLE IF NOT EXISTS approval_pushes (
        approval_id TEXT NOT NULL,
        device_id TEXT NOT NULL,
        PRIMARY KEY (approval_id, device_id)
      );
    `);
    const cols = new Set(
      this.sql
        .exec<{ name: string }>("PRAGMA table_info(devices)")
        .toArray()
        .map((c) => c.name),
    );
    if (!cols.has("pq_device_pubkey")) {
      this.sql.exec("ALTER TABLE devices ADD COLUMN pq_device_pubkey TEXT");
    }
    if (!cols.has("pq_identity_signature")) {
      this.sql.exec("ALTER TABLE devices ADD COLUMN pq_identity_signature TEXT");
    }
    if (!cols.has("first_net")) this.sql.exec("ALTER TABLE devices ADD COLUMN first_net TEXT");
    if (!cols.has("last_net")) this.sql.exec("ALTER TABLE devices ADD COLUMN last_net TEXT");
    const columnsOf = (table: string) =>
      new Set(
        this.sql
          .exec<{ name: string }>(`PRAGMA table_info(${table})`)
          .toArray()
          .map((c) => c.name),
      );
    if (!columnsOf("approvals").has("client_hint")) {
      this.sql.exec("ALTER TABLE approvals ADD COLUMN client_hint TEXT");
    }
    if (!columnsOf("push_registrations").has("live_activity_token")) {
      this.sql.exec("ALTER TABLE push_registrations ADD COLUMN live_activity_token TEXT");
    }
  }

  // -------------------------------------------------------------------------------------------
  // Account
  // -------------------------------------------------------------------------------------------

  private loadAccount(): AccountRecord | null {
    const row = this.sql
      .exec<{ value: string }>("SELECT value FROM meta WHERE key = 'account'")
      .toArray()[0];
    return row ? (JSON.parse(row.value) as AccountRecord) : null;
  }

  private requireAccount(): AccountRecord {
    return this.loadAccount() ?? fail("not_found", "account not found");
  }

  private saveAccount(acc: AccountRecord): void {
    this.sql.exec(
      "INSERT INTO meta (key, value) VALUES ('account', ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value",
      JSON.stringify(acc),
    );
  }

  private info(acc: AccountRecord): AccountInfo {
    return { ...acc };
  }

  private consumeChallenge(ch: CheckedChallenge): void {
    const now = this.clock.now();
    this.sql.exec("DELETE FROM used_challenges WHERE expires_at <= ?", now);
    const seen = this.sql.exec("SELECT 1 FROM used_challenges WHERE nonce = ?", ch.nonce).toArray();
    if (seen.length) fail("challenge_invalid", "challenge already used");
    this.sql.exec(
      "INSERT INTO used_challenges (nonce, expires_at) VALUES (?, ?)",
      ch.nonce,
      ch.expiresAt,
    );
  }

  /** Creates the account with its first device. Signatures were verified by the Worker. */
  async register(
    acc: AccountRecord,
    device: DeviceEnrollRequest,
    challenge: CheckedChallenge,
    net: ObservedNetwork | null = null,
  ): Promise<{ account: AccountInfo; device: DeviceInfo; session: SessionResponse }> {
    if (this.loadAccount()) fail("account_exists", "account already exists");
    await this.verifyEnrollment(acc, device);
    this.consumeChallenge(challenge);
    this.saveAccount(acc);
    const row = this.insertDevice(device, net);
    return {
      account: this.info(acc),
      device: this.deviceInfo(row),
      session: await this.session(row.device_id),
    };
  }

  async getAccount(caller: Caller): Promise<AccountInfo> {
    const acc = this.requireAccount();
    this.requireActiveDevice(caller.deviceId);
    return this.info(acc);
  }

  /** Public keys only (for sharing lookups & invite verification). */
  async publicKeys(): Promise<Pick<
    AccountRecord,
    | "account_id"
    | "liso_id"
    | "identity_pubkey"
    | "pq_sharing_pubkey"
    | "pq_identity_pubkey"
    | "key_binding_sig"
    | "pq_key_binding_sig"
  > | null> {
    const acc = this.loadAccount();
    if (!acc) return null;
    return {
      account_id: acc.account_id,
      liso_id: acc.liso_id,
      identity_pubkey: acc.identity_pubkey,
      pq_sharing_pubkey: acc.pq_sharing_pubkey,
      pq_identity_pubkey: acc.pq_identity_pubkey,
      key_binding_sig: acc.key_binding_sig,
      pq_key_binding_sig: acc.pq_key_binding_sig,
    };
  }

  async updateBundle(
    caller: Caller,
    req: BundleUpdateRequest,
    rotationChallenge: CheckedChallenge | null,
  ): Promise<AccountInfo> {
    const acc = this.requireAccount();
    this.requireActiveDevice(caller.deviceId);
    if (req.expected_version !== acc.bundle_version) {
      fail("conflict", `bundle_version is ${acc.bundle_version}`);
    }
    const fields: ("bundle" | "recovery")[] = ["bundle"];
    if (req.recovery_rotation) {
      if (!rotationChallenge) fail("challenge_invalid", "recovery rotation needs a challenge");
      await requireHybridStatement({
        edPub: req.recovery_rotation.new_recovery_auth_pubkey,
        edSig: req.recovery_rotation.signature,
        pqPub: req.recovery_rotation.new_pq_recovery_auth_pubkey,
        pqSig: req.recovery_rotation.pq_signature,
        purpose: "recovery_rotate",
        statement: {
          challenge: req.recovery_rotation.challenge,
          account_id: acc.account_id,
          new_recovery_auth_pubkey: req.recovery_rotation.new_recovery_auth_pubkey,
          new_pq_recovery_auth_pubkey: req.recovery_rotation.new_pq_recovery_auth_pubkey,
        },
        what: "recovery rotation signature",
      });
      this.consumeChallenge(rotationChallenge);
      acc.recovery_auth_pubkey = req.recovery_rotation.new_recovery_auth_pubkey;
      acc.pq_recovery_auth_pubkey = req.recovery_rotation.new_pq_recovery_auth_pubkey;
      fields.push("recovery");
    }
    acc.bundle = req.bundle;
    acc.bundle_version += 1;
    this.saveAccount(acc);
    this.broadcast({ type: "account_updated", bundle_version: acc.bundle_version, fields });
    return this.info(acc);
  }

  async setAdmin(isAdmin: boolean): Promise<void> {
    const acc = this.requireAccount();
    acc.is_admin = isAdmin;
    this.saveAccount(acc);
  }

  // -------------------------------------------------------------------------------------------
  // Sessions and recovery
  // -------------------------------------------------------------------------------------------

  private async session(deviceId: string): Promise<SessionResponse> {
    const acc = this.requireAccount();
    const { token, expiresAt } = await issueAccessToken(
      requireSecret(this.env.TOKEN_SECRET),
      acc.account_id,
      deviceId,
      this.clock.now(),
      this.loadMoved() !== null,
    );
    return {
      access_token: token,
      token_type: "Bearer",
      expires_at: expiresAt,
      account_id: acc.account_id,
      device_id: deviceId,
    };
  }

  /** Challenge signed by the device key -> access token. Renewal is the same call. */
  async createSession(
    deviceId: string,
    challenge: string,
    checked: CheckedChallenge,
    signature: string,
    pqSignature: string,
    net: ObservedNetwork | null = null,
  ): Promise<SessionResponse> {
    const acc = this.loadAccount();
    const dev = acc ? this.getDevice(deviceId) : null;
    // S4b: return a uniform unauthorized error until signature verification passes.
    if (!acc || !dev) fail("unauthorized", "authentication failed");
    try {
      await requireHybridStatement({
        edPub: dev.device_pubkey,
        edSig: signature,
        pqPub: dev.pq_device_pubkey,
        pqSig: pqSignature,
        purpose: "auth",
        statement: {
          challenge,
          account_id: acc.account_id,
          device_id: deviceId,
        },
        what: "session signature",
      });
    } catch {
      fail("unauthorized", "authentication failed");
    }
    if (dev.revoked_at !== null) fail("device_revoked", "device was revoked");
    this.consumeChallenge(checked);
    this.markSeen(deviceId, net);
    return this.session(deviceId);
  }

  async recoveryLogin(
    recoveryPub: string,
    pqRecoveryPub: string,
    challenge: string,
    checked: CheckedChallenge,
    signature: string,
    pqSignature: string,
  ): Promise<AccountInfo> {
    const acc = this.loadAccount();
    // S4b: return a uniform unauthorized error until signature verification passes.
    if (
      !acc ||
      acc.recovery_auth_pubkey !== recoveryPub ||
      acc.pq_recovery_auth_pubkey !== pqRecoveryPub
    ) {
      fail("unauthorized", "authentication failed");
    }
    try {
      await requireHybridStatement({
        edPub: recoveryPub,
        edSig: signature,
        pqPub: acc.pq_recovery_auth_pubkey,
        pqSig: pqSignature,
        purpose: "recovery_auth",
        statement: {
          challenge,
          recovery_auth_pubkey: recoveryPub,
        },
        what: "recovery signature",
      });
    } catch {
      fail("unauthorized", "authentication failed");
    }
    this.consumeChallenge(checked);
    const moved = this.loadMoved();
    if (moved) failMoved(moved);
    return this.info(acc);
  }

  // -------------------------------------------------------------------------------------------
  // Moved to another server (crypto-spec §15.10)
  // -------------------------------------------------------------------------------------------

  private loadMoved(): AccountMovedNotice | null {
    const row = this.sql
      .exec<{ value: string }>("SELECT value FROM meta WHERE key = 'moved'")
      .toArray()[0];
    return row ? (JSON.parse(row.value) as AccountMovedNotice) : null;
  }

  /**
   * Records that the account moved to `to_server`, signed by both identity keys. From then on
   * sessions carry the moved claim (writes are refused), new devices cannot enroll and recovery
   * logins answer with the notice. Returns the notice and the recovery keys for the tombstone.
   */
  async markMoved(
    caller: Caller,
    req: AccountMovedRequest,
    checked: CheckedChallenge,
  ): Promise<{
    notice: AccountMovedNotice;
    recovery_auth_pubkey: string;
    pq_recovery_auth_pubkey: string;
    devices: MovedDeviceKey[];
  }> {
    const acc = this.requireAccount();
    this.requireActiveDevice(caller.deviceId);
    await requireHybridStatement({
      edPub: acc.identity_pubkey,
      edSig: req.signature,
      pqPub: acc.pq_identity_pubkey,
      pqSig: req.pq_signature,
      purpose: "account_moved",
      statement: {
        challenge: req.challenge,
        account_id: acc.account_id,
        to_server: req.to_server,
        moved_at: req.moved_at,
      },
      what: "moved signature",
    });
    this.consumeChallenge(checked);
    const notice: AccountMovedNotice = {
      challenge: req.challenge,
      account_id: acc.account_id,
      to_server: req.to_server,
      moved_at: req.moved_at,
      signature: req.signature,
      pq_signature: req.pq_signature,
    };
    this.sql.exec(
      "INSERT INTO meta (key, value) VALUES ('moved', ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value",
      JSON.stringify(notice),
    );
    this.broadcast({
      type: "account_updated",
      bundle_version: acc.bundle_version,
      fields: ["devices"],
    });
    const devices = this.sql
      .exec<DeviceRow>("SELECT * FROM devices WHERE revoked_at IS NULL")
      .toArray()
      .map((d) => ({
        device_id: d.device_id,
        device_pubkey: d.device_pubkey,
        pq_device_pubkey: d.pq_device_pubkey,
      }));
    return {
      notice,
      recovery_auth_pubkey: acc.recovery_auth_pubkey,
      pq_recovery_auth_pubkey: acc.pq_recovery_auth_pubkey,
      devices,
    };
  }

  async getMoved(caller: Caller): Promise<AccountMovedNotice | null> {
    this.requireAccount();
    this.requireActiveDevice(caller.deviceId);
    return this.loadMoved();
  }

  /** The notice without a caller check, for the Worker's write guard (only after a moved claim). */
  async movedNotice(): Promise<AccountMovedNotice | null> {
    return this.loadMoved();
  }

  /** Verifies a signed identity statement for account deletion. */
  async verifyDeletion(
    caller: Caller,
    challenge: string,
    checked: CheckedChallenge,
    signature: string,
    pqSignature: string,
  ): Promise<AccountInfo> {
    const acc = this.requireAccount();
    this.requireActiveDevice(caller.deviceId);
    await requireHybridStatement({
      edPub: acc.identity_pubkey,
      edSig: signature,
      pqPub: acc.pq_identity_pubkey,
      pqSig: pqSignature,
      purpose: "account_delete",
      statement: {
        challenge,
        account_id: acc.account_id,
      },
      what: "deletion signature",
    });
    this.consumeChallenge(checked);
    return this.info(acc);
  }

  /**
   * What this object holds, for account deletion (no device caller; only `deleteAccountCascade`
   * calls it). Reads row counts only, so it works on storage written by older versions.
   */
  async deletionSummary(): Promise<{
    account: boolean;
    devices: number;
    vaults: number;
    invites: number;
  }> {
    const count = (table: string) =>
      this.sql.exec<{ n: number }>(`SELECT COUNT(*) AS n FROM ${table}`).one().n;
    return {
      account: this.sql.exec("SELECT 1 FROM meta WHERE key = 'account'").toArray().length > 0,
      devices: count("devices"),
      vaults: count("vaults"),
      invites: count("invites"),
    };
  }

  /**
   * Device platform and times for an operator view (no device caller). Deliberately leaves out
   * the device name, keys, statements and network data (`first_net` / `last_net`).
   */
  async deviceSummary(): Promise<
    {
      platform: string;
      created_at: number;
      last_seen_at: number | null;
      revoked_at: number | null;
    }[]
  > {
    return this.sql
      .exec<{
        platform: string;
        created_at: number;
        last_seen_at: number | null;
        revoked_at: number | null;
      }>("SELECT platform, created_at, last_seen_at, revoked_at FROM devices ORDER BY created_at")
      .toArray()
      .map((r) => ({
        platform: r.platform,
        created_at: r.created_at,
        last_seen_at: r.last_seen_at,
        revoked_at: r.revoked_at,
      }));
  }

  /** Wipes everything; closes sockets with 4004. */
  async destroy(): Promise<void> {
    for (const ws of this.ctx.getWebSockets()) {
      try {
        ws.close(WS_CLOSE.accountDeleted, "account deleted");
      } catch {}
    }
    await this.ctx.storage.deleteAlarm();
    await this.ctx.storage.deleteAll();
    this.migrate();
  }

  // -------------------------------------------------------------------------------------------
  // Devices
  // -------------------------------------------------------------------------------------------

  private getDevice(deviceId: string): DeviceRow | null {
    return (
      this.sql
        .exec<DeviceRow>("SELECT * FROM devices WHERE device_id = ?", deviceId)
        .toArray()[0] ?? null
    );
  }

  private requireActiveDevice(deviceId: string): DeviceRow {
    const dev = this.getDevice(deviceId);
    if (!dev) fail("unauthorized", "unknown device");
    if (dev.revoked_at !== null) fail("device_revoked", "device was revoked");
    return dev;
  }

  async isDeviceActive(deviceId: string): Promise<boolean> {
    const dev = this.getDevice(deviceId);
    return !!dev && dev.revoked_at === null;
  }

  /**
   * Records a sign-in or socket auth: `last_seen_at`, and where it came from. The first network
   * is filled in too for devices enrolled before networks were recorded.
   */
  private markSeen(deviceId: string, net: ObservedNetwork | null): void {
    const now = this.clock.now();
    if (!net) {
      this.sql.exec("UPDATE devices SET last_seen_at = ? WHERE device_id = ?", now, deviceId);
      return;
    }
    const json = JSON.stringify({ ...net, at: now } satisfies DeviceNetwork);
    this.sql.exec(
      "UPDATE devices SET last_seen_at = ?, last_net = ?, first_net = COALESCE(first_net, ?) WHERE device_id = ?",
      now,
      json,
      json,
      deviceId,
    );
  }

  private static parseNet(raw: string | null): DeviceNetwork | null {
    if (!raw) return null;
    try {
      return JSON.parse(raw) as DeviceNetwork;
    } catch {
      return null;
    }
  }

  /** A device counts as online while it has an authenticated sync socket. */
  private isOnline(deviceId: string): boolean {
    for (const ws of this.ctx.getWebSockets(`device:${deviceId}`)) {
      const att = ws.deserializeAttachment() as SocketAttachment | null;
      if (att?.authed) return true;
    }
    return false;
  }

  private deviceInfo(row: DeviceRow): DeviceInfo {
    return {
      device_id: row.device_id,
      device_pubkey: row.device_pubkey,
      pq_device_pubkey: row.pq_device_pubkey,
      platform: row.platform as DeviceInfo["platform"],
      name: row.name,
      created_at: row.created_at,
      last_seen_at: row.last_seen_at,
      revoked_at: row.revoked_at,
      statement: JSON.parse(row.statement),
      identity_signature: row.identity_signature,
      pq_identity_signature: row.pq_identity_signature,
      first_network: AccountDO.parseNet(row.first_net),
      last_network: AccountDO.parseNet(row.last_net),
      online: row.revoked_at === null && this.isOnline(row.device_id),
    };
  }

  private async verifyEnrollment(acc: AccountRecord, req: DeviceEnrollRequest): Promise<void> {
    const st = req.statement;
    if (st.account_id !== acc.account_id) fail("bad_request", "statement is for another account");
    const skew = LIMITS.statementSkewSeconds * 1000;
    if (Math.abs(st.created_at - this.clock.now()) > skew)
      fail("bad_request", "statement created_at outside the allowed window");
    await requireHybridStatement({
      edPub: acc.identity_pubkey,
      edSig: req.identity_signature,
      pqPub: acc.pq_identity_pubkey,
      pqSig: req.pq_identity_signature,
      purpose: "device_enroll",
      statement: st,
      what: "identity signature",
    });
    await requireHybridStatement({
      edPub: st.device_pubkey,
      edSig: req.device_signature,
      pqPub: st.pq_device_pubkey,
      pqSig: req.pq_device_signature,
      purpose: "device_possession",
      statement: st,
      what: "device signature",
    });
  }

  private insertDevice(req: DeviceEnrollRequest, net: ObservedNetwork | null): DeviceRow {
    const st = req.statement;
    const netJson = net
      ? JSON.stringify({ ...net, at: this.clock.now() } satisfies DeviceNetwork)
      : null;
    const row: DeviceRow = {
      device_id: st.device_id,
      device_pubkey: st.device_pubkey,
      pq_device_pubkey: st.pq_device_pubkey,
      platform: st.platform,
      name: st.name ?? null,
      created_at: this.clock.now(),
      last_seen_at: null,
      revoked_at: null,
      statement: JSON.stringify(st),
      identity_signature: req.identity_signature,
      pq_identity_signature: req.pq_identity_signature,
      first_net: netJson,
      last_net: netJson,
    };
    this.sql.exec(
      `INSERT INTO devices (device_id, device_pubkey, pq_device_pubkey, platform, name, created_at, last_seen_at, revoked_at, statement, identity_signature, pq_identity_signature, first_net, last_net)
       VALUES (?, ?, ?, ?, ?, ?, NULL, NULL, ?, ?, ?, ?, ?)`,
      row.device_id,
      row.device_pubkey,
      row.pq_device_pubkey,
      row.platform,
      row.name,
      row.created_at,
      row.statement,
      row.identity_signature,
      row.pq_identity_signature,
      row.first_net,
      row.last_net,
    );
    return row;
  }

  /** Enrollment is authorized by the identity signature alone (recovery login or QR pairing). */
  async enrollDevice(
    req: DeviceEnrollRequest,
    net: ObservedNetwork | null = null,
  ): Promise<{ device: DeviceInfo; session: SessionResponse }> {
    const acc = this.loadAccount();
    if (!acc) fail("not_found", "account not found");
    await this.verifyEnrollment(acc, req);
    const moved = this.loadMoved();
    if (moved) failMoved(moved);
    const existing = this.getDevice(req.statement.device_id);
    if (existing) {
      if (existing.revoked_at !== null)
        fail("device_revoked", "device id was revoked; generate a new one");
      // S3c: reject enroll replay rather than minting a fresh session token.
      fail("device_exists", "device id already enrolled");
    }
    const row = this.insertDevice(req, net);
    this.broadcast({
      type: "account_updated",
      bundle_version: acc.bundle_version,
      fields: ["devices"],
    });
    return { device: this.deviceInfo(row), session: await this.session(row.device_id) };
  }

  async listDevices(caller: Caller): Promise<DeviceInfo[]> {
    this.requireAccount();
    this.requireActiveDevice(caller.deviceId);
    return this.sql
      .exec<DeviceRow>("SELECT * FROM devices ORDER BY created_at")
      .toArray()
      .map((r) => this.deviceInfo(r));
  }

  /**
   * Revocation (PLAN §6.5): mark revoked, close the device's socket with 4001, and return the
   * vaults to notify so the Worker can tell each VaultDO to refuse the device's writes.
   */
  async revokeDevice(
    caller: Caller,
    targetId: string,
  ): Promise<{ device: DeviceInfo; vaultIds: string[] }> {
    const acc = this.requireAccount();
    this.requireActiveDevice(caller.deviceId);
    const target = this.getDevice(targetId) ?? fail("not_found", "device not found");
    const now = this.clock.now();
    if (target.revoked_at === null) {
      this.sql.exec("UPDATE devices SET revoked_at = ? WHERE device_id = ?", now, targetId);
      target.revoked_at = now;
    }
    // Approvals plan §6.4: a revoked device keeps no push registration and no pending request.
    this.sql.exec("DELETE FROM push_registrations WHERE device_id = ?", targetId);
    this.sql.exec("DELETE FROM approval_pushes WHERE device_id = ?", targetId);
    for (const row of this.sql
      .exec<ApprovalRow>(
        "SELECT * FROM approvals WHERE requester_device_id = ? AND state = 'pending'",
        targetId,
      )
      .toArray()) {
      this.closeApproval(row, "cancelled", "cancelled");
    }
    for (const ws of this.ctx.getWebSockets(`device:${targetId}`)) {
      this.send(ws, { type: "device_revoked", device_id: targetId, revoked_at: target.revoked_at });
      try {
        ws.close(WS_CLOSE.deviceRevoked, "device revoked");
      } catch {}
    }
    this.broadcast({ type: "device_revoked", device_id: targetId, revoked_at: target.revoked_at });
    this.broadcast({
      type: "account_updated",
      bundle_version: acc.bundle_version,
      fields: ["devices"],
    });
    const vaultIds = this.sql
      .exec<{ vault_id: string }>("SELECT vault_id FROM vaults")
      .toArray()
      .map((r) => r.vault_id);
    return { device: this.deviceInfo(target), vaultIds };
  }

  async revokedDeviceIds(): Promise<string[]> {
    return this.sql
      .exec<{ device_id: string }>("SELECT device_id FROM devices WHERE revoked_at IS NOT NULL")
      .toArray()
      .map((r) => r.device_id);
  }

  // -------------------------------------------------------------------------------------------
  // Vault mirror and invites inbox
  // -------------------------------------------------------------------------------------------

  async mirrorVault(v: VaultSummary): Promise<void> {
    this.sql.exec(
      `INSERT INTO vaults (vault_id, kind, role, status, updated_at) VALUES (?, ?, ?, ?, ?)
       ON CONFLICT(vault_id) DO UPDATE SET kind = excluded.kind, role = excluded.role, status = excluded.status, updated_at = excluded.updated_at`,
      v.vault_id,
      v.kind,
      v.role,
      v.status,
      v.updated_at,
    );
  }

  async dropVault(vaultId: string): Promise<void> {
    this.sql.exec("DELETE FROM vaults WHERE vault_id = ?", vaultId);
    this.sql.exec("DELETE FROM invites WHERE vault_id = ?", vaultId);
  }

  async listVaults(caller: Caller): Promise<VaultSummary[]> {
    this.requireActiveDevice(caller.deviceId);
    return this.sql
      .exec<VaultSummary>("SELECT * FROM vaults ORDER BY updated_at")
      .toArray()
      .map((r) => ({ ...r }));
  }

  async vaultIds(): Promise<string[]> {
    return this.sql
      .exec<{ vault_id: string }>("SELECT vault_id FROM vaults")
      .toArray()
      .map((r) => r.vault_id);
  }

  async addInvite(invite: VaultInvite): Promise<void> {
    this.sql.exec(
      `INSERT INTO invites (vault_id, payload, created_at) VALUES (?, ?, ?)
       ON CONFLICT(vault_id) DO UPDATE SET payload = excluded.payload, created_at = excluded.created_at`,
      invite.vault_id,
      JSON.stringify(invite),
      this.clock.now(),
    );
    this.broadcast({ type: "invite", invite });
  }

  async removeInvite(vaultId: string): Promise<void> {
    this.sql.exec("DELETE FROM invites WHERE vault_id = ?", vaultId);
  }

  /** Vaults with a pending invite, without a device caller (account deletion only). */
  async inviteVaultIds(): Promise<string[]> {
    return this.sql
      .exec<{ vault_id: string }>("SELECT vault_id FROM invites ORDER BY created_at")
      .toArray()
      .map((r) => r.vault_id);
  }

  async listInvites(caller: Caller): Promise<VaultInvite[]> {
    this.requireActiveDevice(caller.deviceId);
    return this.sql
      .exec<{ payload: string }>("SELECT payload FROM invites ORDER BY created_at")
      .toArray()
      .map((r) => JSON.parse(r.payload) as VaultInvite);
  }

  // -------------------------------------------------------------------------------------------
  // Agent approvals (crypto-spec §15.11, approvals plan §6.4, §6.5)
  // -------------------------------------------------------------------------------------------

  /** Long-poll waiters per approval id, woken when the request closes. */
  private readonly approvalWaiters = new Map<string, Set<() => void>>();
  private push: PushHook | null = null;

  /**
   * Override to plug in a push sender (approvals plan A11). The default is the Liso push relay
   * when PUSH_RELAY_URL and PUSH_RELAY_KEY are set (Phase 8), else live sockets only.
   */
  protected pushHook(): PushHook {
    return defaultPushHook(this.env);
  }

  private getPushHook(): PushHook {
    this.push ??= this.pushHook();
    return this.push;
  }

  private getApproval(approvalId: string): ApprovalRow | null {
    return (
      this.sql
        .exec<ApprovalRow>("SELECT * FROM approvals WHERE approval_id = ?", approvalId)
        .toArray()[0] ?? null
    );
  }

  private approvalInfo(row: ApprovalRow): ApprovalInfo {
    const info: ApprovalInfo = {
      approval_id: row.approval_id,
      ciphertext: row.ciphertext,
      nonce: row.nonce,
      requester_device_id: row.requester_device_id,
      expires_at: row.expires_at,
      state: row.state,
      created_at: row.created_at,
    };
    if (row.answer) info.answer = JSON.parse(row.answer) as ApprovalAnswerRequest;
    return info;
  }

  private registeredDeviceIds(): string[] {
    return this.sql
      .exec<{ device_id: string }>(
        "SELECT p.device_id FROM push_registrations p JOIN devices d ON d.device_id = p.device_id WHERE d.revoked_at IS NULL",
      )
      .toArray()
      .map((r) => r.device_id);
  }

  /** Sends to the authenticated sockets of these devices; returns how many sockets got it. */
  private sendToDevices(deviceIds: Iterable<string>, event: AccountEvent): number {
    let n = 0;
    for (const id of deviceIds) {
      for (const ws of this.ctx.getWebSockets(`device:${id}`)) {
        const att = ws.deserializeAttachment() as SocketAttachment | null;
        if (att?.authed && att.deviceId === id) {
          this.send(ws, event);
          n++;
        }
      }
    }
    return n;
  }

  /**
   * Closes a pending request: drops the ciphertext, wakes the requester's long-poll and tells
   * the registered devices (except the one that answered) with `approval_closed`. Devices that
   * got an `aa` push for it and have no live socket get a silent `ac` push instead, so a
   * notification shown while the app was in the background goes away (approvals plan §6.5).
   * Close pushes are not rate limited: there is at most one per request push.
   */
  private closeApproval(
    row: ApprovalRow,
    state: Exclude<ApprovalState, "pending">,
    outcome: AgentApprovalOutcome,
    answer: ApprovalAnswerRequest | null = null,
  ): void {
    const now = this.clock.now();
    const approver = answer?.statement.approver_device_id ?? null;
    this.sql.exec(
      "UPDATE approvals SET state = ?, ciphertext = NULL, nonce = NULL, client_hint = NULL, answer = ?, approver_device_id = ?, closed_at = ? WHERE approval_id = ? AND state = 'pending'",
      state,
      answer ? JSON.stringify(answer) : null,
      approver,
      now,
      row.approval_id,
    );
    this.sql.exec(
      "UPDATE push_registrations SET deferred_approval_id = NULL, deferred_at = NULL WHERE deferred_approval_id = ?",
      row.approval_id,
    );
    this.sendToDevices(
      this.registeredDeviceIds().filter((d) => d !== approver),
      {
        type: "approval_closed",
        approval_id: row.approval_id,
        outcome,
        approver_device_id: approver,
      },
    );
    this.pushApprovalClosed(row.approval_id, approver);
    this.wakeApproval(row.approval_id);
  }

  /** Records that these devices got an `aa` push for the request (for the later `ac` push). */
  private recordApprovalPushes(approvalId: string, regs: PushRow[]): void {
    for (const reg of regs) {
      this.sql.exec(
        "INSERT OR IGNORE INTO approval_pushes (approval_id, device_id) VALUES (?, ?)",
        approvalId,
        reg.device_id,
      );
    }
  }

  private pushApprovalClosed(approvalId: string, approver: string | null): void {
    const pushed = this.sql
      .exec<PushRow>(
        `SELECT p.* FROM approval_pushes a
           JOIN push_registrations p ON p.device_id = a.device_id
           JOIN devices d ON d.device_id = p.device_id
         WHERE a.approval_id = ? AND d.revoked_at IS NULL`,
        approvalId,
      )
      .toArray();
    this.sql.exec("DELETE FROM approval_pushes WHERE approval_id = ?", approvalId);
    const targets = pushed.filter(
      (r) => r.device_id !== approver && r.provider !== "socket" && !this.isOnline(r.device_id),
    );
    if (targets.length) {
      this.ctx.waitUntil(this.deliverPushes(targets, { t: "ac", id: approvalId }));
    }
  }

  private wakeApproval(approvalId: string): void {
    const waiters = this.approvalWaiters.get(approvalId);
    if (!waiters) return;
    this.approvalWaiters.delete(approvalId);
    for (const w of waiters) w();
  }

  /** Expires every pending request past its deadline (also run by the alarm). */
  private expireDueApprovals(): void {
    const due = this.sql
      .exec<ApprovalRow>(
        "SELECT * FROM approvals WHERE state = 'pending' AND expires_at <= ?",
        this.clock.now(),
      )
      .toArray();
    for (const row of due) this.closeApproval(row, "expired", "expired");
  }

  /** The next time the alarm has approval work: an expiry, a row to drop, a deferred push. */
  private nextApprovalWake(): number | null {
    const r = this.sql
      .exec<{ a: number | null; b: number | null; c: number | null }>(
        `SELECT
           (SELECT MIN(expires_at) FROM approvals WHERE state = 'pending') AS a,
           (SELECT MIN(expires_at) FROM approvals) AS b,
           (SELECT MIN(deferred_at) FROM push_registrations WHERE deferred_at IS NOT NULL) AS c`,
      )
      .one();
    const times = [r.a, r.b === null ? null : r.b + APPROVAL_RETENTION_MS, r.c].filter(
      (t): t is number => t !== null,
    );
    return times.length ? Math.min(...times) : null;
  }

  private async scheduleApprovalAlarm(): Promise<void> {
    const next = this.nextApprovalWake();
    if (next !== null) await this.ensureAlarm(next);
  }

  /** `POST /v1/approvals`: stores the sealed request and wakes the registered devices. */
  async createApproval(caller: Caller, req: ApprovalCreateRequest): Promise<ApprovalInfo> {
    this.requireAccount();
    this.requireActiveDevice(caller.deviceId);
    const now = this.clock.now();
    this.expireDueApprovals();
    let ctLen: number;
    let nonceLen: number;
    try {
      ctLen = fromB64Url(req.ciphertext).length;
      nonceLen = fromB64Url(req.nonce).length;
    } catch {
      fail("validation_failed", "ciphertext and nonce must be base64url");
    }
    if (nonceLen !== 24) fail("validation_failed", "nonce must be 24 bytes");
    if (ctLen < 17) fail("validation_failed", "ciphertext too short");
    if (ctLen > LIMITS.maxApprovalCiphertextBytes) {
      fail("payload_too_large", `ciphertext exceeds ${LIMITS.maxApprovalCiphertextBytes} bytes`);
    }
    if (req.expires_at <= now) fail("validation_failed", "expires_at is in the past");
    const maxExpiry = now + (LIMITS.approvalSeconds + LIMITS.approvalSkewSeconds) * 1000;
    if (req.expires_at > maxExpiry) {
      fail("validation_failed", `expires_at is more than ${LIMITS.approvalSeconds} s away`);
    }
    if (req.client_hint !== undefined && req.client_hint.length > 64) {
      fail("validation_failed", "client_hint is longer than 64 UTF-16 units");
    }
    if (this.getApproval(req.approval_id)) fail("conflict", "approval_id already used");
    const counts = this.sql
      .exec<{ pending: number; recent: number }>(
        `SELECT
           (SELECT COUNT(*) FROM approvals WHERE state = 'pending') AS pending,
           (SELECT COUNT(*) FROM approvals WHERE created_at > ?) AS recent`,
        now - 60_000,
      )
      .one();
    if (counts.pending >= LIMITS.maxPendingApprovals) {
      fail("rate_limited", `at most ${LIMITS.maxPendingApprovals} pending approval requests`);
    }
    if (counts.recent >= LIMITS.approvalsPerMinute) {
      fail("rate_limited", `at most ${LIMITS.approvalsPerMinute} approval requests per minute`);
    }
    const row: ApprovalRow = {
      approval_id: req.approval_id,
      requester_device_id: caller.deviceId,
      nonce: req.nonce,
      ciphertext: req.ciphertext,
      expires_at: req.expires_at,
      created_at: now,
      state: "pending",
      answer: null,
      approver_device_id: null,
      closed_at: null,
      client_hint: normalizeClientHint(req.client_hint) ?? null,
    };
    this.sql.exec(
      `INSERT INTO approvals (approval_id, requester_device_id, nonce, ciphertext, expires_at, created_at, state, client_hint)
       VALUES (?, ?, ?, ?, ?, ?, 'pending', ?)`,
      row.approval_id,
      row.requester_device_id,
      row.nonce,
      row.ciphertext,
      row.expires_at,
      row.created_at,
      row.client_hint,
    );
    this.fanOutApproval(row);
    await this.scheduleApprovalAlarm();
    return this.approvalInfo(row);
  }

  /**
   * Live socket first, push second (approvals plan A7): every registered device with an open
   * socket gets `approval_requested`; registered devices without one get a push wake-up, at
   * most one per device per `LIMITS.pushIntervalSeconds` (later ones are deferred and
   * coalesced to the newest pending request).
   */
  private fanOutApproval(row: ApprovalRow): void {
    const now = this.clock.now();
    const regs = this.sql
      .exec<PushRow>(
        "SELECT p.* FROM push_registrations p JOIN devices d ON d.device_id = p.device_id WHERE d.revoked_at IS NULL AND p.device_id != ?",
        row.requester_device_id,
      )
      .toArray();
    this.sendToDevices(
      regs.map((r) => r.device_id),
      {
        type: "approval_requested",
        approval_id: row.approval_id,
        expires_at: row.expires_at,
        requester_device_id: row.requester_device_id,
      },
    );
    const interval = LIMITS.pushIntervalSeconds * 1000;
    const sendNow: PushRow[] = [];
    for (const reg of regs) {
      if (reg.provider === "socket" || this.isOnline(reg.device_id)) continue;
      if (reg.last_push_at !== null && now - reg.last_push_at < interval) {
        this.sql.exec(
          "UPDATE push_registrations SET deferred_approval_id = ?, deferred_at = ? WHERE device_id = ?",
          row.approval_id,
          reg.last_push_at + interval,
          reg.device_id,
        );
      } else {
        this.sql.exec(
          "UPDATE push_registrations SET last_push_at = ?, deferred_approval_id = NULL, deferred_at = NULL WHERE device_id = ?",
          now,
          reg.device_id,
        );
        sendNow.push(reg);
      }
    }
    if (sendNow.length) {
      this.recordApprovalPushes(row.approval_id, sendNow);
      this.ctx.waitUntil(this.deliverPushes(sendNow, AccountDO.requestPush(row)));
    }
  }

  /**
   * The `aa` push for a request: id, expiry and the unauthenticated client hint (approvals plan
   * A6, owner decision 2026-12-05: for the iOS Live Activity).
   */
  private static requestPush(row: ApprovalRow): PushPayload {
    const p: PushPayload = { t: "aa", id: row.approval_id, x: row.expires_at };
    if (row.client_hint) p.c = row.client_hint;
    return p;
  }

  private static pushTarget(reg: PushRow): PushTarget {
    const t: PushTarget = { device_id: reg.device_id, provider: reg.provider };
    if (reg.token) t.token = reg.token;
    if (reg.endpoint) t.endpoint = reg.endpoint;
    if (reg.keys) t.keys = JSON.parse(reg.keys) as NonNullable<PushTarget["keys"]>;
    if (reg.env) t.env = reg.env as NonNullable<PushTarget["env"]>;
    if (reg.live_activity_token) t.live_activity_token = reg.live_activity_token;
    return t;
  }

  /** Sends wake-ups; a registration the provider reports as gone is deleted. */
  private async deliverPushes(regs: PushRow[], payload: PushPayload): Promise<void> {
    const hook = this.getPushHook();
    await Promise.all(
      regs.map(async (reg) => {
        let result: Awaited<ReturnType<PushHook["send"]>>;
        try {
          result = await hook.send(AccountDO.pushTarget(reg), payload);
        } catch {
          result = { status: "failed", reason: "push hook threw" };
        }
        if (result.status === "invalid_token") {
          // Only the registration that failed; the device may have re-registered meanwhile.
          this.sql.exec(
            "DELETE FROM push_registrations WHERE device_id = ? AND provider = ? AND COALESCE(token, '') = ? AND COALESCE(endpoint, '') = ?",
            reg.device_id,
            reg.provider,
            reg.token ?? "",
            reg.endpoint ?? "",
          );
        } else if (result.clear_live_activity_token && reg.live_activity_token) {
          // Only the Live Activity token (the alert fallback used the device token); and only
          // if the device hasn't registered a new one meanwhile.
          this.sql.exec(
            "UPDATE push_registrations SET live_activity_token = NULL WHERE device_id = ? AND live_activity_token = ?",
            reg.device_id,
            reg.live_activity_token,
          );
        }
      }),
    );
  }

  /** Deferred (coalesced) pushes that are due: send the newest still-pending request. */
  private runDeferredPushes(): void {
    const now = this.clock.now();
    const due = this.sql
      .exec<PushRow>(
        "SELECT p.* FROM push_registrations p JOIN devices d ON d.device_id = p.device_id WHERE d.revoked_at IS NULL AND p.deferred_at IS NOT NULL AND p.deferred_at <= ?",
        now,
      )
      .toArray();
    const byApproval = new Map<string, { row: ApprovalRow; regs: PushRow[] }>();
    for (const reg of due) {
      const approvalId = reg.deferred_approval_id as string;
      this.sql.exec(
        "UPDATE push_registrations SET deferred_approval_id = NULL, deferred_at = NULL WHERE device_id = ?",
        reg.device_id,
      );
      const row = this.getApproval(approvalId);
      if (row?.state !== "pending" || this.isOnline(reg.device_id)) continue;
      this.sql.exec(
        "UPDATE push_registrations SET last_push_at = ? WHERE device_id = ?",
        now,
        reg.device_id,
      );
      const entry = byApproval.get(approvalId) ?? { row, regs: [] };
      entry.regs.push(reg);
      byApproval.set(approvalId, entry);
    }
    for (const [approvalId, { row, regs }] of byApproval) {
      this.recordApprovalPushes(approvalId, regs);
      this.ctx.waitUntil(this.deliverPushes(regs, AccountDO.requestPush(row)));
    }
  }

  /**
   * `GET /v1/approvals?state=pending`: the pending, unexpired requests, oldest first, so an
   * approver catches up on requests made while it was closed or locked. Only devices that can
   * answer (active, non-CLI) may list them.
   */
  async listPendingApprovals(caller: Caller): Promise<ApprovalInfo[]> {
    this.requireAccount();
    const dev = this.requireActiveDevice(caller.deviceId);
    if (dev.platform === "cli") fail("forbidden", "CLI devices can't list agent requests");
    this.expireDueApprovals();
    return this.sql
      .exec<ApprovalRow>(
        "SELECT * FROM approvals WHERE state = 'pending' AND expires_at > ? ORDER BY created_at, approval_id LIMIT ?",
        this.clock.now(),
        LIMITS.maxPendingApprovals,
      )
      .toArray()
      .map((row) => this.approvalInfo(row));
  }

  /** `GET /v1/approvals/:id`: any active device of the account. */
  async getApprovalInfo(caller: Caller, approvalId: string): Promise<ApprovalInfo> {
    this.requireAccount();
    this.requireActiveDevice(caller.deviceId);
    this.expireDueApprovals();
    const row = this.getApproval(approvalId) ?? fail("not_found", "approval not found");
    return this.approvalInfo(row);
  }

  /**
   * `POST /v1/approvals/:id/answer`. The caller must be the signing approver: an active,
   * non-CLI device of this account whose hybrid signature over the statement verifies. The
   * server can't check `request_hash` (it can't read the request); the CLI does. First valid
   * answer wins.
   */
  async answerApproval(
    caller: Caller,
    approvalId: string,
    req: ApprovalAnswerRequest,
  ): Promise<ApprovalInfo> {
    const acc = this.requireAccount();
    const approver = this.requireActiveDevice(caller.deviceId);
    this.expireDueApprovals();
    const row = this.getApproval(approvalId) ?? fail("not_found", "approval not found");
    if (row.state !== "pending") fail("conflict", `approval is ${row.state}`);
    if (approver.platform === "cli") fail("forbidden", "CLI devices can't approve agent requests");
    const st = req.statement;
    const ruleError = approvalStatementError(st);
    if (ruleError !== null) fail("validation_failed", `invalid statement: ${ruleError}`);
    if (st.approval_id !== row.approval_id)
      fail("bad_request", "statement is for another approval");
    if (st.account_id !== acc.account_id) fail("bad_request", "statement is for another account");
    if (st.requester_device_id !== row.requester_device_id) {
      fail("bad_request", "statement names another requester");
    }
    if (st.approver_device_id !== caller.deviceId) {
      fail("forbidden", "statement must be signed by the calling device");
    }
    if (st.decided_at > row.expires_at + LIMITS.approvalSkewSeconds * 1000) {
      fail("bad_request", "decided_at is after the request expired");
    }
    await requireHybridStatement({
      edPub: approver.device_pubkey,
      edSig: req.signature,
      pqPub: approver.pq_device_pubkey,
      pqSig: req.pq_signature,
      purpose: "agent_approval",
      statement: approvalSigningStatement(st),
      what: "approval signature",
    });
    // Re-read after the async verify: another answer may have won meanwhile.
    const current = this.getApproval(approvalId);
    if (current?.state !== "pending") {
      fail("conflict", `approval is ${current?.state ?? "gone"}`);
    }
    const answer: ApprovalAnswerRequest = {
      statement: approvalSigningStatement(st) as ApprovalAnswerRequest["statement"],
      signature: req.signature,
      pq_signature: req.pq_signature,
    };
    this.closeApproval(
      current,
      "answered",
      st.decision === "approve" ? "approved" : "denied",
      answer,
    );
    return this.approvalInfo(this.getApproval(approvalId) as ApprovalRow);
  }

  private requireOwnApproval(caller: Caller, approvalId: string): ApprovalRow {
    this.requireAccount();
    this.requireActiveDevice(caller.deviceId);
    this.expireDueApprovals();
    const row = this.getApproval(approvalId) ?? fail("not_found", "approval not found");
    if (row.requester_device_id !== caller.deviceId) {
      fail("forbidden", "only the requesting device can do this");
    }
    return row;
  }

  /**
   * `GET /v1/approvals/:id/wait`: returns when the request closes, at its expiry, or after
   * `timeoutSeconds` (then `state` is still `pending`). Requester only.
   */
  async waitApproval(
    caller: Caller,
    approvalId: string,
    timeoutSeconds: number,
  ): Promise<ApprovalWaitResponse> {
    let row = this.requireOwnApproval(caller, approvalId);
    if (row.state === "pending" && timeoutSeconds > 0) {
      const ms = Math.min(
        timeoutSeconds * 1000,
        LIMITS.approvalWaitSeconds * 1000,
        Math.max(0, row.expires_at - this.clock.now()),
      );
      let wake: () => void = () => {};
      const woken = new Promise<void>((resolve) => {
        wake = resolve;
      });
      const set = this.approvalWaiters.get(approvalId) ?? new Set();
      set.add(wake);
      this.approvalWaiters.set(approvalId, set);
      let timer: ReturnType<typeof setTimeout> | undefined;
      try {
        await Promise.race([
          woken,
          new Promise<void>((resolve) => {
            timer = setTimeout(resolve, ms);
          }),
        ]);
      } finally {
        if (timer !== undefined) clearTimeout(timer);
        const s = this.approvalWaiters.get(approvalId);
        s?.delete(wake);
        if (s && s.size === 0) this.approvalWaiters.delete(approvalId);
      }
      this.expireDueApprovals();
      row = this.getApproval(approvalId) ?? row;
    }
    const out: ApprovalWaitResponse = { state: row.state };
    if (row.answer) out.answer = JSON.parse(row.answer) as ApprovalAnswerRequest;
    return out;
  }

  /** `DELETE /v1/approvals/:id`: requester only. Idempotent for a cancelled request. */
  async cancelApproval(caller: Caller, approvalId: string): Promise<void> {
    const row = this.requireOwnApproval(caller, approvalId);
    if (row.state === "cancelled") return;
    if (row.state !== "pending") fail("conflict", `approval is ${row.state}`);
    this.closeApproval(row, "cancelled", "cancelled");
  }

  /** `PUT /v1/devices/:id/push`: the calling device registers itself for approvals. */
  async putPushRegistration(caller: Caller, req: PushRegistrationRequest): Promise<void> {
    this.requireAccount();
    const dev = this.requireActiveDevice(caller.deviceId);
    if (dev.platform === "cli") fail("forbidden", "CLI devices can't approve agent requests");
    // keys: true = required, false = not allowed, null = optional (UnifiedPush may encrypt).
    const needs = {
      apns: { token: true, endpoint: false, keys: false },
      fcm: { token: true, endpoint: false, keys: false },
      unifiedpush: { token: false, endpoint: true, keys: null },
      webpush: { token: false, endpoint: true, keys: true },
      socket: { token: false, endpoint: false, keys: false },
    }[req.provider];
    if (needs.token !== (req.token !== undefined)) {
      fail(
        "validation_failed",
        `token is ${needs.token ? "required" : "not allowed"} for ${req.provider}`,
      );
    }
    if (needs.endpoint !== (req.endpoint !== undefined)) {
      fail(
        "validation_failed",
        `endpoint is ${needs.endpoint ? "required" : "not allowed"} for ${req.provider}`,
      );
    }
    if (needs.keys !== null && needs.keys !== (req.keys !== undefined)) {
      fail(
        "validation_failed",
        `keys are ${needs.keys ? "required" : "not allowed"} for ${req.provider}`,
      );
    }
    if (req.endpoint !== undefined && !req.endpoint.startsWith("https://")) {
      fail("validation_failed", "endpoint must be https");
    }
    if (req.env !== undefined && req.provider !== "apns") {
      fail("validation_failed", "env is only for apns");
    }
    if (req.live_activity_token !== undefined && req.provider !== "apns") {
      fail("validation_failed", "live_activity_token is only for apns");
    }
    // Re-registering without live_activity_token clears it.
    this.sql.exec(
      `INSERT INTO push_registrations (device_id, provider, token, endpoint, keys, env, live_activity_token, updated_at)
       VALUES (?, ?, ?, ?, ?, ?, ?, ?)
       ON CONFLICT(device_id) DO UPDATE SET provider = excluded.provider, token = excluded.token,
         endpoint = excluded.endpoint, keys = excluded.keys, env = excluded.env,
         live_activity_token = excluded.live_activity_token, updated_at = excluded.updated_at`,
      caller.deviceId,
      req.provider,
      req.token ?? null,
      req.endpoint ?? null,
      req.keys ? JSON.stringify(req.keys) : null,
      req.provider === "apns" ? (req.env ?? "prod") : null,
      req.live_activity_token ?? null,
      this.clock.now(),
    );
  }

  /** `DELETE /v1/devices/:id/push`: the calling device stops receiving approvals. */
  async deletePushRegistration(caller: Caller): Promise<void> {
    this.requireAccount();
    this.requireActiveDevice(caller.deviceId);
    this.sql.exec("DELETE FROM push_registrations WHERE device_id = ?", caller.deviceId);
  }

  /** Whether a device has a push registration (tests and diagnostics; no secrets returned). */
  async pushProviderOf(deviceId: string): Promise<string | null> {
    return (
      this.sql
        .exec<{ provider: string }>(
          "SELECT provider FROM push_registrations WHERE device_id = ?",
          deviceId,
        )
        .toArray()[0]?.provider ?? null
    );
  }

  // -------------------------------------------------------------------------------------------
  // Socket hub
  // -------------------------------------------------------------------------------------------

  /** Pushes an event to every authenticated socket. Called by VaultDO fan-out and locally. */
  async notify(event: AccountEvent): Promise<number> {
    if (event.type === "membership_changed" && event.change !== "invited") {
      // keep the mirror in step with membership events about this account
      const acc = this.loadAccount();
      if (acc && event.account_id === acc.account_id) {
        if (["removed", "left", "deleted", "declined"].includes(event.change)) {
          await this.dropVault(event.vault_id);
        } else if (event.role) {
          await this.mirrorVault({
            vault_id: event.vault_id,
            kind: event.kind,
            role: event.role,
            status: "active",
            updated_at: this.clock.now(),
          });
        }
      }
    }
    return this.broadcast(event);
  }

  private broadcast(event: AccountEvent): number {
    let n = 0;
    for (const ws of this.ctx.getWebSockets()) {
      const att = ws.deserializeAttachment() as SocketAttachment | null;
      if (att?.authed) {
        this.send(ws, event);
        n++;
      }
    }
    return n;
  }

  private send(ws: WebSocket, msg: unknown): void {
    try {
      ws.send(JSON.stringify(msg));
    } catch {
      // socket already closing
    }
  }

  async fetch(request: Request): Promise<Response> {
    if (request.headers.get("Upgrade")?.toLowerCase() !== "websocket") {
      return new Response("expected websocket", { status: 426 });
    }
    if (!this.loadAccount()) return new Response("account not found", { status: 404 });
    const deviceId = new URL(request.url).searchParams.get("device_id") ?? "";
    const pair = new WebSocketPair();
    const [client, server] = [pair[0], pair[1]];
    this.ctx.acceptWebSocket(server, [`device:${deviceId}`]);
    const att: SocketAttachment = {
      deviceId,
      authed: false,
      connectedAt: this.clock.now(),
      net: decodeNetworkHeader(request.headers.get(NETWORK_HEADER)),
    };
    server.serializeAttachment(att);
    await this.ensureAlarm(this.clock.now() + AUTH_TIMEOUT_MS);
    return new Response(null, { status: 101, webSocket: client });
  }

  async webSocketMessage(ws: WebSocket, message: string | ArrayBuffer): Promise<void> {
    const att = ws.deserializeAttachment() as SocketAttachment;
    let parsed: WsClientMessage;
    try {
      parsed = WsClientMessage.parse(
        JSON.parse(typeof message === "string" ? message : new TextDecoder().decode(message)),
      );
    } catch {
      this.send(ws, { type: "error", code: "bad_request", message: "malformed message" });
      if (!att.authed) ws.close(WS_CLOSE.badMessage, "malformed message");
      return;
    }
    if (!att.authed) {
      if (parsed.type !== "auth") {
        ws.close(WS_CLOSE.authFailed, "first message must be auth");
        return;
      }
      try {
        const acc = this.requireAccount();
        const claims = await verifyAccessToken(
          requireSecret(this.env.TOKEN_SECRET),
          parsed.token,
          this.clock.now(),
        );
        if (claims.a !== acc.account_id || claims.d !== att.deviceId)
          fail("unauthorized", "token does not match socket");
        const dev = this.getDevice(claims.d);
        if (!dev) fail("unauthorized", "unknown device");
        if (dev.revoked_at !== null) {
          this.send(ws, {
            type: "device_revoked",
            device_id: dev.device_id,
            revoked_at: dev.revoked_at,
          });
          ws.close(WS_CLOSE.deviceRevoked, "device revoked");
          return;
        }
        for (const other of this.ctx.getWebSockets(`device:${att.deviceId}`)) {
          if (other === ws) continue;
          const oa = other.deserializeAttachment() as SocketAttachment | null;
          if (oa?.authed) {
            try {
              other.close(WS_CLOSE.replaced, "replaced by a newer socket");
            } catch {}
          }
        }
        att.authed = true;
        ws.serializeAttachment(att);
        this.markSeen(dev.device_id, att.net ?? null);
        this.send(ws, { type: "auth_ok", account_id: acc.account_id, device_id: dev.device_id });
      } catch (err) {
        const api = toApiError(err) ?? new ApiError("unauthorized", "auth failed");
        this.send(ws, { type: "error", code: api.code, message: api.publicMessage });
        ws.close(WS_CLOSE.authFailed, "auth failed");
      }
      return;
    }
    if (parsed.type === "ping") {
      this.send(ws, {
        type: "pong",
        ...(parsed.id ? { id: parsed.id } : {}),
        time: this.clock.now(),
      });
    } else {
      this.send(ws, { type: "error", code: "bad_request", message: "already authenticated" });
    }
  }

  async webSocketClose(ws: WebSocket, code: number, reason: string): Promise<void> {
    try {
      ws.close(code, reason);
    } catch {}
  }

  async webSocketError(ws: WebSocket): Promise<void> {
    try {
      ws.close(1011, "error");
    } catch {}
  }

  private async ensureAlarm(at: number): Promise<void> {
    const current = await this.ctx.storage.getAlarm();
    if (current === null || current > at) await this.ctx.storage.setAlarm(at);
  }

  /**
   * Closes sockets that did not authenticate in time, prunes used challenges, expires approval
   * requests at their deadline, drops approval rows 10 minutes after expiry and sends deferred
   * pushes.
   */
  async alarm(): Promise<void> {
    const now = this.clock.now();
    let pending = false;
    for (const ws of this.ctx.getWebSockets()) {
      const att = ws.deserializeAttachment() as SocketAttachment | null;
      if (att && !att.authed) {
        if (now - att.connectedAt >= AUTH_TIMEOUT_MS) {
          try {
            ws.close(WS_CLOSE.authFailed, "auth timeout");
          } catch {}
        } else {
          pending = true;
        }
      }
    }
    let next: number | null = pending ? now + AUTH_TIMEOUT_MS : null;
    if (this.loadAccount()) {
      this.sql.exec("DELETE FROM used_challenges WHERE expires_at <= ?", now);
      this.expireDueApprovals();
      this.sql.exec("DELETE FROM approvals WHERE expires_at <= ?", now - APPROVAL_RETENTION_MS);
      this.sql.exec(
        "DELETE FROM approval_pushes WHERE approval_id NOT IN (SELECT approval_id FROM approvals WHERE state = 'pending')",
      );
      this.runDeferredPushes();
      const wake = this.nextApprovalWake();
      if (wake !== null) next = next === null ? wake : Math.min(next, wake);
    }
    if (next !== null) await this.ctx.storage.setAlarm(Math.max(next, now + 1));
  }
}

exposeRpc(AccountDO, [
  "register",
  "getAccount",
  "publicKeys",
  "updateBundle",
  "setAdmin",
  "createSession",
  "recoveryLogin",
  "markMoved",
  "getMoved",
  "movedNotice",
  "verifyDeletion",
  "deletionSummary",
  "destroy",
  "isDeviceActive",
  "enrollDevice",
  "listDevices",
  "revokeDevice",
  "revokedDeviceIds",
  "mirrorVault",
  "dropVault",
  "listVaults",
  "vaultIds",
  "addInvite",
  "removeInvite",
  "inviteVaultIds",
  "listInvites",
  "notify",
  "createApproval",
  "getApprovalInfo",
  "answerApproval",
  "waitApproval",
  "cancelApproval",
  "putPushRegistration",
  "deletePushRegistration",
  "pushProviderOf",
]);
