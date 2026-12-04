import { aeadDecrypt, aeadEncrypt, newNonce } from "./aead.js";
import {
  assertClientKdfParams,
  assertWriterKdfParams,
  decodeKdfParams,
  deriveArgon2idKey,
  encodeKdfParams,
  KDF_PARAMS_LENGTH,
  type KdfParams,
} from "./argon2.js";
import { DEFAULT_CHUNK_SIZE } from "./chunked.js";
import { deriveCipherToolKey } from "./derive.js";
import {
  bytesEqual,
  concatBytes,
  encodeTuple,
  fromBase64Url,
  fromUtf8,
  toBase64Url,
  utf8,
} from "./encoding.js";
import { fail } from "./errors.js";
import { EXPORT_MAGIC } from "./export.js";
import { decryptFile, encryptFile, FILE_MAGIC } from "./file.js";

export const CIPHER_TEXT_PREFIX = "LISO2T:";
export const CIPHER_FILE_MAGIC = utf8("LISO2C");
export const CIPHER_VERSION = 0x01;
export const CIPHER_MODE_AMK = 0x01;
export const CIPHER_MODE_PASSPHRASE = 0x02;
export const CIPHER_TEXT_MAX_PLAINTEXT = 1048576;

/** Key source when encrypting. */
export type CipherToolKey =
  | { amk: Uint8Array }
  | { passphrase: string | Uint8Array; params: KdfParams };

/** Secrets offered when decrypting; the header decides which one is used. */
export interface CipherToolSecrets {
  amk?: Uint8Array;
  passphrase?: string | Uint8Array;
}

function keyPrefix(key: CipherToolKey): Uint8Array {
  return "amk" in key
    ? Uint8Array.of(CIPHER_MODE_AMK)
    : concatBytes(Uint8Array.of(CIPHER_MODE_PASSPHRASE), encodeKdfParams(key.params));
}

function deriveKey(key: CipherToolKey): Uint8Array {
  return "amk" in key
    ? deriveCipherToolKey(key.amk)
    : deriveArgon2idKey(key.passphrase, key.params);
}

/** Parses mode ‖ [KdfParams] at `offset`; returns the key and the bytes consumed. */
function readKeyPrefix(
  data: Uint8Array,
  offset: number,
  secrets: CipherToolSecrets,
): { key: Uint8Array; length: number } {
  if (data.length <= offset) fail("malformed", "missing mode");
  const mode = data[offset];
  if (mode === CIPHER_MODE_AMK) {
    if (!secrets.amk) fail("invalid_argument", "this ciphertext needs the account key (amk)");
    return { key: deriveCipherToolKey(secrets.amk), length: 1 };
  }
  if (mode === CIPHER_MODE_PASSPHRASE) {
    if (data.length < offset + 1 + KDF_PARAMS_LENGTH) fail("malformed", "missing KDF params");
    const params = decodeKdfParams(data.subarray(offset + 1, offset + 1 + KDF_PARAMS_LENGTH));
    assertClientKdfParams(params);
    if (secrets.passphrase === undefined)
      fail("invalid_argument", "this ciphertext needs a passphrase");
    return { key: deriveArgon2idKey(secrets.passphrase, params), length: 1 + KDF_PARAMS_LENGTH };
  }
  return fail("unsupported", "cipher tool mode");
}

/** SPEC §12.2: "LISO2T:" ‖ base64url(v ‖ mode ‖ [KdfParams] ‖ nonce ‖ ct ‖ tag). */
export function cipherToolEncryptText(input: {
  key: CipherToolKey;
  text: string;
  nonce?: Uint8Array;
  /** Test/vector-only escape hatch to bypass the SPEC §3.1 writer floor (m >= 64 MiB, t >= 2). */
  allowWeakForTesting?: boolean;
}): string {
  if ("passphrase" in input.key && !input.allowWeakForTesting) {
    assertWriterKdfParams(input.key.params);
  }
  const pt = utf8(input.text);
  if (pt.length > CIPHER_TEXT_MAX_PLAINTEXT) fail("too_large", "text too large");
  const prefix = concatBytes(Uint8Array.of(CIPHER_VERSION), keyPrefix(input.key));
  const key = deriveKey(input.key);
  const nonce = input.nonce ?? newNonce();
  try {
    const ct = aeadEncrypt(key, nonce, pt, encodeTuple(["liso/v2/cipher-tool/text", prefix]));
    return CIPHER_TEXT_PREFIX + toBase64Url(concatBytes(prefix, nonce, ct));
  } finally {
    key.fill(0);
  }
}

export function cipherToolDecryptText(input: { armored: string } & CipherToolSecrets): string {
  const armored = input.armored.trim();
  if (!armored.startsWith(CIPHER_TEXT_PREFIX)) fail("malformed", "missing LISO2T: prefix");
  const body = fromBase64Url(armored.slice(CIPHER_TEXT_PREFIX.length));
  if (body.length < 1) fail("malformed", "empty body");
  if (body[0] !== CIPHER_VERSION) fail("unsupported", "cipher tool version");
  const { key, length } = readKeyPrefix(body, 1, input);
  try {
    const p = 1 + length;
    if (body.length < p + 24 + 16) fail("malformed", "text ciphertext too short");
    const aad = encodeTuple(["liso/v2/cipher-tool/text", body.subarray(0, p)]);
    return fromUtf8(aeadDecrypt(key, body.subarray(p, p + 24), body.subarray(p + 24), aad));
  } finally {
    key.fill(0);
  }
}

/** SPEC §12.3: "LISO2C" ‖ 0x00 ‖ 0x01 ‖ mode ‖ [KdfParams] ‖ LISO2F stream keyed by the cipher key. */
export function cipherToolEncryptFile(input: {
  key: CipherToolKey;
  fileId: Uint8Array;
  plaintext: Uint8Array;
  chunkSize?: number;
  nonces?: readonly Uint8Array[];
  /** Test/vector-only escape hatch to bypass the SPEC §3.1 writer floor (m >= 64 MiB, t >= 2). */
  allowWeakForTesting?: boolean;
}): Uint8Array {
  if ("passphrase" in input.key && !input.allowWeakForTesting) {
    assertWriterKdfParams(input.key.params);
  }
  const key = deriveKey(input.key);
  try {
    const f = {
      dek: key,
      fileId: input.fileId,
      plaintext: input.plaintext,
      chunkSize: input.chunkSize ?? DEFAULT_CHUNK_SIZE,
      ...(input.nonces ? { nonces: input.nonces } : {}),
    };
    return concatBytes(
      CIPHER_FILE_MAGIC,
      Uint8Array.of(0x00, CIPHER_VERSION),
      keyPrefix(input.key),
      encryptFile(f),
    );
  } finally {
    key.fill(0);
  }
}

export function cipherToolDecryptFile(input: { data: Uint8Array } & CipherToolSecrets): {
  fileId: Uint8Array;
  plaintext: Uint8Array;
} {
  const d = input.data;
  if (d.length < 9 || !bytesEqual(d.subarray(0, 6), CIPHER_FILE_MAGIC) || d[6] !== 0x00)
    fail("malformed", "bad magic");
  if (d[7] !== CIPHER_VERSION) fail("unsupported", "cipher tool version");
  const { key, length } = readKeyPrefix(d, 8, input);
  try {
    const r = decryptFile({ dek: key, data: d.subarray(8 + length) });
    return { fileId: r.fileId, plaintext: r.plaintext };
  } finally {
    key.fill(0);
  }
}

export type DetectedFormat = "liso2t" | "liso2c" | "liso2f" | "liso2e" | "unknown";

/** Identifies v2 outputs; "unknown" may be headerless v1 Cipher Tool output (see liso_legacy_v1). */
export function detectFormat(input: string | Uint8Array): DetectedFormat {
  if (typeof input === "string")
    return input.trim().startsWith(CIPHER_TEXT_PREFIX) ? "liso2t" : "unknown";
  const head = input.subarray(0, 7);
  const is = (magic: Uint8Array) =>
    head.length === 7 && bytesEqual(head.subarray(0, 6), magic) && head[6] === 0x00;
  if (is(CIPHER_FILE_MAGIC)) return "liso2c";
  if (is(FILE_MAGIC)) return "liso2f";
  if (is(EXPORT_MAGIC)) return "liso2e";
  if (input.length >= 7 && fromAscii(input.subarray(0, 7)) === CIPHER_TEXT_PREFIX) return "liso2t";
  return "unknown";
}

function fromAscii(b: Uint8Array): string {
  return String.fromCharCode(...b);
}
