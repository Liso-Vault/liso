// SPDX-License-Identifier: Apache-2.0
/**
 * QR device pairing (PLAN §5.3, contracts `pairing.ts`, SPEC §15.7). The grant the approver
 * seals to the new device's ephemeral X25519 key is UTF-8 canonical JSON:
 *
 *     {"account": <AccountInfo>, "account_id": <uuid>, "amk": <b64url 32>,
 *      "kind": "liso-pairing-grant", "v": 1}
 *
 * The new device unwraps the keyset from `account.bundle` with the AMK, checks it matches
 * `account.identity_pubkey`, signs its own enrollment with the identity key and enrolls
 * (`POST /v1/devices/enroll`).
 */
import {
  AccountInfo,
  canonicalJson,
  type DevicePlatform,
  PairingQr,
  PairingServerMessage,
  signingBytes,
} from "@liso/contracts";
import {
  type AccountKeyset,
  fromUtf8,
  hmacSha256,
  LisoCryptoError,
  openSealedBox,
  randomBytes,
  sealBox,
  sharingPublicKeyFromSecret,
  utf8,
  uuidToBytes,
} from "@liso/crypto-ts";
import type { ApiClient } from "../api/client.js";
import {
  defaultWebSocketFactory,
  type WebSocketFactory,
  type WebSocketLike,
} from "../api/socket.js";
import { LisoSyncError, syncFail } from "../errors.js";
import { b64, constantTimeEqual, Emitter, randomInt, unb64 } from "../util.js";
import { unwrapKeyset } from "./bundle.js";

export const PAIRING_GRANT_KIND = "liso-pairing-grant";

export interface PairingGrantPayload {
  accountId: string;
  amk: Uint8Array;
  /** The account keyset (decoded grants: unwrapped from `account.bundle` and checked). */
  keyset: AccountKeyset;
  /**
   * The account as `GET /v1/account` returns it. Required to encode; `ApproverPairing.approve`
   * fetches it when the caller leaves it out.
   */
  account?: AccountInfo;
}

/** UTF-8 canonical JSON of the grant (SPEC §15.7). */
export function encodePairingGrant(g: PairingGrantPayload): Uint8Array {
  const account = g.account ?? syncFail("invalid_argument", "pairing grant needs the account");
  if (account.account_id !== g.accountId) syncFail("invalid_argument", "grant account mismatch");
  if (g.amk.length !== 32) syncFail("invalid_argument", "AMK length");
  return utf8(
    canonicalJson({
      v: 1,
      kind: PAIRING_GRANT_KIND,
      account_id: g.accountId,
      amk: b64(g.amk),
      account: account as never,
    }),
  );
}

/**
 * Decodes and checks a grant: version, kind, account id, AMK length, and that the keyset in
 * `account.bundle` opens with the AMK and matches `account.identity_pubkey`.
 */
export function decodePairingGrant(bytes: Uint8Array): PairingGrantPayload {
  let j: Record<string, unknown>;
  try {
    const parsed: unknown = JSON.parse(fromUtf8(bytes));
    if (!parsed || typeof parsed !== "object" || Array.isArray(parsed)) throw new Error("shape");
    j = parsed as Record<string, unknown>;
  } catch {
    return syncFail("pairing_failed", "malformed grant");
  }
  if (j.v !== 1 || j.kind !== PAIRING_GRANT_KIND || typeof j.account_id !== "string")
    syncFail("pairing_failed", "unknown pairing grant format");
  const parsed = AccountInfo.safeParse(j.account);
  if (!parsed.success) syncFail("pairing_failed", "malformed grant account");
  const account = parsed.data;
  if (account.account_id !== j.account_id) syncFail("pairing_failed", "grant account mismatch");
  let amk: Uint8Array;
  try {
    amk = unb64(typeof j.amk === "string" ? j.amk : "!");
  } catch {
    return syncFail("pairing_failed", "malformed grant AMK");
  }
  if (amk.length !== 32) syncFail("pairing_failed", "malformed grant AMK");
  let keyset: AccountKeyset;
  try {
    keyset = unwrapKeyset(amk, account.bundle, uuidToBytes(account.account_id));
  } catch (err) {
    amk.fill(0);
    if (err instanceof LisoCryptoError) syncFail("pairing_failed", `grant keyset: ${err.code}`);
    throw err;
  }
  if (b64(keyset.identityPublicKey) !== account.identity_pubkey) {
    amk.fill(0);
    syncFail("pairing_failed", "grant keyset does not match the account identity key");
  }
  return { accountId: account.account_id, amk, keyset, account };
}

/** The code as typed: every whitespace character removed (SPEC §15.7). */
export function normalizePairingCode(code: string): string {
  return code.replace(/\s+/g, "");
}

/** HMAC-SHA256(key = utf8(code), msg = signingBytes("pairing_code", transcript)). */
export function pairingCodeMac(
  code: string,
  t: { pairing_id: string; eph_pub: string; platform: DevicePlatform },
): Uint8Array {
  return hmacSha256(
    utf8(code),
    signingBytes("pairing_code", {
      pairing_id: t.pairing_id,
      eph_pub: t.eph_pub,
      platform: t.platform,
    }),
  );
}

/**
 * Failed code proofs an approver accepts before it cancels the session on its own (SPEC §15.7).
 * Matches the server's limit, but is enforced locally so a hostile server cannot relay more
 * guesses.
 */
export const PAIRING_MAX_CODE_ATTEMPTS = 3;

/**
 * Constant-time check of a relayed `code_proof` MAC against the expected one. Malformed
 * base64url or a wrong length is a failed attempt, never an exception.
 */
export function verifyPairingProof(macB64: string, expected: Uint8Array): boolean {
  let got: Uint8Array;
  try {
    got = unb64(macB64);
  } catch {
    return false;
  }
  return got.length === expected.length && constantTimeEqual(got, expected);
}

/** A uniformly random 6-digit code. */
export function newPairingCode(): string {
  return String(randomInt(1_000_000)).padStart(6, "0");
}

/** Parses the QR text (JSON `PairingQr`). */
export function parsePairingQr(text: string): PairingQr {
  return PairingQr.parse(JSON.parse(text));
}

class PairingChannel {
  readonly ws: WebSocketLike;
  private readonly queue: PairingServerMessage[] = [];
  private waiters: {
    pred: (m: PairingServerMessage) => boolean;
    resolve: (m: PairingServerMessage) => void;
    reject: (e: unknown) => void;
  }[] = [];
  closed: { code: number; reason: string } | null = null;
  onMessage: ((m: PairingServerMessage) => void) | null = null;

  constructor(factory: WebSocketFactory, url: string) {
    this.ws = factory(url);
    this.ws.addEventListener("message", (e) => {
      let m: PairingServerMessage;
      try {
        const text =
          typeof e.data === "string" ? e.data : new TextDecoder().decode(e.data as ArrayBuffer);
        m = PairingServerMessage.parse(JSON.parse(text));
      } catch {
        return;
      }
      this.onMessage?.(m);
      const w = this.waiters.find((x) => x.pred(m));
      if (w) {
        this.waiters = this.waiters.filter((x) => x !== w);
        w.resolve(m);
      } else {
        this.queue.push(m);
      }
    });
    this.ws.addEventListener("close", (e) => {
      this.closed = { code: e.code, reason: e.reason };
      const err = new LisoSyncError("pairing_failed", `channel closed (${e.code} ${e.reason})`);
      for (const w of this.waiters) w.reject(err);
      this.waiters = [];
    });
  }

  opened(): Promise<void> {
    return new Promise((resolve, reject) => {
      if (this.ws.readyState === 1) return resolve();
      this.ws.addEventListener("open", () => resolve());
      this.ws.addEventListener("error", (e) =>
        reject(new LisoSyncError("pairing_failed", String(e))),
      );
      this.ws.addEventListener("close", (e) =>
        reject(new LisoSyncError("pairing_failed", `closed ${e.code}`)),
      );
    });
  }

  send(m: unknown): void {
    this.ws.send(JSON.stringify(m));
  }

  next(
    pred: (m: PairingServerMessage) => boolean,
    timeoutMs = 130_000,
  ): Promise<PairingServerMessage> {
    const i = this.queue.findIndex(pred);
    if (i >= 0) return Promise.resolve(this.queue.splice(i, 1)[0] as PairingServerMessage);
    if (this.closed) return Promise.reject(new LisoSyncError("pairing_failed", "channel closed"));
    return new Promise((resolve, reject) => {
      const t = setTimeout(() => {
        this.waiters = this.waiters.filter((x) => x.resolve !== res);
        reject(new LisoSyncError("pairing_failed", "timed out"));
      }, timeoutMs);
      const res = (m: PairingServerMessage) => {
        clearTimeout(t);
        resolve(m);
      };
      this.waiters.push({
        pred,
        resolve: res,
        reject: (e) => {
          clearTimeout(t);
          reject(e);
        },
      });
    });
  }

  close(): void {
    try {
      this.ws.close(1000, "done");
    } catch {}
  }
}

const isFailure = (m: PairingServerMessage) => m.type === "closed" || m.type === "error";

function failureOf(m: PairingServerMessage): LisoSyncError {
  if (m.type === "closed") return new LisoSyncError("pairing_failed", `closed: ${m.reason}`);
  if (m.type === "error") return new LisoSyncError("pairing_failed", `${m.code}: ${m.message}`);
  return new LisoSyncError("pairing_failed", m.type);
}

export interface NewDevicePairingEvents extends Record<string, unknown> {
  approverJoined: undefined;
  verdict: { ok: boolean; attemptsLeft: number };
  closed: string;
}

/**
 * The NEW device side: shows `qrText`, waits for the approver, sends the typed code's proof and
 * receives the sealed grant.
 */
export class NewDevicePairing extends Emitter<NewDevicePairingEvents> {
  private grantResolve!: (g: PairingGrantPayload) => void;
  private grantReject!: (e: unknown) => void;
  /** Resolves with the opened grant, rejects when the channel closes first. */
  readonly grant: Promise<PairingGrantPayload>;
  private done = false;

  private constructor(
    private readonly channel: PairingChannel,
    private readonly ephSecret: Uint8Array,
    readonly qr: PairingQr,
    readonly platform: DevicePlatform,
    readonly expiresAt: number,
  ) {
    super();
    this.grant = new Promise((resolve, reject) => {
      this.grantResolve = resolve;
      this.grantReject = reject;
    });
    this.grant.catch(() => undefined);
    channel.onMessage = (m) => this.onMessage(m);
    channel.ws.addEventListener("close", () => {
      if (!this.done) this.grantReject(new LisoSyncError("pairing_failed", "channel closed"));
      this.ephSecret.fill(0);
    });
  }

  /** The text to encode in the QR code. */
  get qrText(): string {
    return canonicalJson(this.qr);
  }

  static async start(opts: {
    api: ApiClient;
    platform: DevicePlatform;
    deviceName?: string;
    webSocket?: WebSocketFactory;
  }): Promise<NewDevicePairing> {
    const ephSecret = randomBytes(32);
    const ephPub = b64(sharingPublicKeyFromSecret(ephSecret));
    const created = await opts.api.createPairing({
      eph_pub: ephPub,
      platform: opts.platform,
      ...(opts.deviceName ? { device_name: opts.deviceName } : {}),
    });
    const channel = new PairingChannel(
      opts.webSocket ?? defaultWebSocketFactory(),
      opts.api.pairingSocketUrl(created.pairing_id),
    );
    await channel.opened();
    channel.send({ type: "hello_new", secret: created.secret });
    const hello = await channel.next((m) => m.type === "hello_ok" || isFailure(m), 10_000);
    if (hello.type !== "hello_ok") {
      channel.close();
      throw failureOf(hello);
    }
    const qr: PairingQr = {
      v: 1,
      pairing_id: created.pairing_id,
      eph_pub: ephPub,
      server_url: opts.api.serverUrl,
    };
    return new NewDevicePairing(channel, ephSecret, qr, opts.platform, created.expires_at);
  }

  private onMessage(m: PairingServerMessage): void {
    switch (m.type) {
      case "approver_joined":
        this.emit("approverJoined", undefined);
        break;
      case "code_verdict":
        this.emit("verdict", { ok: m.ok, attemptsLeft: m.attempts_left });
        break;
      case "grant":
        try {
          const opened = openSealedBox(unb64(m.sealed), unb64(this.qr.eph_pub), this.ephSecret);
          const g = decodePairingGrant(opened);
          opened.fill(0);
          this.done = true;
          this.grantResolve(g);
        } catch (err) {
          this.grantReject(err);
        }
        break;
      case "closed":
        this.emit("closed", m.reason);
        if (!this.done) this.grantReject(failureOf(m));
        break;
      default:
        break;
    }
  }

  /** Sends the proof for the code the user typed (shown on the approving device). */
  submitCode(code: string): void {
    const mac = pairingCodeMac(normalizePairingCode(code), {
      pairing_id: this.qr.pairing_id,
      eph_pub: this.qr.eph_pub,
      platform: this.platform,
    });
    this.channel.send({ type: "code_proof", mac: b64(mac) });
  }

  cancel(): void {
    try {
      this.channel.send({ type: "cancel" });
    } catch {}
    this.channel.close();
  }
}

export interface PeerInfo {
  pairingId: string;
  platform: DevicePlatform;
  deviceName: string | null;
  country: string | null;
  city: string | null;
}

export interface ApproverPairingEvents extends Record<string, unknown> {
  verdict: { ok: boolean; attemptsLeft: number };
  closed: string;
}

/**
 * The APPROVER side (an unlocked, signed-in device). After `start`, show `peer` (platform,
 * server-observed location) with the full-access warning, re-authenticate the user, then show
 * `code` and call `approve(grant)`; it verifies each typed-code proof and only then sends the
 * sealed grant.
 */
export class ApproverPairing extends Emitter<ApproverPairingEvents> {
  /** The 6-digit code to show to the user. */
  readonly code = newPairingCode();

  private constructor(
    private readonly channel: PairingChannel,
    private readonly api: ApiClient,
    readonly qr: PairingQr,
    readonly peer: PeerInfo,
  ) {
    super();
    channel.onMessage = (m) => {
      if (m.type === "code_verdict")
        this.emit("verdict", { ok: m.ok, attemptsLeft: m.attempts_left });
      if (m.type === "closed") this.emit("closed", m.reason);
    };
  }

  static async start(opts: {
    api: ApiClient;
    qr: PairingQr | string;
    webSocket?: WebSocketFactory;
  }): Promise<ApproverPairing> {
    const qr = typeof opts.qr === "string" ? parsePairingQr(opts.qr) : PairingQr.parse(opts.qr);
    const token = await opts.api.accessToken();
    const channel = new PairingChannel(
      opts.webSocket ?? defaultWebSocketFactory(),
      opts.api.pairingSocketUrl(qr.pairing_id),
    );
    await channel.opened();
    channel.send({ type: "hello_approver", token });
    const hello = await channel.next((m) => m.type === "hello_ok" || isFailure(m), 10_000);
    if (hello.type !== "hello_ok") {
      channel.close();
      throw failureOf(hello);
    }
    const info = await channel.next((m) => m.type === "peer_info" || isFailure(m), 10_000);
    if (info.type !== "peer_info") {
      channel.close();
      throw failureOf(info);
    }
    // The server relays; the QR (scanned in person) is the source of truth for the key.
    if (info.eph_pub !== qr.eph_pub || info.pairing_id !== qr.pairing_id) {
      channel.send({ type: "cancel" });
      channel.close();
      throw new LisoSyncError("pairing_mismatch", "server peer info does not match the QR code");
    }
    return new ApproverPairing(channel, opts.api, qr, {
      pairingId: info.pairing_id,
      platform: info.platform,
      deviceName: info.device_name,
      country: info.country,
      city: info.city,
    });
  }

  /**
   * Verifies typed-code proofs and, only when this device's own constant-time check of the MAC
   * over the QR transcript succeeds (SPEC §15.7), seals the grant to the QR's ephemeral key. The
   * server's verdict can only make this stricter: a server `ok` never releases the grant without
   * a local match, and after {@link PAIRING_MAX_CODE_ATTEMPTS} failed proofs the approver cancels
   * the session itself, whatever `attempts_left` the server reports. Resolves when the grant was
   * sent.
   */
  async approve(grant: PairingGrantPayload): Promise<void> {
    const account = grant.account ?? (await this.api.account());
    const expected = pairingCodeMac(this.code, {
      pairing_id: this.qr.pairing_id,
      eph_pub: this.qr.eph_pub,
      platform: this.peer.platform,
    });
    let failures = 0;
    try {
      for (;;) {
        const m = await this.channel.next((x) => x.type === "code_proof" || isFailure(x));
        if (m.type !== "code_proof") throw failureOf(m);
        const ok = verifyPairingProof(m.mac, expected);
        if (!ok) failures += 1;
        this.channel.send({ type: "code_result", ok });
        if (!ok && failures >= PAIRING_MAX_CODE_ATTEMPTS) {
          this.cancel();
          throw new LisoSyncError("pairing_failed", "attempts exhausted");
        }
        const verdict = await this.channel.next((x) => x.type === "code_verdict" || isFailure(x));
        if (verdict.type !== "code_verdict") throw failureOf(verdict);
        if (!ok) {
          // Local mismatch: never release the grant, whatever the server says. A server that
          // reports `ok` for a proof this device rejected is lying; stop.
          if (verdict.ok) {
            this.cancel();
            throw new LisoSyncError("pairing_mismatch", "server accepted a code proof that failed");
          }
          if (verdict.attempts_left <= 0) {
            this.cancel();
            throw new LisoSyncError("pairing_failed", "attempts exhausted");
          }
          continue;
        }
        if (!verdict.ok) {
          // The server disagrees with a correct proof: refuse rather than retry.
          this.cancel();
          throw new LisoSyncError("pairing_failed", "server rejected a verified code");
        }
        const payload = encodePairingGrant({ ...grant, account });
        try {
          this.channel.send({
            type: "grant",
            sealed: b64(sealBox(payload, unb64(this.qr.eph_pub))),
          });
        } finally {
          payload.fill(0);
        }
        await this.channel
          .next((x) => x.type === "closed" || x.type === "error", 10_000)
          .catch(() => undefined);
        this.channel.close();
        return;
      }
    } finally {
      expected.fill(0);
    }
  }

  cancel(): void {
    try {
      this.channel.send({ type: "cancel" });
    } catch {}
    this.channel.close();
  }
}
