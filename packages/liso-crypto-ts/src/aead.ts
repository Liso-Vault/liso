import { requireLength } from "./encoding.js";
import { fail } from "./errors.js";
import { randomBytes, sodium } from "./sodium.js";

export const AEAD_KEY_BYTES = 32;
export const AEAD_NONCE_BYTES = 24;
export const AEAD_TAG_BYTES = 16;

/** XChaCha20-Poly1305-IETF combined mode: returns ct ‖ tag. */
export function aeadEncrypt(
  key: Uint8Array,
  nonce: Uint8Array,
  plaintext: Uint8Array,
  aad: Uint8Array,
): Uint8Array {
  requireLength(key, AEAD_KEY_BYTES, "key");
  requireLength(nonce, AEAD_NONCE_BYTES, "nonce");
  return sodium().crypto_aead_xchacha20poly1305_ietf_encrypt(plaintext, aad, null, nonce, key);
}

/** Throws `auth_failed` on any authentication failure. */
export function aeadDecrypt(
  key: Uint8Array,
  nonce: Uint8Array,
  ciphertext: Uint8Array,
  aad: Uint8Array,
): Uint8Array {
  requireLength(key, AEAD_KEY_BYTES, "key");
  requireLength(nonce, AEAD_NONCE_BYTES, "nonce");
  if (ciphertext.length < AEAD_TAG_BYTES) fail("malformed", "ciphertext shorter than tag");
  try {
    return sodium().crypto_aead_xchacha20poly1305_ietf_decrypt(null, ciphertext, aad, nonce, key);
  } catch {
    return fail("auth_failed");
  }
}

export function newNonce(): Uint8Array {
  return randomBytes(AEAD_NONCE_BYTES);
}

/** Random 32-byte symmetric key (AMK, vault key, file DEK). */
export function generateKey(): Uint8Array {
  return randomBytes(AEAD_KEY_BYTES);
}
