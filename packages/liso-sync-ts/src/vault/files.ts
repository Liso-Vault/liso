// SPDX-License-Identifier: Apache-2.0
/**
 * Encrypted files (PLAN §6.6, SPEC §7 and §15.8), byte-compatible with the Dart SDK's
 * `FileService`: a LISO2F stream (64 KiB chunks) under a random DEK, uploaded as 8 MiB multipart
 * parts through the Worker, and a `file_manifest` record holding the DEK wrapped under the
 * vault's file-wrap key (slot `file-dek`, scope `file_id`, kid `vk:<epoch>`) and the hex SHA-256
 * of the plaintext.
 */
import { type FileManifestRecord, LIMITS, RECORD_SCHEMA_VERSIONS } from "@liso/contracts";
import {
  bytesEqual,
  DEFAULT_CHUNK_SIZE,
  decryptFile,
  decryptFileChunk,
  encryptFile,
  FILE_HEADER_LENGTH,
  fileChunkOffset,
  generateKey,
  LisoCryptoError,
  parseFileHeader,
  parseWrappedKeyHeader,
  SLOT_FILE_DEK,
  sha256,
  toHex,
  unwrapKey,
  uuidToBytes,
  wrapKey,
} from "@liso/crypto-ts";
import { b64, unb64 } from "../util.js";
import type { VaultKeyring } from "./crypto.js";

export const FILE_PART_BYTES = LIMITS.filePartBytes;
export const FILE_CHUNK_OVERHEAD = 40;

/** Encrypts `plaintext` for upload; returns the LISO2F bytes and the manifest to store. */
export function sealFile(input: {
  ring: VaultKeyring;
  epoch: number;
  fileId: string;
  plaintext: Uint8Array;
  name: string;
  mime: string;
  chunkSize?: number;
  /** A folder record id in the same vault; null or absent = the vault root. */
  folderId?: string | null;
  now: number;
}): { encrypted: Uint8Array; manifest: FileManifestRecord } {
  checkFileName(input.name);
  const chunkSize = input.chunkSize ?? DEFAULT_CHUNK_SIZE;
  const fid = uuidToBytes(input.fileId);
  const dek = generateKey();
  try {
    const encrypted = encryptFile({ dek, fileId: fid, plaintext: input.plaintext, chunkSize });
    const sealedDek = b64(
      wrapKey({
        wrappingKey: input.ring.fileWrapKey(input.epoch),
        key: dek,
        kid: `vk:${input.epoch}`,
        slotType: SLOT_FILE_DEK,
        scopeId: fid,
      }),
    );
    return {
      encrypted,
      manifest: {
        type: "file_manifest",
        schema: RECORD_SCHEMA_VERSIONS.file_manifest,
        file_id: input.fileId,
        name: input.name,
        ...(input.folderId ? { folder_id: input.folderId } : {}),
        mime: input.mime,
        size: input.plaintext.length,
        chunk_size: chunkSize,
        sealed_dek: sealedDek,
        sha256_plaintext: toHex(sha256(input.plaintext)),
        created_at: input.now,
      } as FileManifestRecord,
    };
  } finally {
    dek.fill(0);
  }
}

/** Throws a RangeError unless `name` is a usable file name (1 to 255 UTF-16 units, not blank). */
export function checkFileName(name: string): void {
  if (name.trim().length === 0 || name.length > 255)
    throw new RangeError("file name must be 1 to 255 characters");
}

/**
 * A copy of `m` with `changes` applied, at the current schema (a schema 1 manifest becomes
 * schema 2). Only `name` and `folder_id` may change: file contents are immutable. A null
 * `folder_id` is omitted (the vault root).
 */
export function updateManifest(
  m: FileManifestRecord,
  changes: { name?: string; folderId?: string | null },
): FileManifestRecord {
  const next: FileManifestRecord = { ...m, schema: RECORD_SCHEMA_VERSIONS.file_manifest };
  if (changes.name !== undefined) {
    checkFileName(changes.name);
    next.name = changes.name;
  }
  if (changes.folderId !== undefined) {
    if (changes.folderId === null) delete next.folder_id;
    else next.folder_id = changes.folderId;
  }
  if (next.folder_id === null) delete next.folder_id;
  return next;
}

/**
 * The folder a manifest is shown in: its `folder_id` when `folderExists` says that folder is in
 * the vault, otherwise null (the root; also for schema 1 manifests).
 */
export function manifestFolder(
  m: FileManifestRecord,
  folderExists: (folderId: string) => boolean,
): string | null {
  const id = m.folder_id ?? null;
  return id !== null && folderExists(id) ? id : null;
}

/** Unwraps a manifest's DEK with the file-wrap key of the epoch its kid names. */
export function openFileDek(ring: VaultKeyring, m: FileManifestRecord): Uint8Array {
  const wrapped = unb64(m.sealed_dek);
  const kid = parseWrappedKeyHeader(wrapped).kid;
  const epoch = /^vk:[1-9][0-9]*$/.test(kid) ? Number(kid.slice(3)) : Number.NaN;
  if (!Number.isSafeInteger(epoch)) throw new LisoCryptoError("malformed", "bad sealed_dek kid");
  return unwrapKey({
    wrappingKey: ring.fileWrapKey(epoch),
    wrapped,
    slotType: SLOT_FILE_DEK,
    scopeId: uuidToBytes(m.file_id),
  });
}

/** Decrypts a whole downloaded file and checks its id and plaintext hash. */
export function openFile(
  ring: VaultKeyring,
  m: FileManifestRecord,
  encrypted: Uint8Array,
): Uint8Array {
  const dek = openFileDek(ring, m);
  try {
    const f = decryptFile({ dek, data: encrypted });
    if (!bytesEqual(f.fileId, uuidToBytes(m.file_id)))
      throw new LisoCryptoError("auth_failed", "file id mismatch");
    if (toHex(sha256(f.plaintext)) !== m.sha256_plaintext)
      throw new LisoCryptoError("auth_failed", "file hash mismatch");
    return f.plaintext;
  } finally {
    dek.fill(0);
  }
}

/** Number of LISO2F chunks for a plaintext size (an empty file has one empty final chunk). */
export function chunkCount(size: number, chunkSize: number): number {
  return Math.max(1, Math.ceil(size / chunkSize));
}

/** The encrypted byte range `[start, end)` holding plaintext `[start, start+length)`. */
export function encryptedRange(
  m: FileManifestRecord,
  start: number,
  length: number,
): { first: number; last: number; encStart: number; encEnd: number; n: number } {
  const cs = m.chunk_size;
  const n = chunkCount(m.size, cs);
  const first = Math.floor(start / cs);
  const last = Math.floor((start + length - 1) / cs);
  const encStart = fileChunkOffset(cs, first);
  const encEnd =
    last === n - 1
      ? fileChunkOffset(cs, n - 1) + (m.size - (n - 1) * cs) + FILE_CHUNK_OVERHEAD
      : fileChunkOffset(cs, last + 1);
  return { first, last, encStart, encEnd, n };
}

/** Decrypts plaintext `[start, start+length)` from the header and the chunks covering it. */
export function openFileRange(
  ring: VaultKeyring,
  m: FileManifestRecord,
  header: Uint8Array,
  body: Uint8Array,
  start: number,
  length: number,
): Uint8Array {
  if (header.length < FILE_HEADER_LENGTH) throw new LisoCryptoError("malformed", "short header");
  if (!bytesEqual(parseFileHeader(header).fileId, uuidToBytes(m.file_id)))
    throw new LisoCryptoError("auth_failed", "file id mismatch");
  const { first, last, n } = encryptedRange(m, start, length);
  const cs = m.chunk_size;
  const dek = openFileDek(ring, m);
  const out = new Uint8Array(length);
  try {
    let off = 0;
    let w = 0;
    for (let i = first; i <= last; i++) {
      const isFinal = i === n - 1;
      const ptLen = isFinal ? m.size - i * cs : cs;
      const ctLen = ptLen + FILE_CHUNK_OVERHEAD;
      const pt = decryptFileChunk({
        dek,
        header: header.subarray(0, FILE_HEADER_LENGTH),
        index: i,
        isFinal,
        chunk: body.subarray(off, off + ctLen),
      });
      off += ctLen;
      const from = i === first ? start - i * cs : 0;
      const to = i === last ? start + length - i * cs : pt.length;
      out.set(pt.subarray(from, to), w);
      w += to - from;
    }
  } finally {
    dek.fill(0);
  }
  return out;
}
