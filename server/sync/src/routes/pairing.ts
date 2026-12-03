import {
  AccountId,
  DeviceId,
  PairingCreateRequest,
  type PairingCreateResponse,
} from "@liso/contracts";
import type { Hono } from "hono";
import { fail } from "../lib/errors.ts";
import { type AppEnv, accountStub, clientIp, parseJson, rateLimit } from "../lib/http.ts";

export function registerSocketRoutes(app: Hono<AppEnv>): void {
  /** New device opens a pairing session (PLAN §5.3). */
  app.post("/v1/pairing", async (c) => {
    const req = await parseJson(c, PairingCreateRequest);
    await rateLimit(c, "pairing", clientIp(c) ?? "unknown");
    const id = c.env.PAIRING.newUniqueId();
    const cf = (c.req.raw as unknown as { cf?: { country?: string; city?: string } }).cf;
    const res = await c.env.PAIRING.get(id).open(id.toString(), req, {
      country: cf?.country ?? null,
      city: cf?.city ?? null,
    });
    return c.json(res satisfies PairingCreateResponse, 201);
  });

  app.get("/v1/pairing/:pairing_id/ws", async (c) => {
    const raw = c.req.param("pairing_id");
    if (!/^[0-9a-f]{64}$/.test(raw)) fail("not_found", "unknown pairing session");
    if (c.req.header("Upgrade")?.toLowerCase() !== "websocket")
      fail("bad_request", "expected a websocket upgrade");
    await rateLimit(c, "pairing", clientIp(c) ?? "unknown");
    let id: DurableObjectId;
    try {
      id = c.env.PAIRING.idFromString(raw);
    } catch {
      fail("not_found", "unknown pairing session");
    }
    return c.env.PAIRING.get(id).fetch(c.req.raw);
  });

  /** Account socket: ids route the upgrade; the first message must be `auth` (no token in URL). */
  app.get("/v1/ws", async (c) => {
    if (c.req.header("Upgrade")?.toLowerCase() !== "websocket")
      fail("bad_request", "expected a websocket upgrade");
    const accountId = c.req.query("account_id") ?? "";
    const deviceId = c.req.query("device_id") ?? "";
    if (!AccountId.safeParse(accountId).success || !DeviceId.safeParse(deviceId).success) {
      fail("validation_failed", "account_id and device_id are required");
    }
    await rateLimit(c, "auth", `ws:${clientIp(c) ?? accountId}`);
    return accountStub(c.env, accountId).fetch(c.req.raw);
  });
}
