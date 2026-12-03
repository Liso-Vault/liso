import { LIMITS } from "@liso/contracts";
import type { Context } from "hono";
import type { z } from "zod";
import type { Caller } from "../durable/account.ts";
import type { Env } from "../env.ts";
import type { Clock } from "../hooks/clock.ts";
import type { PolicyHook, RateBucket } from "../hooks/policy.ts";
import { requireSecret, verifyAccessToken } from "./crypto.ts";
import { fail } from "./errors.ts";
import { rpcStub } from "./rpc.ts";

export interface Deps {
  policy: PolicyHook;
  clock: Clock;
}

export type AppEnv = { Bindings: Env; Variables: { deps: Deps } };
export type Ctx = Context<AppEnv>;

/** Reads and validates a JSON body, enforcing a byte limit before parsing. */
export async function parseJson<S extends z.ZodType>(
  c: Ctx,
  schema: S,
  maxBytes: number = LIMITS.maxJsonBodyBytes,
): Promise<z.infer<S>> {
  const declared = Number(c.req.header("Content-Length") ?? "0");
  if (declared > maxBytes) fail("payload_too_large", `body exceeds ${maxBytes} bytes`);
  const text = await c.req.text();
  if (text.length > maxBytes) fail("payload_too_large", `body exceeds ${maxBytes} bytes`);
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
