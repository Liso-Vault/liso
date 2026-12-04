import { DurableObject } from "cloudflare:workers";
import {
  type AccountBundle,
  type AccountEvent,
  type AccountInfo,
  type BundleUpdateRequest,
  type DeviceEnrollRequest,
  type DeviceInfo,
  LIMITS,
  type SessionResponse,
  type VaultInvite,
  type VaultSummary,
  WS_CLOSE,
  WsClientMessage,
} from "@liso/contracts";
import type { Env } from "../env.ts";
import { systemClock } from "../hooks/clock.ts";
import {
  type CheckedChallenge,
  issueAccessToken,
  requireHybridStatement,
  requireSecret,
  verifyAccessToken,
} from "../lib/crypto.ts";
import { ApiError, fail, toApiError } from "../lib/errors.ts";
import { exposeRpc } from "../lib/rpc.ts";

/** Unauthenticated account sockets are closed after this long (also used by the Worker, S4b). */
export const AUTH_TIMEOUT_MS = 10_000;

interface SocketAttachment {
  deviceId: string;
  authed: boolean;
  connectedAt: number;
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
  ): Promise<{ account: AccountInfo; device: DeviceInfo; session: SessionResponse }> {
    if (this.loadAccount()) fail("account_exists", "account already exists");
    await this.verifyEnrollment(acc, device);
    this.consumeChallenge(challenge);
    this.saveAccount(acc);
    const row = this.insertDevice(device);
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
    this.sql.exec(
      "UPDATE devices SET last_seen_at = ? WHERE device_id = ?",
      this.clock.now(),
      deviceId,
    );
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
    return this.info(acc);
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

  private insertDevice(req: DeviceEnrollRequest): DeviceRow {
    const st = req.statement;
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
    };
    this.sql.exec(
      `INSERT INTO devices (device_id, device_pubkey, pq_device_pubkey, platform, name, created_at, last_seen_at, revoked_at, statement, identity_signature, pq_identity_signature)
       VALUES (?, ?, ?, ?, ?, ?, NULL, NULL, ?, ?, ?)`,
      row.device_id,
      row.device_pubkey,
      row.pq_device_pubkey,
      row.platform,
      row.name,
      row.created_at,
      row.statement,
      row.identity_signature,
      row.pq_identity_signature,
    );
    return row;
  }

  /** Enrollment is authorized by the identity signature alone (recovery login or QR pairing). */
  async enrollDevice(
    req: DeviceEnrollRequest,
  ): Promise<{ device: DeviceInfo; session: SessionResponse }> {
    const acc = this.loadAccount();
    if (!acc) fail("not_found", "account not found");
    await this.verifyEnrollment(acc, req);
    const existing = this.getDevice(req.statement.device_id);
    if (existing) {
      if (existing.revoked_at !== null)
        fail("device_revoked", "device id was revoked; generate a new one");
      // S3c: reject enroll replay rather than minting a fresh session token.
      fail("device_exists", "device id already enrolled");
    }
    const row = this.insertDevice(req);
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
    const att: SocketAttachment = { deviceId, authed: false, connectedAt: this.clock.now() };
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
        this.sql.exec(
          "UPDATE devices SET last_seen_at = ? WHERE device_id = ?",
          this.clock.now(),
          dev.device_id,
        );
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

  /** Closes sockets that did not authenticate in time and prunes used challenges. */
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
    if (this.loadAccount()) this.sql.exec("DELETE FROM used_challenges WHERE expires_at <= ?", now);
    if (pending) await this.ctx.storage.setAlarm(now + AUTH_TIMEOUT_MS);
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
]);
