import { env, exports } from "cloudflare:workers";
import {
  type AccountBundle,
  type CanonicalValue,
  type DeviceStatement,
  type RegisterResponse,
  type SignaturePurpose,
  signingBytes,
  toB64Url,
} from "@liso/contracts";
import { ml_dsa65 } from "@noble/post-quantum/ml-dsa.js";
import { lisoIdFor, sha256B64 } from "../src/lib/crypto.ts";

export const BASE = "https://sync.test";

export interface KeyPair {
  pub: string;
  priv: CryptoKey;
}

export interface PqKey {
  pub: string;
  sk: Uint8Array;
}

export async function keypair(): Promise<KeyPair> {
  const kp = (await crypto.subtle.generateKey({ name: "Ed25519" }, true, [
    "sign",
    "verify",
  ])) as CryptoKeyPair;
  const raw = new Uint8Array((await crypto.subtle.exportKey("raw", kp.publicKey)) as ArrayBuffer);
  return { pub: toB64Url(raw), priv: kp.privateKey };
}

export function pqKeypair(): PqKey {
  const kp = ml_dsa65.keygen(crypto.getRandomValues(new Uint8Array(32)));
  return { pub: toB64Url(kp.publicKey), sk: kp.secretKey };
}

export async function sign(
  kp: KeyPair,
  purpose: SignaturePurpose,
  statement: CanonicalValue,
): Promise<string> {
  const sig = await crypto.subtle.sign(
    { name: "Ed25519" },
    kp.priv,
    signingBytes(purpose, statement),
  );
  return toB64Url(new Uint8Array(sig));
}

export function pqSign(k: PqKey, purpose: SignaturePurpose, statement: CanonicalValue): string {
  return toB64Url(ml_dsa65.sign(signingBytes(purpose, statement), k.sk));
}

export function b64(n: number, fill = 7): string {
  return toB64Url(new Uint8Array(n).fill(fill));
}

/** A v3 sealed vault key entry (4593 bytes decoded = 6124 base64url chars). */
export function v3SealedKey(fill = 7): string {
  return b64(4593, fill);
}

export function lisoId(): string {
  const A = "ABCDEFGHIJKLMNOPQRSTUVWXYZ234567";
  const bytes = crypto.getRandomValues(new Uint8Array(16));
  return [...bytes].map((b) => A[b % 32]).join("");
}

export async function call(
  path: string,
  init: {
    method?: string;
    body?: unknown;
    token?: string;
    headers?: Record<string, string>;
    raw?: BodyInit;
  } = {},
): Promise<Response> {
  const headers: Record<string, string> = { ...(init.headers ?? {}) };
  if (init.token) headers.Authorization = `Bearer ${init.token}`;
  let body: BodyInit | undefined = init.raw;
  if (init.body !== undefined) {
    headers["Content-Type"] = "application/json";
    body = JSON.stringify(init.body);
  }
  return exports.default.fetch(`${BASE}${path}`, {
    method: init.method ?? (body !== undefined ? "POST" : "GET"),
    headers,
    ...(body !== undefined ? { body } : {}),
  });
}

export async function json<T = any>(
  res: Response | Promise<Response>,
  status?: number,
): Promise<T> {
  const r = await res;
  const text = await r.text();
  if (status !== undefined && r.status !== status) {
    throw new Error(`expected HTTP ${status}, got ${r.status}: ${text}`);
  }
  return JSON.parse(text) as T;
}

export async function challenge(): Promise<string> {
  const r = await json<{ challenge: string }>(call("/v1/auth/challenge", { body: {} }), 200);
  return r.challenge;
}

export function bundle(kid = "v1"): AccountBundle {
  const wrapped = { v: 1, alg: "xchacha20poly1305-ietf", kid, nonce: b64(24, 1), ct: b64(48, 2) };
  return {
    format: 1,
    slots: [{ type: "recovery", wrapped_amk: wrapped }],
    wrapped_keyset: { ...wrapped, kid: "keyset" },
  };
}

export interface TestDevice {
  deviceId: string;
  key: KeyPair;
  pqKey: PqKey;
  token: string;
}

export interface TestAccount {
  accountId: string;
  lisoId: string;
  identity: KeyPair;
  pqIdentity: PqKey;
  recovery: KeyPair;
  pqRecovery: PqKey;
  pqSharingPub: string;
  keyBindingSig: string;
  pqKeyBindingSig: string;
  device: TestDevice;
  register: RegisterResponse;
}

export async function deviceEnrollment(
  accountId: string,
  identity: KeyPair,
  pqIdentity: PqKey,
  platform: DeviceStatement["platform"] = "macos",
) {
  const key = await keypair();
  const pqKey = pqKeypair();
  const statement: DeviceStatement = {
    account_id: accountId,
    device_id: crypto.randomUUID(),
    device_pubkey: key.pub,
    pq_device_pubkey: pqKey.pub,
    platform,
    created_at: Date.now(),
    name: `test ${platform}`,
  };
  return {
    key,
    pqKey,
    statement,
    request: {
      statement,
      identity_signature: await sign(identity, "device_enroll", statement as never),
      device_signature: await sign(key, "device_possession", statement as never),
      pq_identity_signature: pqSign(pqIdentity, "device_enroll", statement as never),
      pq_device_signature: pqSign(pqKey, "device_possession", statement as never),
    },
  };
}

export async function registerBody(opts: { setupCode?: string; inviteCode?: string } = {}) {
  const accountId = crypto.randomUUID();
  const identity = await keypair();
  const pqIdentity = pqKeypair();
  const recovery = await keypair();
  const pqRecovery = pqKeypair();
  const pqSharingPub = b64(1216, 1 + Math.floor(Math.random() * 200));
  const id = (await lisoIdFor(identity.pub, pqIdentity.pub)) as string;
  const ch = await challenge();
  const enrollment = await deviceEnrollment(accountId, identity, pqIdentity);
  const binding = {
    v: 2,
    account_id: accountId,
    identity_pubkey: identity.pub,
    pq_sharing_pubkey: pqSharingPub,
    pq_identity_pubkey: pqIdentity.pub,
  };
  const keyBindingSig = await sign(identity, "key_binding", binding);
  const pqKeyBindingSig = pqSign(pqIdentity, "key_binding_pq", binding);
  const statement = {
    challenge: ch,
    account_id: accountId,
    liso_id: id,
    identity_pubkey: identity.pub,
    recovery_auth_pubkey: recovery.pub,
    pq_sharing_pubkey: pqSharingPub,
    pq_identity_pubkey: pqIdentity.pub,
    pq_recovery_auth_pubkey: pqRecovery.pub,
    key_binding_sig: keyBindingSig,
    pq_key_binding_sig: pqKeyBindingSig,
  };
  const body = {
    account_id: accountId,
    liso_id: id,
    identity_pubkey: identity.pub,
    recovery_auth_pubkey: recovery.pub,
    pq_sharing_pubkey: pqSharingPub,
    pq_identity_pubkey: pqIdentity.pub,
    pq_recovery_auth_pubkey: pqRecovery.pub,
    key_binding_sig: keyBindingSig,
    pq_key_binding_sig: pqKeyBindingSig,
    bundle: bundle(),
    challenge: ch,
    recovery_signature: await sign(recovery, "register", statement),
    pq_recovery_signature: pqSign(pqRecovery, "register", statement),
    device: enrollment.request,
    ...(opts.setupCode ? { setup_code: opts.setupCode } : {}),
    ...(opts.inviteCode ? { invite_code: opts.inviteCode } : {}),
  };
  return {
    body,
    accountId,
    identity,
    pqIdentity,
    recovery,
    pqRecovery,
    pqSharingPub,
    keyBindingSig,
    pqKeyBindingSig,
    lisoId: id,
    enrollment,
  };
}

/** Inserts a usable registration invite directly (bypasses the admin flow for general tests). */
export async function seedInviteCode(): Promise<string> {
  const code = `TEST-${crypto.randomUUID()}`;
  await env.DB.prepare(
    "INSERT INTO registration_invites (code_hash, created_by, created_at, expires_at) VALUES (?, 'seed', ?, ?)",
  )
    .bind(await sha256B64(code), Date.now(), Date.now() + 3_600_000)
    .run();
  return code;
}

/** Registers an account: the first one uses the setup code, later ones a seeded invite code. */
export async function newAccount(): Promise<TestAccount> {
  const admin = await env.DB.prepare(
    "SELECT value FROM server_state WHERE key = 'admin_account_id'",
  ).first();
  const opts = admin
    ? { inviteCode: await seedInviteCode() }
    : { setupCode: env.SETUP_CODE as string };
  const r = await registerBody(opts);
  const register = await json<RegisterResponse>(call("/v1/accounts", { body: r.body }), 201);
  return {
    accountId: r.accountId,
    lisoId: r.lisoId,
    identity: r.identity,
    pqIdentity: r.pqIdentity,
    recovery: r.recovery,
    pqRecovery: r.pqRecovery,
    pqSharingPub: r.pqSharingPub,
    keyBindingSig: r.keyBindingSig,
    pqKeyBindingSig: r.pqKeyBindingSig,
    device: {
      deviceId: r.enrollment.statement.device_id,
      key: r.enrollment.key,
      pqKey: r.enrollment.pqKey,
      token: register.session.access_token,
    },
    register,
  };
}

/** Enrolls an extra device for `acc` (as after recovery login or pairing). */
export async function addDevice(
  acc: TestAccount,
  platform: DeviceStatement["platform"] = "ios",
): Promise<TestDevice> {
  const e = await deviceEnrollment(acc.accountId, acc.identity, acc.pqIdentity, platform);
  const res = await json<{ session: { access_token: string } }>(
    call("/v1/devices/enroll", { body: e.request }),
    201,
  );
  return {
    deviceId: e.statement.device_id,
    key: e.key,
    pqKey: e.pqKey,
    token: res.session.access_token,
  };
}

export async function createVault(
  acc: TestAccount,
  token = acc.device.token,
  kind: "personal" | "shared" = "shared",
) {
  const vaultId = crypto.randomUUID();
  await json(
    call("/v1/vaults", {
      token,
      body: {
        vault_id: vaultId,
        kind,
        sealed_vault_keys: { "1": kind === "shared" ? v3SealedKey() : b64(80) },
      },
    }),
    201,
  );
  return vaultId;
}

export function mutation(
  recordId: string,
  expectedRev: number,
  opts: { epoch?: number; ct?: string; del?: boolean; fileIds?: string[] } = {},
) {
  return {
    mutation_id: crypto.randomUUID(),
    record_id: recordId,
    record_type: "login",
    expected_rev: expectedRev,
    key_epoch: opts.epoch ?? 1,
    ...(opts.del ? { delete: true } : { ciphertext: opts.ct ?? b64(64, expectedRev + 1) }),
    ...(opts.fileIds ? { file_ids: opts.fileIds } : {}),
  };
}

export async function invite(
  owner: TestAccount,
  vaultId: string,
  invitee: TestAccount,
  role = "editor",
  epochKeys: Record<string, string> = { "1": v3SealedKey(3) },
) {
  const created_at = Date.now();
  const statement = {
    vault_id: vaultId,
    inviter_account_id: owner.accountId,
    invitee_account_id: invitee.accountId,
    role,
    sealed_vault_keys: epochKeys,
    created_at,
  };
  return call(`/v1/vaults/${vaultId}/invites`, {
    token: owner.device.token,
    body: {
      invitee_account_id: invitee.accountId,
      role,
      sealed_vault_keys: epochKeys,
      created_at,
      invite_sig: await sign(owner.identity, "vault_invite", statement),
      pq_invite_sig: pqSign(owner.pqIdentity, "vault_invite", statement),
    },
  });
}

// --- WebSockets --------------------------------------------------------------------------------

export interface TestSocket {
  ws: WebSocket;
  messages: any[];
  closed: Promise<{ code: number; reason: string }>;
  next(pred: (m: any) => boolean, timeoutMs?: number): Promise<any>;
  send(msg: unknown): void;
}

export async function openSocket(path: string): Promise<TestSocket> {
  const res = await exports.default.fetch(`${BASE}${path}`, { headers: { Upgrade: "websocket" } });
  if (res.status !== 101 || !res.webSocket)
    throw new Error(`upgrade failed: ${res.status} ${await res.text()}`);
  const ws = res.webSocket;
  ws.accept();
  const messages: any[] = [];
  const waiters: { pred: (m: any) => boolean; resolve: (m: any) => void }[] = [];
  let seen = 0;
  ws.addEventListener("message", (e: MessageEvent) => {
    const m = JSON.parse(e.data as string);
    messages.push(m);
    for (const w of [...waiters]) {
      if (w.pred(m)) {
        waiters.splice(waiters.indexOf(w), 1);
        w.resolve(m);
      }
    }
  });
  const closed = new Promise<{ code: number; reason: string }>((resolve) =>
    ws.addEventListener("close", (e: CloseEvent) => resolve({ code: e.code, reason: e.reason })),
  );
  return {
    ws,
    messages,
    closed,
    send: (msg) => ws.send(JSON.stringify(msg)),
    next(pred, timeoutMs = 3000) {
      const found = messages.slice(seen).find(pred);
      if (found) {
        seen = messages.indexOf(found) + 1;
        return Promise.resolve(found);
      }
      return new Promise((resolve, reject) => {
        const t = setTimeout(
          () => reject(new Error(`timed out; got ${JSON.stringify(messages)}`)),
          timeoutMs,
        );
        waiters.push({
          pred,
          resolve: (m) => {
            clearTimeout(t);
            seen = messages.indexOf(m) + 1;
            resolve(m);
          },
        });
      });
    },
  };
}

export async function accountSocket(
  acc: TestAccount,
  dev: TestDevice = acc.device,
): Promise<TestSocket> {
  const s = await openSocket(`/v1/ws?account_id=${acc.accountId}&device_id=${dev.deviceId}`);
  s.send({ type: "auth", token: dev.token });
  await s.next((m) => m.type === "auth_ok");
  return s;
}

export function withTimeout<T>(p: Promise<T>, ms = 3000): Promise<T> {
  return Promise.race([
    p,
    new Promise<T>((_, rej) => setTimeout(() => rej(new Error("timeout")), ms)),
  ]);
}
