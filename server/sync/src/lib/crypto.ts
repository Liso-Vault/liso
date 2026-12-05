import type { CanonicalValue } from "@liso/contracts";
import { fromB64Url, LIMITS, type SignaturePurpose, signingBytes, toB64Url } from "@liso/contracts";
import { ml_dsa65 } from "@noble/post-quantum/ml-dsa.js";
import { ApiError, fail } from "./errors.ts";

const enc = new TextEncoder();

export function randomBytes(n: number): Uint8Array {
  return crypto.getRandomValues(new Uint8Array(n));
}

export function randomB64(n: number): string {
  return toB64Url(randomBytes(n));
}

export async function sha256(data: Uint8Array | string): Promise<Uint8Array> {
  const bytes = typeof data === "string" ? enc.encode(data) : data;
  return new Uint8Array(await crypto.subtle.digest("SHA-256", bytes));
}

export async function sha256B64(data: Uint8Array | string): Promise<string> {
  return toB64Url(await sha256(data));
}

/** crypto-spec §0.4 canonical tuple: each element as u32 BE length then bytes. */
function tuple(...parts: (Uint8Array | string)[]): Uint8Array {
  const bytes = parts.map((p) => (typeof p === "string" ? enc.encode(p) : p));
  const out = new Uint8Array(bytes.reduce((n, b) => n + 4 + b.length, 0));
  const view = new DataView(out.buffer);
  let o = 0;
  for (const b of bytes) {
    view.setUint32(o, b.length);
    out.set(b, o + 4);
    o += 4 + b.length;
  }
  return out;
}

const B32 = "ABCDEFGHIJKLMNOPQRSTUVWXYZ234567";

/**
 * Liso ID on the wire (crypto-spec §9.2, §15.6): base32 of the first 10 bytes of
 * SHA-256(T("liso/v3/liso-id", identity_pk, pq_identity_pk)), 16 characters without dashes.
 * Null when a key is malformed.
 */
export async function lisoIdFor(
  identityPubB64: string,
  pqIdentityPubB64: string,
): Promise<string | null> {
  let ed: Uint8Array;
  let pq: Uint8Array;
  try {
    ed = fromB64Url(identityPubB64);
    pq = fromB64Url(pqIdentityPubB64);
  } catch {
    return null;
  }
  if (ed.length !== 32 || pq.length !== 1952) return null;
  const h = (await sha256(tuple("liso/v3/liso-id", ed, pq))).subarray(0, 10);
  let bits = 0;
  let value = 0;
  let out = "";
  for (const b of h) {
    value = (value << 8) | b;
    bits += 8;
    while (bits >= 5) {
      out += B32[(value >>> (bits - 5)) & 31];
      bits -= 5;
    }
  }
  return out;
}

/** Constant-time byte comparison. */
export function timingSafeEqual(a: Uint8Array, b: Uint8Array): boolean {
  if (a.length !== b.length) return false;
  let diff = 0;
  for (let i = 0; i < a.length; i++) diff |= (a[i] as number) ^ (b[i] as number);
  return diff === 0;
}

export function timingSafeEqualStr(a: string, b: string): boolean {
  return timingSafeEqual(enc.encode(a), enc.encode(b));
}

/** Verifies an Ed25519 signature over the canonical signing bytes of `statement`. */
export async function verifyStatement(
  publicKeyB64: string,
  signatureB64: string,
  purpose: SignaturePurpose,
  statement: CanonicalValue,
): Promise<boolean> {
  try {
    const pub = fromB64Url(publicKeyB64);
    const sig = fromB64Url(signatureB64);
    if (pub.length !== 32 || sig.length !== 64) return false;
    const key = await crypto.subtle.importKey("raw", pub, { name: "Ed25519" }, false, ["verify"]);
    return await crypto.subtle.verify(
      { name: "Ed25519" },
      key,
      sig,
      signingBytes(purpose, statement),
    );
  } catch {
    return false;
  }
}

export async function requireStatement(
  publicKeyB64: string,
  signatureB64: string,
  purpose: SignaturePurpose,
  statement: CanonicalValue,
  what = "signature",
): Promise<void> {
  if (!(await verifyStatement(publicKeyB64, signatureB64, purpose, statement))) {
    fail("invalid_signature", `${what} does not verify`);
  }
}

const MLDSA65_PUBLIC_KEY_BYTES = 1952;
const MLDSA65_SIGNATURE_BYTES = 3309;

/**
 * WebCrypto "Modern Algorithms" surface (workerd `webcrypto_modern_algorithms`): ML-DSA keys use
 * the `raw-public` format, which the standard lib typings don't know yet.
 */
type ModernSubtle = {
  importKey(
    format: "raw-public",
    keyData: Uint8Array,
    algorithm: { name: "ML-DSA-65" },
    extractable: boolean,
    usages: ["verify"],
  ): Promise<CryptoKey>;
  verify(
    algorithm: { name: "ML-DSA-65" },
    key: CryptoKey,
    signature: Uint8Array,
    data: Uint8Array,
  ): Promise<boolean>;
};

/**
 * Verifies a pure FIPS 204 ML-DSA-65 signature (empty context) over the canonical signing bytes
 * of `statement`. Uses workerd's native BoringSSL implementation and falls back to
 * `@noble/post-quantum` only when the runtime lacks ML-DSA (`NotSupportedError`, e.g. the
 * compatibility flag is off). Never throws.
 */
export async function verifyMlDsa65Statement(
  publicKeyB64: string,
  signatureB64: string,
  purpose: SignaturePurpose,
  statement: CanonicalValue,
): Promise<boolean> {
  let pub: Uint8Array;
  let sig: Uint8Array;
  let msg: Uint8Array;
  try {
    pub = fromB64Url(publicKeyB64);
    sig = fromB64Url(signatureB64);
    if (pub.length !== MLDSA65_PUBLIC_KEY_BYTES || sig.length !== MLDSA65_SIGNATURE_BYTES) {
      return false;
    }
    msg = signingBytes(purpose, statement);
  } catch {
    return false;
  }
  const subtle = crypto.subtle as unknown as ModernSubtle;
  try {
    const key = await subtle.importKey("raw-public", pub, { name: "ML-DSA-65" }, false, ["verify"]);
    return await subtle.verify({ name: "ML-DSA-65" }, key, sig, msg);
  } catch (err) {
    if (!(err instanceof DOMException && err.name === "NotSupportedError")) return false;
  }
  try {
    return ml_dsa65.verify(sig, msg, pub);
  } catch {
    return false;
  }
}

/**
 * Verifies a hybrid Ed25519 + ML-DSA-65 statement (SPEC §10.3). Both signatures are always
 * required and must verify.
 */
export async function requireHybridStatement(opts: {
  edPub: string;
  edSig: string;
  pqPub: string;
  pqSig: string;
  purpose: SignaturePurpose;
  statement: CanonicalValue;
  what?: string | undefined;
}): Promise<void> {
  const what = opts.what ?? "signature";
  await requireStatement(opts.edPub, opts.edSig, opts.purpose, opts.statement, what);
  if (!opts.pqPub || !opts.pqSig) {
    fail("invalid_signature", `${what} is missing its post-quantum signature`);
  }
  if (!(await verifyMlDsa65Statement(opts.pqPub, opts.pqSig, opts.purpose, opts.statement))) {
    fail("invalid_signature", `post-quantum ${what} does not verify`);
  }
}

// ---------------------------------------------------------------------------------------------
// Server-keyed MACs: access tokens and stateless challenges
// ---------------------------------------------------------------------------------------------

const keyCache = new Map<string, Promise<CryptoKey>>();

async function hmacKey(secret: string, label: string): Promise<CryptoKey> {
  const cacheKey = `${label}\u0000${secret}`;
  let p = keyCache.get(cacheKey);
  if (!p) {
    p = (async () => {
      const root = await crypto.subtle.importKey(
        "raw",
        enc.encode(secret),
        { name: "HMAC", hash: "SHA-256" },
        false,
        ["sign"],
      );
      const derived = new Uint8Array(await crypto.subtle.sign("HMAC", root, enc.encode(label)));
      return crypto.subtle.importKey("raw", derived, { name: "HMAC", hash: "SHA-256" }, false, [
        "sign",
        "verify",
      ]);
    })();
    keyCache.set(cacheKey, p);
  }
  return p;
}

async function mac(secret: string, label: string, data: Uint8Array): Promise<Uint8Array> {
  return new Uint8Array(await crypto.subtle.sign("HMAC", await hmacKey(secret, label), data));
}

export function requireSecret(secret: string | undefined): string {
  if (!secret || secret.length < 32) {
    throw new ApiError("server_misconfigured", "TOKEN_SECRET is missing or shorter than 32 chars");
  }
  return secret;
}

export interface TokenClaims {
  /** account_id */
  a: string;
  /** device_id */
  d: string;
  iat: number;
  exp: number;
  k: "access";
  /** Set when the account moved to another server: writes are refused. */
  m?: 1;
}

/** `v1.<payload>.<mac>`: a 5-minute HMAC-SHA256 access token carrying account and device. */
export async function issueAccessToken(
  secret: string,
  accountId: string,
  deviceId: string,
  nowMs: number,
  moved = false,
): Promise<{ token: string; expiresAt: number }> {
  const exp = nowMs + LIMITS.accessTokenSeconds * 1000;
  const claims: TokenClaims = { a: accountId, d: deviceId, iat: nowMs, exp, k: "access" };
  if (moved) claims.m = 1;
  const payload = toB64Url(enc.encode(JSON.stringify(claims)));
  const sig = toB64Url(
    await mac(secret, "liso/v2/server/access-token", enc.encode(`v1.${payload}`)),
  );
  return { token: `v1.${payload}.${sig}`, expiresAt: exp };
}

export async function verifyAccessToken(
  secret: string,
  token: string,
  nowMs: number,
): Promise<TokenClaims> {
  const parts = token.split(".");
  if (parts.length !== 3 || parts[0] !== "v1") fail("unauthorized", "malformed token");
  const [, payload, sig] = parts as [string, string, string];
  let expected: Uint8Array;
  let given: Uint8Array;
  try {
    expected = await mac(secret, "liso/v2/server/access-token", enc.encode(`v1.${payload}`));
    given = fromB64Url(sig);
  } catch {
    fail("unauthorized", "malformed token");
  }
  if (!timingSafeEqual(expected, given)) fail("unauthorized", "bad token signature");
  let claims: TokenClaims;
  try {
    claims = JSON.parse(new TextDecoder().decode(fromB64Url(payload))) as TokenClaims;
  } catch {
    fail("unauthorized", "malformed token");
  }
  if (claims.k !== "access" || typeof claims.a !== "string" || typeof claims.d !== "string") {
    fail("unauthorized", "malformed token");
  }
  if (claims.exp <= nowMs) fail("token_expired", "access token expired");
  return claims;
}

/**
 * Stateless challenge: `nonce(24) || exp_ms(u64 BE) || mac(32)`. Single use is enforced by the
 * Durable Object that consumes it (it records the nonce until expiry).
 */
export async function issueChallenge(
  secret: string,
  nowMs: number,
): Promise<{ challenge: string; expiresAt: number }> {
  const expiresAt = nowMs + LIMITS.challengeSeconds * 1000;
  const body = new Uint8Array(32);
  body.set(randomBytes(24), 0);
  new DataView(body.buffer).setBigUint64(24, BigInt(expiresAt));
  const tag = await mac(secret, "liso/v2/server/challenge", body);
  const out = new Uint8Array(64);
  out.set(body, 0);
  out.set(tag, 32);
  return { challenge: toB64Url(out), expiresAt };
}

export interface CheckedChallenge {
  nonce: string;
  expiresAt: number;
}

export async function checkChallenge(
  secret: string,
  challenge: string,
  nowMs: number,
): Promise<CheckedChallenge> {
  let raw: Uint8Array;
  try {
    raw = fromB64Url(challenge);
  } catch {
    fail("challenge_invalid", "malformed challenge");
  }
  if (raw.length !== 64) fail("challenge_invalid", "malformed challenge");
  const body = raw.slice(0, 32);
  const tag = raw.slice(32);
  const expected = await mac(secret, "liso/v2/server/challenge", body);
  if (!timingSafeEqual(expected, tag))
    fail("challenge_invalid", "challenge not issued by this server");
  const expiresAt = Number(new DataView(body.buffer).getBigUint64(24));
  if (expiresAt <= nowMs) fail("challenge_invalid", "challenge expired");
  return { nonce: toB64Url(body.slice(0, 24)), expiresAt };
}
