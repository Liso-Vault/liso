import {
  AccountId,
  DeviceId,
  PairingCreateRequest,
  type PairingCreateResponse,
  type PairingOfferResponse,
  WS_CLOSE,
  WsClientMessage,
} from "@liso/contracts";
import type { Hono } from "hono";
import { AUTH_TIMEOUT_MS } from "../durable/account.ts";
import { requireSecret, verifyAccessToken } from "../lib/crypto.ts";
import { ApiError, fail, toApiError } from "../lib/errors.ts";
import { encodeNetworkHeader, NETWORK_HEADER, observeNetwork } from "../lib/network.ts";
import {
  type AppEnv,
  accountStub,
  type Ctx,
  clientIp,
  parseJson,
  rateLimit,
  requireAuth,
} from "../lib/http.ts";

/**
 * S4b: an account socket for an `account_id` that does not exist. Held by the Worker (S14: no
 * AccountDO is created), it upgrades and then fails `auth` exactly as AccountDO.webSocketMessage
 * does for an existing account with a bad token or unknown device: same frames, same close codes,
 * same timeout. The token is still verified, so the failure is not a shortcut.
 */
function unknownAccountSocket(c: Ctx, accountId: string, deviceId: string): Response {
  const pair = new WebSocketPair();
  const [client, server] = [pair[0], pair[1]];
  server.accept();
  let done = false;
  const close = (code: number, reason: string) => {
    if (done) return;
    done = true;
    clearTimeout(timer);
    try {
      server.close(code, reason);
    } catch {}
  };
  const send = (msg: unknown) => {
    try {
      server.send(JSON.stringify(msg));
    } catch {}
  };
  const timer = setTimeout(() => close(WS_CLOSE.authFailed, "auth timeout"), AUTH_TIMEOUT_MS);
  const onMessage = async (event: MessageEvent) => {
    if (done) return;
    let parsed: WsClientMessage;
    try {
      const data = event.data;
      parsed = WsClientMessage.parse(
        JSON.parse(typeof data === "string" ? data : new TextDecoder().decode(data)),
      );
    } catch {
      send({ type: "error", code: "bad_request", message: "malformed message" });
      close(WS_CLOSE.badMessage, "malformed message");
      return;
    }
    if (parsed.type !== "auth") {
      close(WS_CLOSE.authFailed, "first message must be auth");
      return;
    }
    try {
      const claims = await verifyAccessToken(
        requireSecret(c.env.TOKEN_SECRET),
        parsed.token,
        c.var.deps.clock.now(),
      );
      if (claims.a !== accountId || claims.d !== deviceId)
        fail("unauthorized", "token does not match socket");
      fail("unauthorized", "unknown device");
    } catch (err) {
      const api = toApiError(err) ?? new ApiError("unauthorized", "auth failed");
      send({ type: "error", code: api.code, message: api.publicMessage });
      close(WS_CLOSE.authFailed, "auth failed");
    }
  };
  server.addEventListener("message", (event) => {
    void onMessage(event);
  });
  server.addEventListener("close", () => close(1000, "closed"));
  server.addEventListener("error", () => close(1011, "error"));
  return new Response(null, { status: 101, webSocket: client });
}

export function registerSocketRoutes(app: Hono<AppEnv>): void {
  /** New device opens a pairing session (PLAN §5.3). */
  app.post("/v1/pairing", async (c) => {
    await rateLimit(c, "pairing", clientIp(c) ?? "unknown");
    const req = await parseJson(c, PairingCreateRequest);
    if (req.kem !== "xwing" || req.eph_pub.length !== 1622) {
      fail("validation_failed", "pairing requires xwing and a 1622-char eph_pub");
    }
    const id = c.env.PAIRING.newUniqueId();
    const cf = (c.req.raw as unknown as { cf?: { country?: string; city?: string } }).cf;
    const res = await c.env.PAIRING.get(id).open(id.toString(), req, {
      country: cf?.country ?? null,
      city: cf?.city ?? null,
    });
    return c.json(res satisfies PairingCreateResponse, 201);
  });

  /** Signed-in approver opens an offer pairing session (SPEC §15.7, reverse QR). */
  app.post("/v1/pairing/offer", async (c) => {
    const caller = await requireAuth(c);
    await rateLimit(c, "pairing", clientIp(c) ?? caller.accountId);
    const id = c.env.PAIRING.newUniqueId();
    const res = await c.env.PAIRING.get(id).openOffer(id.toString(), caller.accountId);
    return c.json(res satisfies PairingOfferResponse, 201);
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
    // S14: check D1 before instantiating AccountDO.
    const exists = await c.env.DB.prepare("SELECT 1 AS ok FROM accounts WHERE account_id = ?")
      .bind(accountId)
      .first<{ ok: number }>();
    // S4b: an unknown account upgrades and fails auth like a bad token on a real one.
    if (!exists) return unknownAccountSocket(c, accountId, deviceId);
    // Overwrite (never trust) a client-sent network header; the DO records it on socket auth.
    const forwarded = new Request(c.req.raw);
    const net = observeNetwork(c.req.raw);
    if (net) forwarded.headers.set(NETWORK_HEADER, encodeNetworkHeader(net));
    else forwarded.headers.delete(NETWORK_HEADER);
    return accountStub(c.env, accountId).fetch(forwarded);
  });
}
