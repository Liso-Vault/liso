import {
  CLIENT_VERSION_HEADER,
  type ErrorResponse,
  LIMITS,
  type MetaResponse,
  MIN_CLIENT_VERSION_HEADER,
  PROTOCOL_VERSION,
} from "@liso/contracts";
import { Hono } from "hono";
import { cors } from "hono/cors";
import { type Clock, systemClock } from "./hooks/clock.ts";
import { type PolicyHook, UnrestrictedSelfHostPolicy } from "./hooks/policy.ts";
import {
  compareVersions,
  corsOrigins,
  minClientVersion,
  registrationMode,
  SERVER_VERSION,
} from "./lib/config.ts";
import { ApiError, toApiError } from "./lib/errors.ts";
import type { AppEnv } from "./lib/http.ts";
import { registerAccountRoutes } from "./routes/account.ts";
import { adminAccountId, registerAuthRoutes } from "./routes/auth.ts";
import { registerEmergencyRoutes } from "./routes/emergency.ts";
import { registerFileRoutes } from "./routes/files.ts";
import { registerSocketRoutes } from "./routes/pairing.ts";
import { registerSendViewerRoutes } from "./routes/send-viewer.ts";
import { registerSendRoutes } from "./routes/sends.ts";
import { registerVaultRoutes } from "./routes/vaults.ts";

export interface SyncAppOptions {
  policy?: PolicyHook;
  clock?: Clock;
}

function errorJson(err: ApiError): ErrorResponse {
  const body: ErrorResponse = { error: { code: err.code, message: err.publicMessage } };
  if (err.details !== undefined) body.error.details = err.details;
  return body;
}

/** Builds the Hono app. Hosted deployments pass their own PolicyHook (PLAN §6.8). */
export function createSyncApp(options: SyncAppOptions = {}): Hono<AppEnv> {
  const deps = {
    policy: options.policy ?? new UnrestrictedSelfHostPolicy(),
    clock: options.clock ?? systemClock,
  };
  const app = new Hono<AppEnv>();

  app.onError((err, c) => {
    const api = toApiError(err);
    if (api) return c.json(errorJson(api), api.status as 400);
    console.error("unhandled", err);
    return c.json(errorJson(new ApiError("internal", "internal error")), 500);
  });
  app.notFound((c) => c.json(errorJson(new ApiError("not_found", "no such endpoint")), 404));

  app.use("*", async (c, next) => {
    c.set("deps", deps);
    const min = minClientVersion(c.env);
    const client = c.req.header(CLIENT_VERSION_HEADER);
    if (
      client &&
      c.req.path !== "/v1/meta" &&
      c.req.method !== "OPTIONS" &&
      compareVersions(client, min) < 0
    ) {
      const res = c.json(
        errorJson(new ApiError("client_outdated", `update to ${min} or newer`)),
        426,
      );
      res.headers.set(MIN_CLIENT_VERSION_HEADER, min);
      return res;
    }
    await next();
    if (c.res.status !== 101) {
      // S13b: responses carry wrapped key bundles and ciphertext; never cache or sniff them.
      const secure = (h: Headers) => {
        h.set(MIN_CLIENT_VERSION_HEADER, min);
        h.set("X-Content-Type-Options", "nosniff");
        if (!h.has("Cache-Control")) h.set("Cache-Control", "no-store");
      };
      try {
        secure(c.res.headers);
      } catch {
        // immutable response (e.g. proxied from a DO); rebuild with the headers
        const res = new Response(c.res.body, c.res);
        secure(res.headers);
        c.res = res;
      }
    }
  });

  app.use("*", (c, next) => {
    const allow = corsOrigins(c.env);
    if (!allow.length) return next();
    return cors({
      origin: (origin) => (allow.includes(origin) || allow.includes("*") ? origin : null),
      allowMethods: ["GET", "POST", "PUT", "DELETE", "OPTIONS"],
      allowHeaders: ["Authorization", "Content-Type", "Range", CLIENT_VERSION_HEADER],
      exposeHeaders: [MIN_CLIENT_VERSION_HEADER, "Content-Range", "ETag", "Accept-Ranges"],
      maxAge: 600,
    })(c, next);
  });

  app.get("/", (c) => c.text("liso-sync"));

  app.get("/v1/meta", async (c) => {
    const mode = registrationMode(c.env);
    let setupRequired = false;
    if (mode !== "open") {
      try {
        setupRequired = (await adminAccountId(c)) === null;
      } catch {
        setupRequired = true; // migrations not applied yet
      }
    }
    const body: MetaResponse = {
      server: "liso-sync",
      server_version: SERVER_VERSION,
      protocol: PROTOCOL_VERSION,
      min_client_version: minClientVersion(c.env),
      capabilities: {
        files: !!c.env.FILES,
        registration_mode: mode,
        setup_required: setupRequired,
        pairing: true,
        max_record_bytes: LIMITS.maxRecordCiphertextBytes,
        file_part_bytes: LIMITS.filePartBytes,
        max_mutations_per_batch: LIMITS.maxMutationsPerBatch,
      },
      time: deps.clock.now(),
    };
    return c.json(body);
  });

  registerAuthRoutes(app);
  registerAccountRoutes(app);
  registerVaultRoutes(app);
  registerFileRoutes(app);
  registerEmergencyRoutes(app);
  registerSendRoutes(app);
  registerSendViewerRoutes(app);
  registerSocketRoutes(app);
  return app;
}
