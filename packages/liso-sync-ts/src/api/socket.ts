// SPDX-License-Identifier: Apache-2.0
import { type AccountEvent, WS_CLOSE, WsServerMessage } from "@liso/contracts";
import { Emitter } from "../util.js";
import type { ApiClient } from "./client.js";

/** The subset of the WHATWG WebSocket the engine needs (browser, Node 22+, workerd). */
export interface WebSocketLike {
  readonly readyState: number;
  send(data: string): void;
  close(code?: number, reason?: string): void;
  addEventListener(type: "open", fn: () => void): void;
  addEventListener(type: "message", fn: (e: { data: unknown }) => void): void;
  addEventListener(type: "close", fn: (e: { code: number; reason: string }) => void): void;
  addEventListener(type: "error", fn: (e: unknown) => void): void;
}

export type WebSocketFactory = (url: string) => WebSocketLike;

export function defaultWebSocketFactory(): WebSocketFactory {
  const WS = (globalThis as { WebSocket?: new (url: string) => WebSocketLike }).WebSocket;
  if (!WS) throw new Error("no WebSocket available; pass a WebSocketFactory");
  return (url) => new WS(url);
}

export interface AccountSocketEvents extends Record<string, unknown> {
  /** Authenticated (after every (re)connect). Catch up with `/changes` here. */
  open: undefined;
  event: AccountEvent;
  /** Socket closed; `willReconnect` false for revocation, deletion or `stop()`. */
  close: { code: number; reason: string; willReconnect: boolean };
  /** The server closed with 4001 or sent `device_revoked` for this device. */
  revoked: { deviceId: string };
  accountDeleted: undefined;
  error: unknown;
}

export interface AccountSocketOptions {
  api: ApiClient;
  accountId: string;
  deviceId: string;
  webSocket?: WebSocketFactory;
  /** Keep-alive ping interval (default 20 s, which also keeps Chrome MV3 workers alive). */
  pingIntervalMs?: number;
  /** Reconnect backoff bounds (default 1 s → 60 s, with jitter). */
  minBackoffMs?: number;
  maxBackoffMs?: number;
}

/**
 * The device's single account WebSocket (PLAN §6.3): authenticates with the first message,
 * pings, and reconnects with exponential backoff until `stop()`, revocation or deletion.
 */
export class AccountSocket extends Emitter<AccountSocketEvents> {
  private ws: WebSocketLike | null = null;
  private stopped = true;
  private authed = false;
  private attempt = 0;
  private pingTimer: ReturnType<typeof setInterval> | null = null;
  private retryTimer: ReturnType<typeof setTimeout> | null = null;
  private readonly factory: WebSocketFactory;
  private revokedEmitted = false;

  constructor(private readonly opts: AccountSocketOptions) {
    super();
    this.factory = opts.webSocket ?? defaultWebSocketFactory();
  }

  get connected(): boolean {
    return this.authed;
  }

  start(): void {
    if (!this.stopped) return;
    this.stopped = false;
    this.attempt = 0;
    void this.connect();
  }

  stop(): void {
    this.stopped = true;
    this.clearTimers();
    const ws = this.ws;
    this.ws = null;
    this.authed = false;
    if (ws) {
      try {
        ws.close(1000, "client stop");
      } catch {}
    }
  }

  private clearTimers(): void {
    if (this.pingTimer) clearInterval(this.pingTimer);
    if (this.retryTimer) clearTimeout(this.retryTimer);
    this.pingTimer = null;
    this.retryTimer = null;
  }

  private scheduleReconnect(): void {
    if (this.stopped) return;
    const min = this.opts.minBackoffMs ?? 1000;
    const max = this.opts.maxBackoffMs ?? 60_000;
    const base = Math.min(max, min * 2 ** this.attempt);
    const delay = base / 2 + Math.random() * (base / 2);
    this.attempt++;
    this.retryTimer = setTimeout(() => void this.connect(), delay);
  }

  private async connect(): Promise<void> {
    if (this.stopped) return;
    let token: string;
    try {
      token = await this.opts.api.accessToken();
    } catch (err) {
      this.emit("error", err);
      const code = (err as { code?: string }).code;
      if (code === "device_revoked") {
        this.markRevoked();
        return;
      }
      this.scheduleReconnect();
      return;
    }
    if (this.stopped) return;
    let ws: WebSocketLike;
    try {
      ws = this.factory(this.opts.api.accountSocketUrl(this.opts.accountId, this.opts.deviceId));
    } catch (err) {
      this.emit("error", err);
      this.scheduleReconnect();
      return;
    }
    this.ws = ws;
    ws.addEventListener("open", () => {
      ws.send(JSON.stringify({ type: "auth", token }));
    });
    ws.addEventListener("message", (e) => {
      if (ws !== this.ws) return;
      let msg: WsServerMessage;
      try {
        const text =
          typeof e.data === "string" ? e.data : new TextDecoder().decode(e.data as ArrayBuffer);
        msg = WsServerMessage.parse(JSON.parse(text));
      } catch (err) {
        this.emit("error", err);
        return;
      }
      this.onMessage(msg);
    });
    ws.addEventListener("error", (e) => {
      if (ws === this.ws) this.emit("error", e);
    });
    ws.addEventListener("close", (e) => {
      if (ws !== this.ws) return;
      this.ws = null;
      this.authed = false;
      if (this.pingTimer) clearInterval(this.pingTimer);
      this.pingTimer = null;
      const terminal =
        e.code === WS_CLOSE.deviceRevoked || e.code === WS_CLOSE.accountDeleted || this.stopped;
      if (e.code === WS_CLOSE.deviceRevoked) {
        this.markRevoked();
      } else if (e.code === WS_CLOSE.accountDeleted) {
        this.stopped = true;
        this.emit("accountDeleted", undefined);
      }
      this.emit("close", { code: e.code, reason: e.reason, willReconnect: !terminal });
      if (!terminal) this.scheduleReconnect();
    });
  }

  private markRevoked(): void {
    this.stopped = true;
    if (this.revokedEmitted) return;
    this.revokedEmitted = true;
    this.emit("revoked", { deviceId: this.opts.deviceId });
  }

  private onMessage(msg: WsServerMessage): void {
    switch (msg.type) {
      case "auth_ok": {
        this.authed = true;
        this.attempt = 0;
        const every = this.opts.pingIntervalMs ?? 20_000;
        this.pingTimer = setInterval(() => {
          try {
            this.ws?.send(JSON.stringify({ type: "ping" }));
          } catch {}
        }, every);
        this.emit("open", undefined);
        return;
      }
      case "pong":
        return;
      case "error":
        this.emit("error", msg);
        return;
      case "device_revoked":
        if (msg.device_id === this.opts.deviceId) this.markRevoked();
        this.emit("event", msg);
        return;
      default:
        this.emit("event", msg);
    }
  }
}
