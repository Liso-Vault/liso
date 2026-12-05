import { LIMITS } from "@liso/contracts";
import type { Context } from "hono";
import type { z } from "zod";
import type { Caller } from "../durable/account.ts";
import type { Env } from "../env.ts";
import type { Clock } from "../hooks/clock.ts";
import type { PolicyHook, RateBucket, ServerEventKind } from "../hooks/policy.ts";
import { requireSecret, verifyAccessToken } from "./crypto.ts";
import { fail } from "./errors.ts";
import { rpcStub } from "./rpc.ts";

export interface Deps {
  policy: PolicyHook;
  clock: Clock;
}

export type AppEnv = { Bindings: Env; Variables: { deps: Deps } };
export type Ctx = Context<AppEnv>;

/** Reads the request body stream with a strict byte cap (S11b). */
async function readBodyLimited(req: Request, maxBytes: number): Promise<Uint8Array> {
  const body = req.body;
  if (!body) return new Uint8Array(0);
  const reader = body.getReader();
  const chunks: Uint8Array[] = [];
  let total = 0;
  try {
    while (true) {
      const { done, value } = await reader.read();
      if (done) break;
      if (!value) continue;
      total += value.byteLength;
      if (total > maxBytes) {
        await reader.cancel().catch(() => {});
        fail("payload_too_large", `body exceeds ${maxBytes} bytes`);
      }
      chunks.push(value);
    }
  } finally {
    reader.releaseLock();
  }
  const out = new Uint8Array(total);
  let offset = 0;
  for (const ch of chunks) {
    out.set(ch, offset);
    offset += ch.byteLength;
  }
  return out;
}

/** Reads and validates a JSON body, enforcing a strict byte cap while streaming. */
export async function parseJson<S extends z.ZodType>(
  c: Ctx,
  schema: S,
  maxBytes: number = LIMITS.maxJsonBodyBytes,
): Promise<z.infer<S>> {
  const declared = Number(c.req.header("Content-Length") ?? "0");
  if (Number.isFinite(declared) && declared > maxBytes) {
    fail("payload_too_large", `body exceeds ${maxBytes} bytes`);
  }
  const bytes = await readBodyLimited(c.req.raw, maxBytes);
  const text = bytes.byteLength ? new TextDecoder().decode(bytes) : "";
  let raw: unknown;
  try {
    raw = text.length ? JSON.parse(text) : {};
  } catch {
    fail("bad_request", "body is not JSON");
  }
  const parsed = schema.safeParse(raw);
  if (!parsed.success) {
    fail(
      "validation_failed",
      "request body failed validation",
      parsed.error.issues.map((i) => ({ path: i.path, message: i.message })),
    );
  }
  return parsed.data;
}

/** Verifies `Authorization: Bearer <token>` (stateless HMAC, 5-minute expiry). */
export async function requireAuth(c: Ctx): Promise<Caller> {
  const h = c.req.header("Authorization") ?? "";
  const m = /^Bearer\s+(\S+)$/i.exec(h);
  if (!m) fail("unauthorized", "missing bearer token");
  const claims = await verifyAccessToken(
    requireSecret(c.env.TOKEN_SECRET),
    m[1] as string,
    c.var.deps.clock.now(),
  );
  return { accountId: claims.a, deviceId: claims.d };
}

/**
 * `requireAuth` plus the AccountDO device check (S5b): a revoked device's token stays valid for
 * up to 5 minutes, so routes that do not otherwise reach `requireActiveDevice` in a DO use this.
 */
export async function requireActiveAuth(c: Ctx): Promise<Caller> {
  const caller = await requireAuth(c);
  if (!(await accountStub(c.env, caller.accountId).isDeviceActive(caller.deviceId))) {
    fail("device_revoked", "device was revoked");
  }
  return caller;
}

export function clientIp(c: Ctx): string | null {
  return c.req.header("CF-Connecting-IP") ?? null;
}

export async function rateLimit(c: Ctx, bucket: RateBucket, key: string): Promise<void> {
  const ok = await c.var.deps.policy.rateLimit(bucket, key, c.env);
  if (!ok) fail("rate_limited", "too many requests; slow down");
}

export function accountStub(env: Env, accountId: string) {
  return rpcStub(env.ACCOUNT.get(env.ACCOUNT.idFromName(accountId)));
}

export function vaultStub(env: Env, vaultId: string) {
  return rpcStub(env.VAULT.get(env.VAULT.idFromName(vaultId)));
}

export function param(c: Ctx, name: string, schema: z.ZodType<string>): string {
  const v = c.req.param(name);
  const r = schema.safeParse(v);
  if (!r.success) fail("validation_failed", `invalid ${name}`);
  return r.data;
}

/**
 * Runs `task` after the response when the runtime offers `waitUntil` (Workers), else lets it run
 * unawaited. Errors are swallowed: background work never fails the request.
 */
export function runInBackground(c: Ctx, task: () => Promise<unknown>): void {
  const p = Promise.resolve()
    .then(task)
    .catch(() => undefined);
  try {
    c.executionCtx.waitUntil(p);
  } catch {
    // no execution context (some tests): the promise still runs
  }
}

/** Tells the deployment's `PolicyHook.onEvent` (if any) that something happened. */
export function emitServerEvent(c: Ctx, kind: ServerEventKind, accountId: string): void {
  const policy = c.var.deps.policy;
  if (!policy.onEvent) return;
  const env = c.env;
  runInBackground(c, () => policy.onEvent?.({ kind, accountId }, env) ?? Promise.resolve());
}
