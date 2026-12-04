import { ml_dsa65 } from "@noble/post-quantum/ml-dsa.js";
import { requireLength } from "./encoding.js";
import { fail } from "./errors.js";
import { signDetached, verifyDetached } from "./signing.js";
import { randomBytes } from "./sodium.js";

export const MLDSA65_SEED_BYTES = 32;
export const MLDSA65_PUBLIC_KEY_BYTES = 1952;
export const MLDSA65_SECRET_KEY_BYTES = 4032;
export const MLDSA65_SIGNATURE_BYTES = 3309;

export interface MlDsa65KeyPair {
  seed: Uint8Array;
  publicKey: Uint8Array;
  secretKey: Uint8Array;
}

export interface HybridSignature {
  ed25519: Uint8Array;
  mldsa65: Uint8Array;
}

/** Derives an ML-DSA-65 (FIPS 204) keypair from a 32-byte seed. */
export function mldsa65KeyPairFromSeed(seed: Uint8Array): MlDsa65KeyPair {
  requireLength(seed, MLDSA65_SEED_BYTES, "seed");
  const kp = ml_dsa65.keygen(seed);
  return {
    seed: Uint8Array.from(seed),
    publicKey: kp.publicKey,
    secretKey: kp.secretKey,
  };
}

/** Generates a fresh random ML-DSA-65 keypair. */
export function generateMldsa65KeyPair(): MlDsa65KeyPair {
  return mldsa65KeyPairFromSeed(randomBytes(MLDSA65_SEED_BYTES));
}

/**
 * Pure FIPS 204 ML-DSA-65 signature (empty context).
 * Hedged by default (`extraEntropy = randomBytes(32)`); pass `deterministic: true` ONLY for test vectors.
 */
export function mldsa65Sign(
  message: Uint8Array,
  secretKey: Uint8Array,
  opts: { deterministic?: boolean } = {},
): Uint8Array {
  requireLength(secretKey, MLDSA65_SECRET_KEY_BYTES, "secretKey");
  const extraEntropy = opts.deterministic ? false : randomBytes(32);
  try {
    return ml_dsa65.sign(message, secretKey, { extraEntropy });
  } catch {
    // noble rejects secret keys whose coefficients are out of range; keep the typed contract.
    return fail("invalid_argument", "malformed ML-DSA-65 secret key");
  } finally {
    if (extraEntropy) extraEntropy.fill(0);
  }
}

/** Pure FIPS 204 ML-DSA-65 verification (empty context). Never throws. */
export function mldsa65Verify(
  signature: Uint8Array,
  message: Uint8Array,
  publicKey: Uint8Array,
): boolean {
  if (
    signature.length !== MLDSA65_SIGNATURE_BYTES ||
    publicKey.length !== MLDSA65_PUBLIC_KEY_BYTES
  ) {
    return false;
  }
  try {
    return ml_dsa65.verify(signature, message, publicKey);
  } catch {
    return false;
  }
}

/** Produces a hybrid Ed25519 + ML-DSA-65 detached signature pair. */
export function hybridSign(
  message: Uint8Array,
  edSecretKey: Uint8Array,
  pqSecretKey: Uint8Array,
  opts: { deterministic?: boolean } = {},
): HybridSignature {
  return {
    ed25519: signDetached(message, edSecretKey),
    mldsa65: mldsa65Sign(message, pqSecretKey, opts),
  };
}

/** Verifies BOTH Ed25519 and ML-DSA-65 signatures; returns true only if both verify. */
export function hybridVerify(
  sig: HybridSignature,
  message: Uint8Array,
  edPublicKey: Uint8Array,
  pqPublicKey: Uint8Array,
): boolean {
  const edOk = verifyDetached(sig.ed25519, message, edPublicKey);
  const pqOk = mldsa65Verify(sig.mldsa65, message, pqPublicKey);
  return edOk && pqOk;
}
