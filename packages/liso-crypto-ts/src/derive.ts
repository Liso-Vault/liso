import { requireLength } from "./encoding.js";
import { fail } from "./errors.js";
import { hkdfSha256 } from "./hash.js";
import { type MlDsa65KeyPair, mldsa65KeyPairFromSeed } from "./pq-sign.js";
import { type SigningKeyPair, signingKeyPairFromSeed } from "./signing.js";

export const INFO_RECOVERY_KEK = "liso/v2/recovery-kek";
export const INFO_RECOVERY_AUTH = "liso/v2/recovery-auth";
export const INFO_PQ_RECOVERY_AUTH = "liso/v3/pq-recovery-auth";
export const INFO_RECORD = "liso/v2/record";
export const INFO_FILE_WRAP = "liso/v2/file-wrap";
export const INFO_CIPHER_TOOL = "liso/v2/cipher-tool";
export const INFO_PASSKEY_KEK = "liso/v2/passkey-kek";
export const INFO_WINDOWS_HELLO_KEK = "liso/v2/windows-hello-kek";
export const INFO_AGENT_APPROVAL = "liso/v2/agent-approval";

/** Recovery KEK = HKDF-SHA256(seed, info "liso/v2/recovery-kek"). */
export function deriveRecoveryKek(seed: Uint8Array): Uint8Array {
  requireLength(seed, 64, "seed");
  return hkdfSha256(seed, INFO_RECOVERY_KEK, 32);
}

/** Recovery Auth Key: Ed25519 key pair from HKDF-SHA256(seed, "liso/v2/recovery-auth"). */
export function deriveRecoveryAuthKeyPair(seed: Uint8Array): SigningKeyPair {
  requireLength(seed, 64, "seed");
  return signingKeyPairFromSeed(hkdfSha256(seed, INFO_RECOVERY_AUTH, 32));
}

/** PQ Recovery Auth seed: HKDF-SHA256(seed, "liso/v3/pq-recovery-auth"). */
export function derivePqRecoveryAuthSeed(seed: Uint8Array): Uint8Array {
  requireLength(seed, 64, "seed");
  return hkdfSha256(seed, INFO_PQ_RECOVERY_AUTH, 32);
}

/** PQ Recovery Auth Key: ML-DSA-65 key pair from HKDF-SHA256(seed, "liso/v3/pq-recovery-auth"). */
export function derivePqRecoveryAuthKeyPair(seed: Uint8Array): MlDsa65KeyPair {
  const pqSeed = derivePqRecoveryAuthSeed(seed);
  try {
    return mldsa65KeyPairFromSeed(pqSeed);
  } finally {
    pqSeed.fill(0);
  }
}

/** Record key for one vault key epoch. */
export function deriveRecordKey(vaultKey: Uint8Array): Uint8Array {
  requireLength(vaultKey, 32, "vaultKey");
  return hkdfSha256(vaultKey, INFO_RECORD, 32);
}

/** Key that wraps per-file DEKs for one vault key epoch. */
export function deriveFileWrapKey(vaultKey: Uint8Array): Uint8Array {
  requireLength(vaultKey, 32, "vaultKey");
  return hkdfSha256(vaultKey, INFO_FILE_WRAP, 32);
}

/** Cipher Tool key derived from the Account Master Key. */
export function deriveCipherToolKey(amk: Uint8Array): Uint8Array {
  requireLength(amk, 32, "amk");
  return hkdfSha256(amk, INFO_CIPHER_TOOL, 32);
}

/** Agent approval key = HKDF-SHA256(AMK, "liso/v2/agent-approval") (SPEC §2, §15.11). */
export function deriveAgentApprovalKey(amk: Uint8Array): Uint8Array {
  requireLength(amk, 32, "amk");
  return hkdfSha256(amk, INFO_AGENT_APPROVAL, 32);
}

/** Passkey KEK = HKDF-SHA256(prf_output, "liso/v2/passkey-kek") (SPEC §4.6). */
export function derivePasskeyKek(prfOutput: Uint8Array): Uint8Array {
  requireLength(prfOutput, 32, "prfOutput");
  return hkdfSha256(prfOutput, INFO_PASSKEY_KEK, 32);
}

/** Windows Hello KEK = HKDF-SHA256(signature, "liso/v2/windows-hello-kek") (SPEC §4.7). */
export function deriveWindowsHelloKek(signature: Uint8Array): Uint8Array {
  if (signature.length < 64 || signature.length > 1024)
    fail("invalid_argument", "signature length");
  return hkdfSha256(signature, INFO_WINDOWS_HELLO_KEK, 32);
}
