import type { CanonicalValue } from "@liso/contracts";
import { fromB64Url, LIMITS, type SignaturePurpose, signingBytes, toB64Url } from "@liso/contracts";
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
}

/** `v1.<payload>.<mac>`: a 5-minute HMAC-SHA256 access token carrying account and device. */
export async function issueAccessToken(
  secret: string,
  accountId: string,
  deviceId: string,
  nowMs: number,
): Promise<{ token: string; expiresAt: number }> {
  const exp = nowMs + LIMITS.accessTokenSeconds * 1000;
  const claims: TokenClaims = { a: accountId, d: deviceId, iat: nowMs, exp, k: "access" };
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
