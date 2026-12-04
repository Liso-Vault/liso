import { compareBytes, encodeTuple, readU32, requireLength, toBase32 } from "./encoding.js";
import { sha256 } from "./hash.js";
import { MLDSA65_PUBLIC_KEY_BYTES } from "./pq-sign.js";

function formatSafetyNumber(h: Uint8Array): string {
  const groups: string[] = [];
  for (let i = 0; i < 8; i++) groups.push(String(readU32(h, i * 4) % 100000).padStart(5, "0"));
  return groups.join(" ");
}

/** SPEC §9.1: 32-byte hybrid identity fingerprint binding Ed25519 + ML-DSA-65 public keys. */
export function identityFingerprint(
  identityPublicKey: Uint8Array,
  pqIdentityPublicKey: Uint8Array,
): Uint8Array {
  requireLength(identityPublicKey, 32, "identityPublicKey");
  requireLength(pqIdentityPublicKey, MLDSA65_PUBLIC_KEY_BYTES, "pqIdentityPublicKey");
  return sha256(
    encodeTuple(["liso/v3/identity-fingerprint", identityPublicKey, pqIdentityPublicKey]),
  );
}

/** SPEC §9.1: 8 groups of 5 digits over sorted hybrid identity fingerprints (order-independent). */
export function safetyNumberV2(
  identityKeyA: Uint8Array,
  pqIdentityKeyA: Uint8Array,
  identityKeyB: Uint8Array,
  pqIdentityKeyB: Uint8Array,
): string {
  const fpA = identityFingerprint(identityKeyA, pqIdentityKeyA);
  const fpB = identityFingerprint(identityKeyB, pqIdentityKeyB);
  const [lo, hi] = compareBytes(fpA, fpB) <= 0 ? [fpA, fpB] : [fpB, fpA];
  return formatSafetyNumber(sha256(encodeTuple(["liso/v3/safety-number", lo, hi])));
}

/** SPEC §9.2: short Liso ID "XXXX-XXXX-XXXX-XXXX" bound to both Ed25519 and ML-DSA-65 identity keys. */
export function lisoId(identityPublicKey: Uint8Array, pqIdentityPublicKey: Uint8Array): string {
  requireLength(identityPublicKey, 32, "identityPublicKey");
  requireLength(pqIdentityPublicKey, MLDSA65_PUBLIC_KEY_BYTES, "pqIdentityPublicKey");
  const h = sha256(encodeTuple(["liso/v3/liso-id", identityPublicKey, pqIdentityPublicKey]));
  const b = toBase32(h.subarray(0, 10));
  return `${b.slice(0, 4)}-${b.slice(4, 8)}-${b.slice(8, 12)}-${b.slice(12, 16)}`;
}
