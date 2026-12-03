import { z } from "zod";
import { Counter, FileId, LIMITS, TimestampMs, VaultId } from "./common.ts";
import { def } from "./registry.ts";

/**
 * Files (PLAN §6.6). Upload: `POST /files` -> `PUT /files/:file_id/parts/:n` (1-based, raw
 * `application/octet-stream` body, exactly `part_size` bytes except the last) ->
 * `POST /files/:file_id/complete`. The file stays `pending` until a mutation lists it in
 * `file_ids`; stale pending uploads are deleted by an alarm. Download: `GET /files/:file_id`
 * with an optional `Range: bytes=a-b` header (206).
 */
export const FileStatus = def("FileStatus", z.enum(["pending", "committed"]));
export type FileStatus = z.infer<typeof FileStatus>;

export const FileCreateRequest = def(
  "FileCreateRequest",
  z.object({
    file_id: FileId,
    size: z
      .number()
      .int()
      .min(1)
      .max(LIMITS.filePartBytes * LIMITS.maxFileParts),
  }),
);
export type FileCreateRequest = z.infer<typeof FileCreateRequest>;

export const FileInfo = def(
  "FileInfo",
  z.object({
    file_id: FileId,
    vault_id: VaultId,
    size: Counter,
    status: FileStatus,
    uploaded: z.boolean(),
    part_size: Counter,
    part_count: Counter,
    parts_received: Counter,
    created_at: TimestampMs,
    committed_at: TimestampMs.nullable(),
  }),
);
export type FileInfo = z.infer<typeof FileInfo>;

export const FileResponse = def("FileResponse", z.object({ file: FileInfo }));
export type FileResponse = z.infer<typeof FileResponse>;

export const FilePartResponse = def(
  "FilePartResponse",
  z.object({ file_id: FileId, part_number: z.number().int().min(1), size: Counter }),
);
export type FilePartResponse = z.infer<typeof FilePartResponse>;
