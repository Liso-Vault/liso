import { hkdf } from "@noble/hashes/hkdf.js";
import { hmac } from "@noble/hashes/hmac.js";
import { sha256 as nobleSha256 } from "@noble/hashes/sha2.js";
import { utf8 } from "./encoding.js";
import { fail } from "./errors.js";

export function sha256(data: Uint8Array): Uint8Array {
  return nobleSha256(data);
}

export function hmacSha256(key: Uint8Array, data: Uint8Array): Uint8Array {
  return hmac(nobleSha256, key, data);
}

/** RFC 5869 HKDF-SHA256. An empty salt means HashLen zero bytes, per the RFC. */
export function hkdfSha256(
  ikm: Uint8Array,
  info: string | Uint8Array,
  length = 32,
  salt: Uint8Array = new Uint8Array(0),
): Uint8Array {
  if (length < 1 || length > 255 * 32) fail("invalid_argument", "HKDF length");
  return hkdf(nobleSha256, ikm, salt, typeof info === "string" ? utf8(info) : info, length);
}
