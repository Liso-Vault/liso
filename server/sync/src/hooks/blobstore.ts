import type { Env } from "../env.ts";

export type BlobRange = { offset: number; length?: number } | { suffix: number };

export interface BlobObject {
  body: ReadableStream;
  size: number;
  /** Byte range actually returned, when a range was requested. */
  range?: { offset: number; length: number };
  etag: string;
}

export interface UploadedPart {
  partNumber: number;
  etag: string;
}

/** Encrypted file storage (PLAN §6.6, §6.8). Default: R2 multipart through the Worker. */
export interface BlobStore {
  createMultipart(key: string): Promise<string>;
  uploadPart(
    key: string,
    uploadId: string,
    partNumber: number,
    body: ReadableStream | ArrayBuffer | Uint8Array,
    size: number,
  ): Promise<UploadedPart>;
  completeMultipart(key: string, uploadId: string, parts: UploadedPart[]): Promise<void>;
  abortMultipart(key: string, uploadId: string): Promise<void>;
  get(key: string, range?: BlobRange): Promise<BlobObject | null>;
  delete(keys: string[]): Promise<void>;
}

export class R2BlobStore implements BlobStore {
  constructor(private readonly bucket: R2Bucket) {}

  async createMultipart(key: string): Promise<string> {
    const upload = await this.bucket.createMultipartUpload(key);
    return upload.uploadId;
  }

  async uploadPart(
    key: string,
    uploadId: string,
    partNumber: number,
    body: ReadableStream | ArrayBuffer | Uint8Array,
    size: number,
  ): Promise<UploadedPart> {
    const upload = this.bucket.resumeMultipartUpload(key, uploadId);
    let value: ReadableStream | ArrayBuffer | Uint8Array = body;
    if (body instanceof ReadableStream) {
      // R2 needs a known length for streamed parts.
      value = body.pipeThrough(new FixedLengthStream(size));
    }
    const part = await upload.uploadPart(partNumber, value);
    return { partNumber: part.partNumber, etag: part.etag };
  }

  async completeMultipart(key: string, uploadId: string, parts: UploadedPart[]): Promise<void> {
    await this.bucket.resumeMultipartUpload(key, uploadId).complete(parts);
  }

  async abortMultipart(key: string, uploadId: string): Promise<void> {
    try {
      await this.bucket.resumeMultipartUpload(key, uploadId).abort();
    } catch {
      // Already completed or aborted.
    }
  }

  async get(key: string, range?: BlobRange): Promise<BlobObject | null> {
    const obj = await this.bucket.get(key, range ? { range } : undefined);
    if (!obj || !("body" in obj)) return null;
    const r = obj.range as { offset?: number; length?: number } | undefined;
    const out: BlobObject = { body: obj.body, size: obj.size, etag: obj.httpEtag };
    if (range && r) {
      const offset = r.offset ?? ("suffix" in range ? obj.size - range.suffix : 0);
      out.range = { offset, length: r.length ?? obj.size - offset };
    }
    return out;
  }

  async delete(keys: string[]): Promise<void> {
    for (let i = 0; i < keys.length; i += 1000) await this.bucket.delete(keys.slice(i, i + 1000));
  }
}

export function blobStoreFromEnv(env: Env): BlobStore | null {
  return env.FILES ? new R2BlobStore(env.FILES) : null;
}

export function fileObjectKey(vaultId: string, fileId: string): string {
  return `vaults/${vaultId}/files/${fileId}`;
}
