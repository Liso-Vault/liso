import { aeadDecrypt, aeadEncrypt, newNonce } from "./aead.js";
import { concatBytes, encodeTuple, requireLength, u64 } from "./encoding.js";
import { fail } from "./errors.js";

export const RECORD_VERSION = 0x01;
export const RECORD_MAX_BLOB = 262144;
const RECORD_TYPE_RE = /^[\x21-\x7e]{1,64}$/;

export interface RecordContext {
  vaultId: Uint8Array;
  recordId: Uint8Array;
  recordType: string;
  keyEpoch: number | bigint;
  rev: number | bigint;
}

/** AAD = T("liso/v2/record", vault_id, record_id, record_type, u64 key_epoch, u64 rev). */
export function recordAad(ctx: RecordContext): Uint8Array {
  requireLength(ctx.vaultId, 16, "vaultId");
  requireLength(ctx.recordId, 16, "recordId");
  if (!RECORD_TYPE_RE.test(ctx.recordType)) fail("invalid_argument", "recordType");
  return encodeTuple([
    "liso/v2/record",
    ctx.vaultId,
    ctx.recordId,
    ctx.recordType,
    u64(ctx.keyEpoch),
    u64(ctx.rev),
  ]);
}

/** SPEC §6: v ‖ nonce(24) ‖ ct ‖ tag, at most 256 KiB in total. */
export function encryptRecord(
  input: RecordContext & { recordKey: Uint8Array; plaintext: Uint8Array; nonce?: Uint8Array },
): Uint8Array {
  if (1 + 24 + input.plaintext.length + 16 > RECORD_MAX_BLOB) fail("too_large", "record too large");
  const nonce = input.nonce ?? newNonce();
  const ct = aeadEncrypt(input.recordKey, nonce, input.plaintext, recordAad(input));
  return concatBytes(Uint8Array.of(RECORD_VERSION), nonce, ct);
}

export function decryptRecord(
  input: RecordContext & { recordKey: Uint8Array; blob: Uint8Array },
): Uint8Array {
  const b = input.blob;
  if (b.length > RECORD_MAX_BLOB) fail("too_large", "record too large");
  if (b.length < 1 + 24 + 16) fail("malformed", "record too short");
  if (b[0] !== RECORD_VERSION) fail("unsupported", "record version");
  return aeadDecrypt(input.recordKey, b.subarray(1, 25), b.subarray(25), recordAad(input));
}
