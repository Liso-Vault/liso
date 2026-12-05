import type { PushEnvironment, PushProvider, WebPushKeys } from "@liso/contracts";
import type { Env } from "../env.ts";

/**
 * Where a wake-up goes: one device's push registration (`PUT /v1/devices/:id/push`). `token` is
 * set for APNs and FCM, `endpoint` for UnifiedPush and Web Push (plus `keys` for Web Push), and
 * `env` for APNs.
 */
export interface PushTarget {
  device_id: string;
  provider: PushProvider;
  token?: string;
  endpoint?: string;
  keys?: WebPushKeys;
  env?: PushEnvironment;
}

/**
 * The only thing a push ever carries (approvals plan A6): a type and the approval id.
 * - `aa`: "an agent approval is waiting". The device fetches and decrypts the request itself
 *   after unlock.
 * - `ac`: "that approval is closed" (answered elsewhere, cancelled or expired). A silent
 *   wake-up: the device removes the approval's notification. Sent only to devices that got an
 *   `aa` push for it and have no live socket (approvals plan §6.5).
 */
export type PushPayloadType = "aa" | "ac";

export interface PushPayload {
  t: PushPayloadType;
  id: string;
}

/**
 * What a send did. `invalid_token` means the provider said the registration is gone (APNs 410,
 * FCM 404 `UNREGISTERED`, Web Push 404/410): the AccountDO deletes that registration.
 */
export type PushResult =
  | { status: "sent" }
  | { status: "skipped"; reason: string }
  | { status: "invalid_token" }
  | { status: "failed"; reason: string };

/**
 * Push delivery for agent approvals (approvals plan A11, §6.5). The open server ships
 * `SocketOnlyPushHook`, so self-hosted servers deliver approvals over live sockets only. Liso
 * Cloud supplies a hook that sends APNs, FCM and Web Push wake-ups.
 *
 * A deployment plugs its hook in twice, from one factory: `createSyncApp({ push })` (so
 * `GET /v1/meta` reports the providers) and an `AccountDO` subclass overriding `pushHook()` (the
 * object that sends).
 */
export interface PushHook {
  /** Providers this deployment can deliver through; always includes `socket`. */
  providers(): PushProvider[];
  /** Sends one wake-up. Must not throw; report failures in the result. */
  send(target: PushTarget, payload: PushPayload): Promise<PushResult>;
}

export type PushHookFactory = (env: Env) => PushHook;

/** The open default: no push providers, live sockets only. */
export class SocketOnlyPushHook implements PushHook {
  providers(): PushProvider[] {
    return ["socket"];
  }
  async send(): Promise<PushResult> {
    return { status: "skipped", reason: "no push providers on this server" };
  }
}

export const socketOnlyPushHook: PushHookFactory = () => new SocketOnlyPushHook();
