import { encodeTuple, requireLength, u64 } from "./encoding.js";
import { fail } from "./errors.js";
import { randomBytes, sodium } from "./sodium.js";

export interface SigningKeyPair {
  /** 32-byte Ed25519 seed. */
  seed: Uint8Array;
  /** 32-byte Ed25519 public key. */
  publicKey: Uint8Array;
  /** 64-byte libsodium secret key (seed ‖ public key). */
  secretKey: Uint8Array;
}

export function signingKeyPairFromSeed(seed: Uint8Array): SigningKeyPair {
  requireLength(seed, 32, "seed");
  const kp = sodium().crypto_sign_seed_keypair(seed);
  return { seed: Uint8Array.from(seed), publicKey: kp.publicKey, secretKey: kp.privateKey };
}

export function generateSigningKeyPair(): SigningKeyPair {
  return signingKeyPairFromSeed(randomBytes(32));
}

export function signDetached(message: Uint8Array, secretKey: Uint8Array): Uint8Array {
  requireLength(secretKey, 64, "secretKey");
  return sodium().crypto_sign_detached(message, secretKey);
}

export function verifyDetached(
  signature: Uint8Array,
  message: Uint8Array,
  publicKey: Uint8Array,
): boolean {
  if (signature.length !== 64 || publicKey.length !== 32) return false;
  try {
    return sodium().crypto_sign_verify_detached(signature, message, publicKey);
  } catch {
    return false;
  }
}

// ---------------------------------------------------------------- device enrollment

export const PLATFORMS = [
  "ios",
  "android",
  "macos",
  "windows",
  "linux",
  "web",
  "extension",
  "cli",
] as const;
export type Platform = (typeof PLATFORMS)[number];

export interface EnrollmentStatement {
  accountId: Uint8Array;
  deviceId: Uint8Array;
  devicePublicKey: Uint8Array;
  platform: Platform;
  /** Unix time in milliseconds. */
  createdAtMs: number | bigint;
}

export function enrollmentStatementBytes(s: EnrollmentStatement): Uint8Array {
  requireLength(s.accountId, 16, "accountId");
  requireLength(s.deviceId, 16, "deviceId");
  requireLength(s.devicePublicKey, 32, "devicePublicKey");
  if (!PLATFORMS.includes(s.platform)) fail("invalid_argument", "unknown platform");
  return encodeTuple([
    "liso/v2/device-enrollment",
    s.accountId,
    s.deviceId,
    s.devicePublicKey,
    s.platform,
    u64(s.createdAtMs),
  ]);
}

export function signEnrollment(s: EnrollmentStatement, identitySecretKey: Uint8Array): Uint8Array {
  return signDetached(enrollmentStatementBytes(s), identitySecretKey);
}

export function verifyEnrollment(
  s: EnrollmentStatement,
  signature: Uint8Array,
  identityPublicKey: Uint8Array,
): boolean {
  return verifyDetached(signature, enrollmentStatementBytes(s), identityPublicKey);
}

// ---------------------------------------------------------------- auth challenge

export type ChallengePurpose = "device-session" | "recovery-login";

export interface AuthChallenge {
  purpose: ChallengePurpose;
  /** Lowercase origin, e.g. "https://sync.example.com" (no trailing slash). */
  serverOrigin: string;
  /** device_id for "device-session", account_id for "recovery-login" (16 bytes). */
  subjectId: Uint8Array;
  /** 32 random bytes issued by the server. */
  challenge: Uint8Array;
  /** Unix time in milliseconds after which the server rejects the response. */
  expiresAtMs: number | bigint;
}

export function challengeBytes(c: AuthChallenge): Uint8Array {
  if (c.purpose !== "device-session" && c.purpose !== "recovery-login") {
    fail("invalid_argument", "unknown challenge purpose");
  }
  if (!/^[\x21-\x7e]{1,255}$/.test(c.serverOrigin)) fail("invalid_argument", "serverOrigin");
  requireLength(c.subjectId, 16, "subjectId");
  requireLength(c.challenge, 32, "challenge");
  return encodeTuple([
    "liso/v2/auth-challenge",
    c.purpose,
    c.serverOrigin,
    c.subjectId,
    c.challenge,
    u64(c.expiresAtMs),
  ]);
}

export function signChallenge(c: AuthChallenge, secretKey: Uint8Array): Uint8Array {
  return signDetached(challengeBytes(c), secretKey);
}

export function verifyChallenge(
  c: AuthChallenge,
  signature: Uint8Array,
  publicKey: Uint8Array,
): boolean {
  return verifyDetached(signature, challengeBytes(c), publicKey);
}
