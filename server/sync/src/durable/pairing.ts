import { DurableObject } from "cloudflare:workers";
import {
  LIMITS,
  PairingClientMessage,
  type PairingCloseReason,
  type PairingCreateRequest,
  type PairingRole,
  type PairingServerMessage,
} from "@liso/contracts";
import type { Env } from "../env.ts";
import { systemClock } from "../hooks/clock.ts";
import { randomB64, requireSecret, timingSafeEqualStr, verifyAccessToken } from "../lib/crypto.ts";
import { toApiError } from "../lib/errors.ts";
import { rpcStub } from "../lib/rpc.ts";

interface PairingState {
  pairing_id: string;
  kem: "xwing";
  eph_pub: string;
  platform: PairingCreateRequest["platform"];
  device_name: string | null;
  country: string | null;
  city: string | null;
  secret: string;
  expires_at: number;
  attempts_left: number;
  verified: boolean;
  approver_account_id: string | null;
  closed: boolean;
}

interface Att {
  role: PairingRole | null;
}

/**
 * Ephemeral QR pairing relay (PLAN §5.3). The server never sees the code or the grant
 * plaintext; it relays messages, counts failed attempts and expires the session after 120 s.
 */
export class PairingDO extends DurableObject<Env> {
  protected clock = systemClock;

  private async state(): Promise<PairingState | null> {
    return (await this.ctx.storage.get<PairingState>("state")) ?? null;
  }

  async open(
    pairingId: string,
    req: PairingCreateRequest,
    location: { country: string | null; city: string | null },
  ): Promise<{ pairing_id: string; secret: string; expires_at: number }> {
    if (await this.state()) throw new Error("pairing session already exists");
    const expiresAt = this.clock.now() + LIMITS.pairingSeconds * 1000;
    const st: PairingState = {
      pairing_id: pairingId,
      kem: req.kem,
      eph_pub: req.eph_pub,
      platform: req.platform,
      device_name: req.device_name ?? null,
      country: location.country,
      city: location.city,
      secret: randomB64(32),
      expires_at: expiresAt,
      attempts_left: LIMITS.pairingMaxAttempts,
      verified: false,
      approver_account_id: null,
      closed: false,
    };
    await this.ctx.storage.put("state", st);
    await this.ctx.storage.setAlarm(expiresAt);
    return { pairing_id: pairingId, secret: st.secret, expires_at: expiresAt };
  }

  async fetch(request: Request): Promise<Response> {
    if (request.headers.get("Upgrade")?.toLowerCase() !== "websocket") {
      return new Response("expected websocket", { status: 426 });
    }
    const st = await this.state();
    if (!st || st.closed || st.expires_at <= this.clock.now()) {
      return Response.json(
        { error: { code: "pairing_expired", message: "pairing session expired" } },
        { status: 410 },
      );
    }
    const pair = new WebSocketPair();
    this.ctx.acceptWebSocket(pair[1]);
    pair[1].serializeAttachment({ role: null } satisfies Att);
    return new Response(null, { status: 101, webSocket: pair[0] });
  }

  private send(ws: WebSocket, msg: PairingServerMessage): void {
    try {
      ws.send(JSON.stringify(msg));
    } catch {}
  }

  private byRole(role: PairingRole): WebSocket[] {
    return this.ctx
      .getWebSockets()
      .filter((ws) => (ws.deserializeAttachment() as Att | null)?.role === role);
  }

  private async closeAll(reason: PairingCloseReason): Promise<void> {
    for (const ws of this.ctx.getWebSockets()) {
      this.send(ws, { type: "closed", reason });
      try {
        ws.close(1000, reason);
      } catch {}
    }
    await this.ctx.storage.deleteAlarm();
    await this.ctx.storage.deleteAll();
  }

  async webSocketMessage(ws: WebSocket, raw: string | ArrayBuffer): Promise<void> {
    const st = await this.state();
    if (!st || st.closed || st.expires_at <= this.clock.now()) {
      this.send(ws, { type: "error", code: "pairing_expired", message: "pairing session expired" });
      ws.close(1000, "expired");
      return;
    }
    let msg: PairingClientMessage;
    try {
      msg = PairingClientMessage.parse(
        JSON.parse(typeof raw === "string" ? raw : new TextDecoder().decode(raw)),
      );
    } catch {
      this.send(ws, { type: "error", code: "bad_request", message: "malformed message" });
      return;
    }
    const att = ws.deserializeAttachment() as Att;

    if (msg.type === "ping") return this.send(ws, { type: "pong" });
    if (msg.type === "cancel" && att.role) return this.closeAll("cancelled");

    if (!att.role) {
      if (msg.type === "hello_new") {
        if (!timingSafeEqualStr(msg.secret, st.secret)) {
          this.send(ws, { type: "error", code: "unauthorized", message: "bad pairing secret" });
          ws.close(4401, "bad secret");
          return;
        }
        for (const old of this.byRole("new")) {
          this.send(old, { type: "closed", reason: "replaced" });
          old.close(1000, "replaced");
        }
        ws.serializeAttachment({ role: "new" } satisfies Att);
        this.send(ws, { type: "hello_ok", role: "new", expires_at: st.expires_at });
        if (this.byRole("approver").length) this.send(ws, { type: "approver_joined" });
        return;
      }
      if (msg.type === "hello_approver") {
        try {
          const claims = await verifyAccessToken(
            requireSecret(this.env.TOKEN_SECRET),
            msg.token,
            this.clock.now(),
          );
          const active = await rpcStub(
            this.env.ACCOUNT.get(this.env.ACCOUNT.idFromName(claims.a)),
          ).isDeviceActive(claims.d);
          if (!active) throw new Error("device inactive");
          if (st.approver_account_id && st.approver_account_id !== claims.a)
            throw new Error("another approver");
          if (this.byRole("approver").length) throw new Error("approver already connected");
          st.approver_account_id = claims.a;
          await this.ctx.storage.put("state", st);
        } catch (err) {
          const api = toApiError(err);
          this.send(ws, {
            type: "error",
            code: api?.code ?? "unauthorized",
            message: "approver not allowed",
          });
          ws.close(4401, "unauthorized");
          return;
        }
        ws.serializeAttachment({ role: "approver" } satisfies Att);
        this.send(ws, { type: "hello_ok", role: "approver", expires_at: st.expires_at });
        this.send(ws, {
          type: "peer_info",
          pairing_id: st.pairing_id,
          kem: st.kem,
          eph_pub: st.eph_pub,
          platform: st.platform,
          device_name: st.device_name,
          country: st.country,
          city: st.city,
        });
        for (const n of this.byRole("new")) this.send(n, { type: "approver_joined" });
        return;
      }
      this.send(ws, { type: "error", code: "unauthorized", message: "say hello first" });
      return;
    }

    if (att.role === "new" && msg.type === "code_proof") {
      if (st.verified) return;
      const approvers = this.byRole("approver");
      if (!approvers.length) {
        this.send(ws, { type: "error", code: "conflict", message: "no approver connected" });
        return;
      }
      for (const a of approvers) this.send(a, msg);
      return;
    }

    if (att.role === "approver" && msg.type === "code_result") {
      if (st.verified) return;
      if (msg.ok) {
        st.verified = true;
      } else {
        st.attempts_left -= 1;
      }
      await this.ctx.storage.put("state", st);
      const verdict = {
        type: "code_verdict" as const,
        ok: msg.ok,
        attempts_left: st.attempts_left,
      };
      for (const w of this.ctx.getWebSockets()) {
        if ((w.deserializeAttachment() as Att | null)?.role) this.send(w, verdict);
      }
      if (!msg.ok && st.attempts_left <= 0) await this.closeAll("attempts_exhausted");
      return;
    }

    if (att.role === "approver" && msg.type === "grant") {
      if (!st.verified) {
        this.send(ws, { type: "error", code: "forbidden", message: "code not verified" });
        return;
      }
      const targets = this.byRole("new");
      if (!targets.length) {
        this.send(ws, { type: "error", code: "conflict", message: "new device disconnected" });
        return;
      }
      for (const n of targets) this.send(n, msg);
      await this.closeAll("completed");
      return;
    }

    this.send(ws, {
      type: "error",
      code: "bad_request",
      message: `unexpected ${msg.type} from ${att.role}`,
    });
  }

  async webSocketClose(ws: WebSocket, code: number, reason: string): Promise<void> {
    try {
      ws.close(code, reason);
    } catch {}
  }

  async alarm(): Promise<void> {
    for (const ws of this.ctx.getWebSockets()) {
      this.send(ws, { type: "closed", reason: "expired" });
      try {
        ws.close(1000, "expired");
      } catch {}
    }
    await this.ctx.storage.deleteAll();
  }
}
