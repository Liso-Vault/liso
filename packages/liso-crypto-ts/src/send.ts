import { AEAD_KEY_BYTES, AEAD_NONCE_BYTES, aeadDecrypt, aeadEncrypt } from "./aead.js";
import {
  ARGON2_MIN_MEM_KIB,
  DEFAULT_ARGON2_ITERATIONS,
  DEFAULT_ARGON2_MEM_KIB,
  deriveArgon2idKey,
  type KdfParams,
  validateKdfParams,
} from "./argon2.js";
import {
  concatBytes,
  fromBase64Url,
  fromUtf8,
  requireLength,
  toBase64Url,
  utf8,
} from "./encoding.js";
import { fail } from "./errors.js";
import { hkdfSha256 } from "./hash.js";
import { randomBytes, wipe } from "./sodium.js";

export const SEND_V1_AAD = utf8("liso.send.v1");
export const SEND_V1_HKDF_INFO = "liso.send.v1";
export const SEND_MAX_OPEN_ARGON2_MEM_KIB = 262144; // 256 MiB DoS cap on untrusted Send envelopes
export const SEND_MAX_OPEN_ARGON2_ITERATIONS = 10;

export interface SendPayload {
  title: string;
  text: string;
  notes?: string;
  createdAt: number;
}

export interface SealSendOptions {
  password?: string;
  memKib?: number;
  iterations?: number;
  /** Deterministic 32-byte link key for test vectors only; omit in production. */
  linkKey?: Uint8Array;
  /** Deterministic 24-byte nonce for test vectors only; omit in production. */
  nonce?: Uint8Array;
  /** Deterministic 16-byte Argon2id salt for test vectors only; omit in production. */
  salt?: Uint8Array;
}

export interface SealedSend {
  ciphertext: string;
  keyB64Url: string;
}

export interface OpenSendOptions {
  password?: string;
}

/**
 * Seals [payload] offline into `{ ciphertext, keyB64Url }` using libsodium XChaCha20-Poly1305
 * (SPEC §16, `liso.send.v1`).
 */
export function sealSendPayload(payload: SendPayload, opts: SealSendOptions = {}): SealedSend {
  if (opts.linkKey !== undefined) requireLength(opts.linkKey, AEAD_KEY_BYTES, "linkKey");
  if (opts.nonce !== undefined) requireLength(opts.nonce, AEAD_NONCE_BYTES, "nonce");
  if (opts.salt !== undefined) requireLength(opts.salt, 16, "salt");

  const linkKey =
    opts.linkKey !== undefined ? Uint8Array.from(opts.linkKey) : randomBytes(AEAD_KEY_BYTES);
  const nonce = opts.nonce !== undefined ? opts.nonce : randomBytes(AEAD_NONCE_BYTES);

  let pwKey: Uint8Array | undefined;
  let ikm: Uint8Array | undefined;
  let encKey: Uint8Array | undefined;
  let plaintext: Uint8Array | undefined;

  try {
    const payloadObj: Record<string, unknown> = {
      v: 1,
      title: payload.title,
      text: payload.text,
    };
    if (payload.notes !== undefined && payload.notes.length > 0) {
      payloadObj.notes = payload.notes;
    }
    payloadObj.created_at = payload.createdAt;
    plaintext = utf8(JSON.stringify(payloadObj));

    const hasPw = opts.password !== undefined && opts.password.length > 0;
    if (hasPw) {
      const params: KdfParams = {
        alg: "argon2id13",
        memKib: opts.memKib ?? DEFAULT_ARGON2_MEM_KIB,
        iterations: opts.iterations ?? DEFAULT_ARGON2_ITERATIONS,
        parallelism: 1,
        salt: opts.salt !== undefined ? opts.salt : randomBytes(16),
      };
      validateKdfParams(params);
      pwKey = deriveArgon2idKey(opts.password as string, params);
      ikm = concatBytes(linkKey, pwKey);
      encKey = hkdfSha256(ikm, SEND_V1_HKDF_INFO, 32);
      const ct = aeadEncrypt(encKey, nonce, plaintext, SEND_V1_AAD);
      const envelope = {
        v: 1,
        pw: true,
        salt: toBase64Url(params.salt),
        m: params.memKib,
        t: params.iterations,
        p: params.parallelism,
        n: toBase64Url(nonce),
        ct: toBase64Url(ct),
      };
      return {
        ciphertext: toBase64Url(utf8(JSON.stringify(envelope))),
        keyB64Url: toBase64Url(linkKey),
      };
    }

    const ct = aeadEncrypt(linkKey, nonce, plaintext, SEND_V1_AAD);
    const envelope = {
      v: 1,
      pw: false,
      n: toBase64Url(nonce),
      ct: toBase64Url(ct),
    };
    return {
      ciphertext: toBase64Url(utf8(JSON.stringify(envelope))),
      keyB64Url: toBase64Url(linkKey),
    };
  } finally {
    wipe(linkKey);
    if (pwKey) wipe(pwKey);
    if (ikm) wipe(ikm);
    if (encKey) wipe(encKey);
    if (plaintext) wipe(plaintext);
  }
}

/**
 * Decrypts a Liso Send v1 [ciphertext] envelope using [keyB64Url] (from `#k=...`)
 * and optional recipient password (SPEC §16).
 */
export function openSendPayload(
  ciphertext: string,
  keyB64Url: string,
  opts: OpenSendOptions = {},
): SendPayload {
  const linkKey = fromBase64Url(keyB64Url.trim());
  let pwKey: Uint8Array | undefined;
  let ikm: Uint8Array | undefined;
  let encKey: Uint8Array | undefined;
  let pt: Uint8Array | undefined;

  try {
    if (linkKey.length !== AEAD_KEY_BYTES) {
      fail("invalid_argument", "invalid send key");
    }

    const rawBytes = fromBase64Url(ciphertext.trim());
    const rawJson = fromUtf8(rawBytes);
    let parsedEnv: unknown;
    try {
      parsedEnv = JSON.parse(rawJson);
    } catch {
      fail("malformed", "malformed send envelope");
    }
    if (typeof parsedEnv !== "object" || parsedEnv === null || Array.isArray(parsedEnv)) {
      fail("malformed", "malformed send envelope");
    }
    const env = parsedEnv as Record<string, unknown>;

    if (env.v !== 1) {
      fail("unsupported", "unsupported send version");
    }
    if (typeof env.n !== "string" || typeof env.ct !== "string") {
      fail("malformed", "malformed send envelope");
    }

    const nonce = fromBase64Url(env.n);
    if (nonce.length !== AEAD_NONCE_BYTES) {
      fail("malformed", "invalid send nonce");
    }
    const ct = fromBase64Url(env.ct);

    let keyToUse: Uint8Array = linkKey;
    if (env.pw === true) {
      const password = opts.password;
      if (password === undefined || password.length === 0) {
        fail("invalid_argument", "password required to open this send");
      }
      const saltStr = env.salt;
      const mVal = env.m;
      const tVal = env.t;
      const pVal = env.p;
      if (typeof saltStr !== "string" || typeof mVal !== "number" || typeof tVal !== "number") {
        fail("malformed", "malformed send KDF parameters");
      }
      const memKib = Math.trunc(mVal);
      const iterations = Math.trunc(tVal);
      const parallelism = typeof pVal === "number" ? Math.trunc(pVal) : 1;
      if (
        !Number.isInteger(mVal) ||
        !Number.isInteger(tVal) ||
        (pVal !== undefined && !Number.isInteger(pVal))
      ) {
        fail("malformed", "malformed send KDF parameters");
      }
      if (
        memKib < ARGON2_MIN_MEM_KIB ||
        memKib > SEND_MAX_OPEN_ARGON2_MEM_KIB ||
        iterations < 1 ||
        iterations > SEND_MAX_OPEN_ARGON2_ITERATIONS ||
        parallelism !== 1
      ) {
        fail("unsupported", "unsupported send KDF parameters");
      }
      const salt = fromBase64Url(saltStr);
      if (salt.length !== 16) {
        fail("malformed", "invalid send salt");
      }
      const params: KdfParams = {
        alg: "argon2id13",
        memKib,
        iterations,
        parallelism,
        salt,
      };
      pwKey = deriveArgon2idKey(password, params);
      ikm = concatBytes(linkKey, pwKey);
      encKey = hkdfSha256(ikm, SEND_V1_HKDF_INFO, 32);
      keyToUse = encKey;
    }

    pt = aeadDecrypt(keyToUse, nonce, ct, SEND_V1_AAD);
    const ptText = fromUtf8(pt);
    let decoded: unknown;
    try {
      decoded = JSON.parse(ptText);
    } catch {
      fail("malformed", "malformed send payload");
    }
    if (typeof decoded !== "object" || decoded === null || Array.isArray(decoded)) {
      fail("malformed", "malformed send payload");
    }
    const obj = decoded as Record<string, unknown>;
    const title = typeof obj.title === "string" ? obj.title : "";
    const text = typeof obj.text === "string" ? obj.text : "";
    const notes = typeof obj.notes === "string" ? obj.notes : undefined;
    const createdAt = typeof obj.created_at === "number" ? Math.trunc(obj.created_at) : 0;
    return notes !== undefined ? { title, text, notes, createdAt } : { title, text, createdAt };
  } finally {
    wipe(linkKey);
    if (pwKey) wipe(pwKey);
    if (ikm) wipe(ikm);
    if (encKey) wipe(encKey);
    if (pt) wipe(pt);
  }
}
