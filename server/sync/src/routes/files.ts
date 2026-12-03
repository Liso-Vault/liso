import {
  FileCreateRequest,
  FileId,
  type FilePartResponse,
  type FileResponse,
  LIMITS,
  type OkResponse,
  VaultId,
} from "@liso/contracts";
import type { Hono } from "hono";
import { type BlobRange, blobStoreFromEnv } from "../hooks/blobstore.ts";
import { fail } from "../lib/errors.ts";
import { type AppEnv, type Ctx, param, parseJson, requireAuth, vaultStub } from "../lib/http.ts";

function requireFiles(c: Ctx) {
  return blobStoreFromEnv(c.env) ?? fail("files_disabled", "this server has no file storage");
}

/** Parses `bytes=a-b`, `bytes=a-` or `bytes=-n` (single range only). */
export function parseRange(header: string | undefined, size: number): BlobRange | null {
  if (!header) return null;
  const m = /^bytes=(\d*)-(\d*)$/.exec(header.trim());
  if (!m) fail("bad_request", "unsupported Range header");
  const [, a, b] = m as unknown as [string, string, string];
  if (a === "" && b === "") fail("bad_request", "unsupported Range header");
  if (a === "") return { suffix: Math.min(Number(b), size) };
  const offset = Number(a);
  if (offset >= size) fail("bad_request", "range starts past the end");
  if (b === "") return { offset };
  const end = Math.min(Number(b), size - 1);
  if (end < offset) fail("bad_request", "invalid range");
  return { offset, length: end - offset + 1 };
}

export function registerFileRoutes(app: Hono<AppEnv>): void {
  app.post("/v1/vaults/:vault_id/files", async (c) => {
    const caller = await requireAuth(c);
    requireFiles(c);
    const vaultId = param(c, "vault_id", VaultId);
    const req = await parseJson(c, FileCreateRequest);
    const vault = vaultStub(c.env, vaultId);
    // Authorize before the policy hook reserves storage on the vault owner (S6q).
    const pre = await vault.authorizeStorage(caller, req.file_id);
    if (!pre.canWrite) fail("forbidden", "requires role owner|admin|editor");
    if (!pre.fileExists) {
      const decision = await c.var.deps.policy.checkStorage(
        caller.accountId,
        vaultId,
        req.size,
        c.env,
        "file",
      );
      if (!decision.allow) fail(decision.code, decision.message, decision.details);
    }
    const file = await vault.fileCreate(caller, req);
    return c.json({ file } satisfies FileResponse, 201);
  });

  app.put("/v1/vaults/:vault_id/files/:file_id/parts/:part_number", async (c) => {
    const caller = await requireAuth(c);
    const store = requireFiles(c);
    const vaultId = param(c, "vault_id", VaultId);
    const fileId = param(c, "file_id", FileId);
    const partNumber = Number(c.req.param("part_number"));
    if (!Number.isInteger(partNumber) || partNumber < 1 || partNumber > LIMITS.maxFileParts) {
      fail("validation_failed", "invalid part_number");
    }
    const declared = Number(c.req.header("Content-Length") ?? "NaN");
    if (!Number.isSafeInteger(declared)) fail("bad_request", "Content-Length is required");
    if (declared > LIMITS.filePartBytes) fail("payload_too_large", "part larger than part_size");
    const vault = vaultStub(c.env, vaultId);
    const target = await vault.filePartTarget(caller, fileId, partNumber);
    if (declared !== target.expectedSize) {
      fail("validation_failed", `part ${partNumber} must be exactly ${target.expectedSize} bytes`);
    }
    const body = c.req.raw.body;
    if (!body) fail("bad_request", "missing body");
    const part = await store.uploadPart(target.key, target.uploadId, partNumber, body, declared);
    await vault.filePartDone(caller, fileId, part);
    return c.json({
      file_id: fileId,
      part_number: partNumber,
      size: declared,
    } satisfies FilePartResponse);
  });

  app.post("/v1/vaults/:vault_id/files/:file_id/complete", async (c) => {
    const caller = await requireAuth(c);
    requireFiles(c);
    const file = await vaultStub(c.env, param(c, "vault_id", VaultId)).fileComplete(
      caller,
      param(c, "file_id", FileId),
    );
    return c.json({ file } satisfies FileResponse);
  });

  app.get("/v1/vaults/:vault_id/files/:file_id/info", async (c) => {
    const caller = await requireAuth(c);
    requireFiles(c);
    const { info } = await vaultStub(c.env, param(c, "vault_id", VaultId)).fileGet(
      caller,
      param(c, "file_id", FileId),
    );
    return c.json({ file: info } satisfies FileResponse);
  });

  app.get("/v1/vaults/:vault_id/files/:file_id", async (c) => {
    const caller = await requireAuth(c);
    const store = requireFiles(c);
    const { info, key } = await vaultStub(c.env, param(c, "vault_id", VaultId)).fileGet(
      caller,
      param(c, "file_id", FileId),
    );
    if (!info.uploaded) fail("upload_incomplete", "file upload is not complete");
    const range = parseRange(c.req.header("Range"), info.size);
    const obj = await store.get(key, range ?? undefined);
    if (!obj) fail("not_found", "file object missing");
    const headers = new Headers({
      "Content-Type": "application/octet-stream",
      "Accept-Ranges": "bytes",
      ETag: obj.etag,
      "Cache-Control": "private, no-store",
    });
    if (range && obj.range) {
      const end = obj.range.offset + obj.range.length - 1;
      headers.set("Content-Range", `bytes ${obj.range.offset}-${end}/${info.size}`);
      headers.set("Content-Length", String(obj.range.length));
      return new Response(obj.body, { status: 206, headers });
    }
    headers.set("Content-Length", String(info.size));
    return new Response(obj.body, { status: 200, headers });
  });

  app.delete("/v1/vaults/:vault_id/files/:file_id", async (c) => {
    const caller = await requireAuth(c);
    requireFiles(c);
    await vaultStub(c.env, param(c, "vault_id", VaultId)).fileDelete(
      caller,
      param(c, "file_id", FileId),
    );
    return c.json({ ok: true } satisfies OkResponse);
  });
}
