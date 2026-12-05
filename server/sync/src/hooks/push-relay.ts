import type { PushEnvironment, PushProvider, WebPushKeys } from "@liso/contracts";
import { z } from "zod";
import type { Env } from "../env.ts";
import {
  type PushHook,
  type PushHookFactory,
  type PushPayload,
  type PushResult,
  type PushTarget,
  SocketOnlyPushHook,
} from "./push.ts";

/**
 * Push relay for self-hosted servers (approvals plan Phase 8). A self-hosted server cannot send
 * APNs or FCM pushes to the official Liso apps itself (those need Liso's signing keys), so it
 * forwards content-free wake-ups to the Liso push relay with an installation key, like
 * Bitwarden's relay. Only official Liso app builds receive them: their push tokens belong to
 * Liso's APNs topic and Firebase project.
 *
 * Set `PUSH_RELAY_URL` (e.g. https://api.lisovault.com) and `PUSH_RELAY_KEY` (an installation
 * key from the Liso team). Optional `PUSH_RELAY_PROVIDERS` (comma list) narrows what
 * `GET /v1/meta` reports; the default is every provider the Liso relay serves.
 */

export const PUSH_RELAY_PATH = "/v1/push-relay/send";

/** Providers the Liso relay can deliver through (reported when PUSH_RELAY_PROVIDERS is unset). */
export const PUSH_RELAY_DEFAULT_PROVIDERS: readonly PushProvider[] = [
  "apns",
  "fcm",
  "webpush",
  "unifiedpush",
];

/**
 * `POST {PUSH_RELAY_URL}/v1/push-relay/send` body. Carries the registration's address (needed to
 * deliver) and the wake-up `{t, id}`; never a device id, account id or anything from the vault.
 */
export interface PushRelaySendRequest {
  provider: Exclude<PushProvider, "socket">;
  /** APNs and FCM. */
  token?: string;
  /** Web Push and UnifiedPush. */
  endpoint?: string;
  /** Web Push (RFC 8291). */
  keys?: WebPushKeys;
  /** APNs. */
  env?: PushEnvironment;
  payload: PushPayload;
  /** APNs topic the token was issued for; the relay accepts only its own app topics. */
  topic_hint?: string;
}

const B64Url = z.string().regex(/^[A-Za-z0-9_-]+$/);

/**
 * Validates a `PushRelaySendRequest` on the relay side: the address fields each provider needs
 * (token for APNs/FCM, https endpoint for Web Push/UnifiedPush, keys for Web Push) and nothing
 * else.
 */
export const PushRelaySendRequestSchema = z
  .object({
    provider: z.enum(["apns", "fcm", "webpush", "unifiedpush"]),
    token: z.string().min(1).max(4096).optional(),
    endpoint: z
      .string()
      .url()
      .max(2048)
      .refine((u) => u.startsWith("https://"), "endpoint must be https")
      .optional(),
    keys: z.object({ p256dh: B64Url.min(1).max(128), auth: B64Url.min(1).max(64) }).optional(),
    env: z.enum(["prod", "sandbox"]).optional(),
    payload: z.object({ t: z.enum(["aa", "ac"]), id: z.string().uuid() }).strict(),
    topic_hint: z.string().min(1).max(255).optional(),
  })
  .strict()
  .superRefine((r, ctx) => {
    const need = (ok: boolean, message: string) => {
      if (!ok) ctx.addIssue({ code: "custom", message });
    };
    if (r.provider === "apns" || r.provider === "fcm") {
      need(!!r.token && !r.endpoint && !r.keys, `${r.provider} needs a token only`);
    } else {
      need(!!r.endpoint && !r.token, `${r.provider} needs an endpoint`);
      if (r.provider === "webpush") need(!!r.keys, "webpush needs keys");
    }
    if (r.provider !== "apns") {
      need(r.env === undefined && r.topic_hint === undefined, "env and topic_hint are for apns");
    }
  });

/** Response body: what the relay's send did (same shape as `PushResult`). */
export type PushRelaySendResponse = PushResult;

export type RelayFetch = (url: string, init: RequestInit) => Promise<Response>;

export interface RelayPushOptions {
  fetch?: RelayFetch;
  /** Per-request timeout (ms). Default 10 s. */
  timeoutMs?: number;
}

const RESULT_STATUSES = new Set(["sent", "skipped", "invalid_token", "failed"]);
const set = (v: string | undefined): v is string => typeof v === "string" && v.trim().length > 0;

function parseProviders(raw: string | undefined): PushProvider[] {
  const all = new Set<string>(PUSH_RELAY_DEFAULT_PROVIDERS);
  const list = set(raw)
    ? raw
        .split(",")
        .map((p) => p.trim().toLowerCase())
        .filter((p) => all.has(p))
    : [...PUSH_RELAY_DEFAULT_PROVIDERS];
  return ["socket", ...new Set(list as PushProvider[])];
}

export class RelayPushHook implements PushHook {
  private readonly url: string;
  private readonly key: string;
  private readonly list: PushProvider[];
  private readonly fetchFn: RelayFetch;
  private readonly timeoutMs: number;

  constructor(cfg: { url: string; key: string; providers?: string }, opts: RelayPushOptions = {}) {
    this.url = `${cfg.url.trim().replace(/\/+$/, "")}${PUSH_RELAY_PATH}`;
    this.key = cfg.key.trim();
    this.list = parseProviders(cfg.providers);
    this.fetchFn = opts.fetch ?? ((url, init) => fetch(url, init));
    this.timeoutMs = opts.timeoutMs ?? 10_000;
  }

  providers(): PushProvider[] {
    return [...this.list];
  }

  async send(target: PushTarget, payload: PushPayload): Promise<PushResult> {
    if (target.provider === "socket") return { status: "skipped", reason: "socket only" };
    if (!this.list.includes(target.provider)) {
      return { status: "skipped", reason: `${target.provider} not enabled for the relay` };
    }
    const body: PushRelaySendRequest = {
      provider: target.provider,
      payload: { t: payload.t, id: payload.id },
    };
    if (target.token) body.token = target.token;
    if (target.endpoint) body.endpoint = target.endpoint;
    if (target.keys) body.keys = target.keys;
    if (target.env) body.env = target.env;
    let res: Response;
    try {
      res = await this.fetchFn(this.url, {
        method: "POST",
        headers: { authorization: `Bearer ${this.key}`, "content-type": "application/json" },
        body: JSON.stringify(body),
        signal: AbortSignal.timeout(this.timeoutMs),
      });
    } catch {
      return { status: "failed", reason: "push relay unreachable" };
    }
    if (res.status === 401 || res.status === 403) {
      return { status: "failed", reason: "push relay rejected the installation key" };
    }
    if (res.status === 429) return { status: "failed", reason: "push relay rate limited" };
    if (res.status !== 200) return { status: "failed", reason: `push relay ${res.status}` };
    try {
      const r = (await res.json()) as { status?: unknown; reason?: unknown };
      if (typeof r.status !== "string" || !RESULT_STATUSES.has(r.status)) {
        return { status: "failed", reason: "push relay answered without a result" };
      }
      if (r.status === "sent" || r.status === "invalid_token") return { status: r.status };
      const reason = typeof r.reason === "string" ? r.reason.slice(0, 200) : "relay";
      return { status: r.status as "skipped" | "failed", reason };
    } catch {
      return { status: "failed", reason: "push relay answered without a result" };
    }
  }
}

/** The relay hook when PUSH_RELAY_URL and PUSH_RELAY_KEY are set, else null. */
export function relayPushHookFromEnv(env: Env, opts: RelayPushOptions = {}): RelayPushHook | null {
  if (!set(env.PUSH_RELAY_URL) || !set(env.PUSH_RELAY_KEY)) return null;
  return new RelayPushHook(
    {
      url: env.PUSH_RELAY_URL,
      key: env.PUSH_RELAY_KEY,
      ...(env.PUSH_RELAY_PROVIDERS !== undefined ? { providers: env.PUSH_RELAY_PROVIDERS } : {}),
    },
    opts,
  );
}

/**
 * The open server's default: the Liso push relay when configured, else live sockets only.
 * Hosted deployments pass their own factory instead.
 */
export const defaultPushHook: PushHookFactory = (env) =>
  relayPushHookFromEnv(env) ?? new SocketOnlyPushHook();
