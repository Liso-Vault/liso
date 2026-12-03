import {
  type ChunkStream,
  DEFAULT_CHUNK_SIZE,
  decryptChunk,
  decryptChunks,
  encryptChunk,
  encryptChunks,
  validateChunkSize,
} from "./chunked.js";
import { bytesEqual, concatBytes, readU32, requireLength, u32, utf8 } from "./encoding.js";
import { fail } from "./errors.js";
import { sha256 } from "./hash.js";

export const FILE_MAGIC = utf8("LISO2F");
export const FILE_VERSION = 0x01;
export const FILE_HEADER_LENGTH = 28;
export const FILE_DOMAIN = "liso/v2/file";

export interface FileHeader {
  fileId: Uint8Array;
  chunkSize: number;
  /** The raw 28 header bytes. */
  header: Uint8Array;
  headerHash: Uint8Array;
}

/** SPEC §7.1: "LISO2F" ‖ 0x00 ‖ 0x01 ‖ file_id(16) ‖ u32 chunk_size. */
export function encodeFileHeader(fileId: Uint8Array, chunkSize = DEFAULT_CHUNK_SIZE): Uint8Array {
  requireLength(fileId, 16, "fileId");
  validateChunkSize(chunkSize);
  return concatBytes(FILE_MAGIC, Uint8Array.of(0x00, FILE_VERSION), fileId, u32(chunkSize));
}

export function parseFileHeader(data: Uint8Array): FileHeader {
  if (data.length < FILE_HEADER_LENGTH) fail("malformed", "file shorter than header");
  if (!bytesEqual(data.subarray(0, 6), FILE_MAGIC) || data[6] !== 0x00)
    fail("malformed", "bad magic");
  if (data[7] !== FILE_VERSION) fail("unsupported", "file version");
  const chunkSize = readU32(data, 24);
  validateChunkSize(chunkSize);
  const header = data.slice(0, FILE_HEADER_LENGTH);
  return { fileId: data.slice(8, 24), chunkSize, header, headerHash: sha256(header) };
}

function stream(h: { fileId: Uint8Array; header: Uint8Array; chunkSize: number }): ChunkStream {
  return { domain: FILE_DOMAIN, streamId: h.fileId, header: h.header, chunkSize: h.chunkSize };
}

/** Encrypts a whole file with its DEK. */
export function encryptFile(input: {
  dek: Uint8Array;
  fileId: Uint8Array;
  plaintext: Uint8Array;
  chunkSize?: number;
  /** Test vectors only: one nonce per chunk. */
  nonces?: readonly Uint8Array[];
}): Uint8Array {
  const chunkSize = input.chunkSize ?? DEFAULT_CHUNK_SIZE;
  const header = encodeFileHeader(input.fileId, chunkSize);
  const body = encryptChunks(
    input.dek,
    stream({ fileId: input.fileId, header, chunkSize }),
    input.plaintext,
    input.nonces,
  );
  return concatBytes(header, body);
}

export function decryptFile(input: { dek: Uint8Array; data: Uint8Array }): {
  fileId: Uint8Array;
  chunkSize: number;
  plaintext: Uint8Array;
} {
  const h = parseFileHeader(input.data);
  const plaintext = decryptChunks(input.dek, stream(h), input.data.subarray(FILE_HEADER_LENGTH));
  return { fileId: h.fileId, chunkSize: h.chunkSize, plaintext };
}

/** Byte offset of chunk `index` inside a LISO2F file (random access). */
export function fileChunkOffset(chunkSize: number, index: number): number {
  return FILE_HEADER_LENGTH + index * (chunkSize + 40);
}

/** Encrypts one chunk for streaming / multipart upload. */
export function encryptFileChunk(input: {
  dek: Uint8Array;
  header: Uint8Array;
  index: number;
  isFinal: boolean;
  chunk: Uint8Array;
  nonce?: Uint8Array;
}): Uint8Array {
  const h = parseFileHeader(input.header);
  return input.nonce
    ? encryptChunk(input.dek, stream(h), input.index, input.isFinal, input.chunk, input.nonce)
    : encryptChunk(input.dek, stream(h), input.index, input.isFinal, input.chunk);
}

/** Decrypts one chunk (random access). The caller states whether it is the final chunk. */
export function decryptFileChunk(input: {
  dek: Uint8Array;
  header: Uint8Array;
  index: number;
  isFinal: boolean;
  chunk: Uint8Array;
}): Uint8Array {
  const h = parseFileHeader(input.header);
  return decryptChunk(input.dek, stream(h), input.index, input.isFinal, input.chunk);
}
