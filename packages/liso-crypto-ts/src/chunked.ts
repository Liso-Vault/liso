import { aeadDecrypt, aeadEncrypt, newNonce } from "./aead.js";
import { concatBytes, encodeTuple, requireLength, u8, u64 } from "./encoding.js";
import { fail } from "./errors.js";
import { sha256 } from "./hash.js";

export const CHUNK_OVERHEAD = 40;
export const DEFAULT_CHUNK_SIZE = 65536;
export const MAX_CHUNK_SIZE = 16777216;

export interface ChunkStream {
  /** AAD domain label, e.g. "liso/v2/file" or "liso/v2/export". */
  domain: string;
  /** 16-byte stream id (file_id or export_id). */
  streamId: Uint8Array;
  /** Full header bytes; SHA-256 of it is bound into every chunk. */
  header: Uint8Array;
  chunkSize: number;
}

export function validateChunkSize(chunkSize: number): void {
  if (!Number.isInteger(chunkSize) || chunkSize < 1 || chunkSize > MAX_CHUNK_SIZE) {
    fail("malformed", "chunk size out of range");
  }
}

/** AAD = T(domain, stream_id, u64 index, u8 is_final, SHA-256(header)). */
export function chunkAad(
  domain: string,
  streamId: Uint8Array,
  index: number | bigint,
  isFinal: boolean,
  headerHash: Uint8Array,
): Uint8Array {
  requireLength(streamId, 16, "streamId");
  requireLength(headerHash, 32, "headerHash");
  return encodeTuple([domain, streamId, u64(index), u8(isFinal ? 1 : 0), headerHash]);
}

/** Number of chunks for a plaintext length (an empty plaintext is one empty final chunk). */
export function chunkCount(plaintextLength: number, chunkSize: number): number {
  return Math.max(1, Math.ceil(plaintextLength / chunkSize));
}

export function encryptChunk(
  key: Uint8Array,
  s: ChunkStream,
  index: number,
  isFinal: boolean,
  chunk: Uint8Array,
  nonce: Uint8Array = newNonce(),
  headerHash: Uint8Array = sha256(s.header),
): Uint8Array {
  if (chunk.length > s.chunkSize) fail("invalid_argument", "chunk larger than chunk size");
  if (!isFinal && chunk.length !== s.chunkSize)
    fail("invalid_argument", "non-final chunk must be full");
  const aad = chunkAad(s.domain, s.streamId, index, isFinal, headerHash);
  return concatBytes(nonce, aeadEncrypt(key, nonce, chunk, aad));
}

export function decryptChunk(
  key: Uint8Array,
  s: ChunkStream,
  index: number,
  isFinal: boolean,
  sealed: Uint8Array,
  headerHash: Uint8Array = sha256(s.header),
): Uint8Array {
  if (sealed.length < CHUNK_OVERHEAD) fail("truncated", "chunk shorter than overhead");
  if (sealed.length > s.chunkSize + CHUNK_OVERHEAD) fail("malformed", "chunk too long");
  const aad = chunkAad(s.domain, s.streamId, index, isFinal, headerHash);
  return aeadDecrypt(key, sealed.subarray(0, 24), sealed.subarray(24), aad);
}

/** Encrypts a whole plaintext into the chunk body (header not included). */
export function encryptChunks(
  key: Uint8Array,
  s: ChunkStream,
  plaintext: Uint8Array,
  nonces?: readonly Uint8Array[],
): Uint8Array {
  validateChunkSize(s.chunkSize);
  const n = chunkCount(plaintext.length, s.chunkSize);
  if (nonces && nonces.length !== n) fail("invalid_argument", `expected ${n} nonces`);
  const hh = sha256(s.header);
  const out: Uint8Array[] = [];
  for (let i = 0; i < n; i++) {
    const chunk = plaintext.subarray(
      i * s.chunkSize,
      Math.min((i + 1) * s.chunkSize, plaintext.length),
    );
    out.push(encryptChunk(key, s, i, i === n - 1, chunk, nonces?.[i] ?? newNonce(), hh));
  }
  return concatBytes(...out);
}

/** Decrypts a chunk body. Detects truncation, reordering, splicing and trailing data. */
export function decryptChunks(key: Uint8Array, s: ChunkStream, body: Uint8Array): Uint8Array {
  validateChunkSize(s.chunkSize);
  if (body.length === 0) fail("truncated", "no chunks");
  const hh = sha256(s.header);
  const full = s.chunkSize + CHUNK_OVERHEAD;
  const out: Uint8Array[] = [];
  let offset = 0;
  for (let i = 0; ; i++) {
    const remaining = body.length - offset;
    if (remaining > full) {
      out.push(decryptChunk(key, s, i, false, body.subarray(offset, offset + full), hh));
      offset += full;
      continue;
    }
    const last = body.subarray(offset);
    if (last.length < CHUNK_OVERHEAD) fail("truncated", "partial chunk");
    try {
      out.push(decryptChunk(key, s, i, true, last, hh));
    } catch (e) {
      if (last.length === full) {
        let nonFinalOk = false;
        try {
          decryptChunk(key, s, i, false, last, hh);
          nonFinalOk = true;
        } catch {
          // fall through to the original error
        }
        if (nonFinalOk) fail("truncated", "stream ends before the final chunk");
      }
      throw e;
    }
    break;
  }
  return concatBytes(...out);
}
