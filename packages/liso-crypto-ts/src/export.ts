import {
  assertClientKdfParams,
  assertWriterKdfParams,
  decodeKdfParams,
  deriveArgon2idKey,
  encodeKdfParams,
  KDF_PARAMS_LENGTH,
  type KdfParams,
} from "./argon2.js";
import {
  type ChunkStream,
  DEFAULT_CHUNK_SIZE,
  decryptChunks,
  encryptChunks,
  validateChunkSize,
} from "./chunked.js";
import { bytesEqual, concatBytes, readU32, requireLength, u32, utf8 } from "./encoding.js";
import { fail } from "./errors.js";

export const EXPORT_MAGIC = utf8("LISO2E");
export const EXPORT_VERSION = 0x01;
export const EXPORT_HEADER_LENGTH = 8 + KDF_PARAMS_LENGTH + 16 + 4;
export const EXPORT_DOMAIN = "liso/v2/export";

export interface ExportHeader {
  params: KdfParams;
  exportId: Uint8Array;
  chunkSize: number;
  header: Uint8Array;
}

/** SPEC §11.1: "LISO2E" ‖ 0x00 ‖ 0x01 ‖ KdfParams(26) ‖ export_id(16) ‖ u32 chunk_size. */
export function encodeExportHeader(
  params: KdfParams,
  exportId: Uint8Array,
  chunkSize = DEFAULT_CHUNK_SIZE,
): Uint8Array {
  requireLength(exportId, 16, "exportId");
  validateChunkSize(chunkSize);
  return concatBytes(
    EXPORT_MAGIC,
    Uint8Array.of(0x00, EXPORT_VERSION),
    encodeKdfParams(params),
    exportId,
    u32(chunkSize),
  );
}

export function parseExportHeader(data: Uint8Array): ExportHeader {
  if (data.length < EXPORT_HEADER_LENGTH) fail("malformed", "export shorter than header");
  if (!bytesEqual(data.subarray(0, 6), EXPORT_MAGIC) || data[6] !== 0x00)
    fail("malformed", "bad magic");
  if (data[7] !== EXPORT_VERSION) fail("unsupported", "export version");
  const params = decodeKdfParams(data.subarray(8, 8 + KDF_PARAMS_LENGTH));
  const o = 8 + KDF_PARAMS_LENGTH;
  const chunkSize = readU32(data, o + 16);
  validateChunkSize(chunkSize);
  return {
    params,
    exportId: data.slice(o, o + 16),
    chunkSize,
    header: data.slice(0, EXPORT_HEADER_LENGTH),
  };
}

function stream(h: { exportId: Uint8Array; header: Uint8Array; chunkSize: number }): ChunkStream {
  return { domain: EXPORT_DOMAIN, streamId: h.exportId, header: h.header, chunkSize: h.chunkSize };
}

/** Builds a `.liso` export: passphrase-encrypted, chunked like LISO2F. */
export function encryptExport(input: {
  passphrase: string | Uint8Array;
  params: KdfParams;
  exportId: Uint8Array;
  plaintext: Uint8Array;
  chunkSize?: number;
  nonces?: readonly Uint8Array[];
  /** Test/vector-only escape hatch to bypass the SPEC §3.1 writer floor (m >= 64 MiB, t >= 2). */
  allowWeakForTesting?: boolean;
}): Uint8Array {
  if (!input.allowWeakForTesting) assertWriterKdfParams(input.params);
  const chunkSize = input.chunkSize ?? DEFAULT_CHUNK_SIZE;
  const header = encodeExportHeader(input.params, input.exportId, chunkSize);
  const key = deriveArgon2idKey(input.passphrase, input.params);
  try {
    return concatBytes(
      header,
      encryptChunks(
        key,
        stream({ exportId: input.exportId, header, chunkSize }),
        input.plaintext,
        input.nonces,
      ),
    );
  } finally {
    key.fill(0);
  }
}

export function decryptExport(input: { passphrase: string | Uint8Array; data: Uint8Array }): {
  exportId: Uint8Array;
  params: KdfParams;
  plaintext: Uint8Array;
} {
  const h = parseExportHeader(input.data);
  assertClientKdfParams(h.params);
  const key = deriveArgon2idKey(input.passphrase, h.params);
  try {
    const plaintext = decryptChunks(key, stream(h), input.data.subarray(EXPORT_HEADER_LENGTH));
    return { exportId: h.exportId, params: h.params, plaintext };
  } finally {
    key.fill(0);
  }
}
