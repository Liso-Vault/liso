import { compareBytes, encodeTuple, readU32, requireLength, toBase32 } from "./encoding.js";
import { sha256 } from "./hash.js";

/** SPEC §9.1: 8 groups of 5 digits from SHA-256 over both identity keys (order-independent). */
export function safetyNumber(identityKeyA: Uint8Array, identityKeyB: Uint8Array): string {
  requireLength(identityKeyA, 32, "identityKeyA");
  requireLength(identityKeyB, 32, "identityKeyB");
  const [lo, hi] =
    compareBytes(identityKeyA, identityKeyB) <= 0
      ? [identityKeyA, identityKeyB]
      : [identityKeyB, identityKeyA];
  const h = sha256(encodeTuple(["liso/v2/safety-number", lo, hi]));
  const groups: string[] = [];
  for (let i = 0; i < 8; i++) groups.push(String(readU32(h, i * 4) % 100000).padStart(5, "0"));
  return groups.join(" ");
}

/** SPEC §9.2: short Liso ID "XXXX-XXXX-XXXX-XXXX" (base32 of the first 10 bytes of a hash of the identity key). */
export function lisoId(identityPublicKey: Uint8Array): string {
  requireLength(identityPublicKey, 32, "identityPublicKey");
  const h = sha256(encodeTuple(["liso/v2/liso-id", identityPublicKey]));
  const b = toBase32(h.subarray(0, 10));
  return `${b.slice(0, 4)}-${b.slice(4, 8)}-${b.slice(8, 12)}-${b.slice(12, 16)}`;
}
