import { aeadDecrypt, aeadEncrypt, newNonce } from "./aead.js";
import { concatBytes, encodeTuple, requireLength } from "./encoding.js";
import { fail } from "./errors.js";
import { hkdfSha256 } from "./hash.js";
import { randomBytes, sodium, wipe } from "./sodium.js";

export const XWING_SEED_BYTES = 32;
export const XWING_PUBLIC_KEY_BYTES = 1216;
export const XWING_SECRET_KEY_BYTES = 32;
export const XWING_CIPHERTEXT_BYTES = 1120;
export const XWING_SHARED_SECRET_BYTES = 32;
export const XWING_ENC_SEED_BYTES = 64;

export const SEAL_PQ_VERSION = 0x02;
export const SEAL_PQ_ALG_XWING = 0x01;
export const SEAL_PQ_OVERHEAD = 2 + XWING_CIPHERTEXT_BYTES + 24 + 16; // 1162 bytes
export const SEAL_PQ_HKDF_INFO = "liso/v2/seal-pq/aead-key";

const EMPTY_AD = new Uint8Array(0);

export interface XWingKeyPair {
  seed: Uint8Array;
  publicKey: Uint8Array;
  secretKey: Uint8Array;
}

/** Derives an X-Wing (X25519 + ML-KEM-768) keypair from a 32-byte seed via libsodium 1.0.22+. */
export function xwingKeyPairFromSeed(seed: Uint8Array): XWingKeyPair {
  requireLength(seed, XWING_SEED_BYTES, "seed");
  const kp = sodium().crypto_kem_xwing_seed_keypair(seed);
  return {
    seed: Uint8Array.from(seed),
    publicKey: kp.publicKey,
    secretKey: kp.privateKey,
  };
}

/** Generates a fresh random X-Wing keypair. */
export function generateXWingKeyPair(): XWingKeyPair {
  return xwingKeyPairFromSeed(randomBytes(XWING_SEED_BYTES));
}

function sealPqAad(
  header: Uint8Array,
  recipientPublicKey: Uint8Array,
  kemCiphertext: Uint8Array,
  contextAd: Uint8Array,
): Uint8Array {
  return encodeTuple(["liso/v2/seal-pq", header, recipientPublicKey, kemCiphertext, contextAd]);
}

export interface SealBoxPqTestOptions {
  /** Test vectors only: 64-byte deterministic seed for X-Wing encapsulation. */
  kemSeed?: Uint8Array;
  /** Test vectors only: 24-byte explicit AEAD nonce. */
  nonce?: Uint8Array;
}

/**
 * Hybrid post-quantum anonymous sealed box (SPEC §8.1.2):
 * `0x02 ‖ 0x01 ‖ xwing_ct(1120) ‖ nonce(24) ‖ AEAD_Enc(HKDF(ss), nonce, m, AAD)`.
 */
export function sealBoxPq(
  message: Uint8Array,
  recipientPublicKey: Uint8Array,
  contextAd: Uint8Array = EMPTY_AD,
  testOpts?: SealBoxPqTestOptions,
): Uint8Array {
  requireLength(recipientPublicKey, XWING_PUBLIC_KEY_BYTES, "recipientPublicKey");
  const header = Uint8Array.of(SEAL_PQ_VERSION, SEAL_PQ_ALG_XWING);
  const s = sodium();
  let enc: { ciphertext: Uint8Array; sharedSecret: Uint8Array };
  if (testOpts?.kemSeed !== undefined) {
    requireLength(testOpts.kemSeed, XWING_ENC_SEED_BYTES, "kemSeed");
  }
  try {
    enc =
      testOpts?.kemSeed !== undefined
        ? s.crypto_kem_xwing_enc_deterministic(recipientPublicKey, testOpts.kemSeed)
        : s.crypto_kem_xwing_enc(recipientPublicKey);
  } catch {
    // libsodium rejects a 1216-byte key whose ML-KEM half isn't a valid encapsulation key.
    return fail("invalid_argument", "recipientPublicKey is not a valid X-Wing key");
  }
  const aeadKey = hkdfSha256(enc.sharedSecret, SEAL_PQ_HKDF_INFO, 32);
  try {
    const nonce = testOpts?.nonce ?? newNonce();
    const aad = sealPqAad(header, recipientPublicKey, enc.ciphertext, contextAd);
    const ctTag = aeadEncrypt(aeadKey, nonce, message, aad);
    return concatBytes(header, enc.ciphertext, nonce, ctTag);
  } finally {
    wipe(enc.sharedSecret);
    wipe(aeadKey);
  }
}

/** Opens a SPEC §8.1.2 `SealPQ` box; throws `malformed`, `unsupported`, or `auth_failed`. */
export function openSealedBoxPq(
  sealed: Uint8Array,
  recipientPublicKey: Uint8Array,
  recipientSecretKey: Uint8Array,
  contextAd: Uint8Array = EMPTY_AD,
): Uint8Array {
  requireLength(recipientPublicKey, XWING_PUBLIC_KEY_BYTES, "recipientPublicKey");
  requireLength(recipientSecretKey, XWING_SECRET_KEY_BYTES, "recipientSecretKey");
  if (sealed.length < 2) fail("malformed", "sealed PQ box too short");
  if (sealed[0] !== SEAL_PQ_VERSION || sealed[1] !== SEAL_PQ_ALG_XWING) {
    fail("unsupported", "sealed PQ version or algorithm");
  }
  if (sealed.length < SEAL_PQ_OVERHEAD) fail("malformed", "sealed PQ box truncated");

  const header = sealed.subarray(0, 2);
  const kemCt = sealed.subarray(2, 2 + XWING_CIPHERTEXT_BYTES);
  const nonce = sealed.subarray(2 + XWING_CIPHERTEXT_BYTES, 2 + XWING_CIPHERTEXT_BYTES + 24);
  const ctTag = sealed.subarray(2 + XWING_CIPHERTEXT_BYTES + 24);

  let ss: Uint8Array;
  try {
    ss = sodium().crypto_kem_xwing_dec(kemCt, recipientSecretKey);
  } catch {
    return fail("auth_failed", "KEM decapsulation failed");
  }
  const aeadKey = hkdfSha256(ss, SEAL_PQ_HKDF_INFO, 32);
  try {
    const aad = sealPqAad(header, recipientPublicKey, kemCt, contextAd);
    return aeadDecrypt(aeadKey, nonce, ctTag, aad);
  } finally {
    wipe(ss);
    wipe(aeadKey);
  }
}
