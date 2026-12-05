// SPDX-License-Identifier: AGPL-3.0-only
/**
 * Desktop <-> Extension biometric unlock bridge via Native Messaging.
 *
 * Talks to the `com.liso.app.bridge` native messaging host installed by Liso Desktop.
 * Gracefully degrades when native messaging is unsupported or the host is not installed.
 * Never logs key material or secrets.
 */
import { browser } from "wxt/browser";

export const DESKTOP_BRIDGE_HOST = "com.liso.app.bridge";

export interface NativeMessagingRuntime {
  sendNativeMessage?:
    | ((application: string, message: Record<string, unknown>) => Promise<unknown> | undefined)
    | ((
        application: string,
        message: Record<string, unknown>,
        callback: (response: unknown) => void,
      ) => void);
}

export interface DesktopUnlockSuccess {
  ok: true;
  /** base64url-encoded 32-byte Account Master Key (preferred). */
  amk?: string;
  /** Optional master password fallback. */
  password?: string;
}

export interface DesktopUnlockFailure {
  ok: false;
  /** False when native messaging is unavailable or the desktop host is not installed. */
  available: boolean;
  error: string;
}

export type DesktopUnlockResponse = DesktopUnlockSuccess | DesktopUnlockFailure;

function defaultRuntime(): NativeMessagingRuntime | null {
  // Prefer WXT's promisified `browser.runtime.sendNativeMessage` when exposed.
  const wxtRuntime = browser.runtime as unknown as NativeMessagingRuntime | undefined;
  if (typeof wxtRuntime?.sendNativeMessage === "function") return wxtRuntime;
  const chromeRuntime = (globalThis as { chrome?: { runtime?: NativeMessagingRuntime } }).chrome
    ?.runtime;
  if (typeof chromeRuntime?.sendNativeMessage === "function") return chromeRuntime;
  return null;
}

/** True when the browser exposes `runtime.sendNativeMessage`. */
export function hasNativeMessagingApi(
  runtime: NativeMessagingRuntime | null = defaultRuntime(),
): boolean {
  return typeof runtime?.sendNativeMessage === "function";
}

/**
 * Checks whether the optional `nativeMessaging` permission is granted (and optionally requests
 * it when called from a user gesture).
 */
export async function ensureNativeMessagingPermission(requestIfMissing = false): Promise<boolean> {
  const perms = browser.permissions;
  if (!perms || typeof perms.contains !== "function") return hasNativeMessagingApi();
  try {
    if (await perms.contains({ permissions: ["nativeMessaging"] })) return true;
    if (!requestIfMissing || typeof perms.request !== "function") return false;
    return await perms.request({ permissions: ["nativeMessaging"] });
  } catch {
    return false;
  }
}

/**
 * Whether the optional `nativeMessaging` permission is granted; null when the browser has no
 * permissions API (the permission is then not optional there).
 */
export async function nativeMessagingGranted(): Promise<boolean | null> {
  const perms = browser.permissions;
  if (!perms || typeof perms.contains !== "function") return null;
  try {
    return await perms.contains({ permissions: ["nativeMessaging"] });
  } catch {
    return null;
  }
}

/**
 * Requests `nativeMessaging`. Call it first thing in a click handler, before any await: Firefox
 * only honours a permission request made synchronously inside the user gesture.
 */
export function requestNativeMessaging(): Promise<boolean> {
  const perms = browser.permissions;
  if (!perms || typeof perms.request !== "function") {
    return Promise.resolve(hasNativeMessagingApi());
  }
  try {
    return Promise.resolve(perms.request({ permissions: ["nativeMessaging"] })).catch(() => false);
  } catch {
    return Promise.resolve(false);
  }
}

/**
 * Invokes `runtime.sendNativeMessage` exactly ONCE, supporting both Promise-returning
 * (WebExtension / Chrome MV3) and 3-argument callback-style runtimes.
 */
function sendNative(
  runtime: NativeMessagingRuntime,
  host: string,
  payload: Record<string, unknown>,
): Promise<unknown> {
  const fn = runtime.sendNativeMessage;
  if (typeof fn !== "function") {
    return Promise.reject(new Error("desktop_unavailable"));
  }
  // Callback-style API explicitly declares a 3rd callback parameter.
  if (fn.length >= 3) {
    return new Promise((resolve, reject) => {
      try {
        (fn as (app: string, msg: Record<string, unknown>, cb: (res: unknown) => void) => void)(
          host,
          payload,
          (res) => {
            const lastError = (
              globalThis as { chrome?: { runtime?: { lastError?: { message?: string } } } }
            ).chrome?.runtime?.lastError;
            if (lastError) reject(new Error(lastError.message ?? "desktop_unavailable"));
            else resolve(res);
          },
        );
      } catch (err) {
        reject(err);
      }
    });
  }
  try {
    const result = (
      fn as (app: string, msg: Record<string, unknown>) => Promise<unknown> | undefined
    )(host, payload);
    return Promise.resolve(result);
  } catch (err) {
    return Promise.reject(err);
  }
}

function isUnavailableError(err: unknown): boolean {
  const msg = String((err as { message?: unknown })?.message ?? err ?? "").toLowerCase();
  return (
    msg.includes("not found") ||
    msg.includes("not installed") ||
    msg.includes("specified native messaging host") ||
    msg.includes("forbidden") ||
    msg.includes("permission") ||
    msg.includes("unavailable") ||
    msg.includes("disconnected")
  );
}

/**
 * Requests biometric unlock from Liso Desktop via Native Messaging.
 * Never throws: returns a structured failure if the host is missing or the user cancels.
 */
export async function requestDesktopUnlock(
  runtime: NativeMessagingRuntime | null = defaultRuntime(),
): Promise<DesktopUnlockResponse> {
  if (!runtime || typeof runtime.sendNativeMessage !== "function") {
    return { ok: false, available: false, error: "desktop_unavailable" };
  }
  let raw: unknown;
  try {
    raw = await sendNative(runtime, DESKTOP_BRIDGE_HOST, {
      op: "unlock_request",
      origin: "extension",
    });
  } catch (err) {
    return {
      ok: false,
      available: !isUnavailableError(err),
      error: isUnavailableError(err) ? "desktop_unavailable" : "desktop_unlock_failed",
    };
  }
  if (!raw || typeof raw !== "object") {
    return { ok: false, available: true, error: "desktop_unlock_failed" };
  }
  const r = raw as Record<string, unknown>;
  if (r.ok === true) {
    const amk = typeof r.amk === "string" && r.amk.length > 0 ? r.amk : undefined;
    const password =
      typeof r.password === "string" && r.password.length > 0 ? r.password : undefined;
    if (amk || password) {
      return {
        ok: true,
        ...(amk ? { amk } : {}),
        ...(password ? { password } : {}),
      };
    }
    return { ok: false, available: true, error: "desktop_unlock_failed" };
  }
  const errCode = typeof r.error === "string" && r.error ? r.error : "desktop_unlock_failed";
  return { ok: false, available: true, error: errCode };
}

/** Checks whether the desktop native messaging bridge responds to a ping. */
export async function checkDesktopBridgeAvailable(
  runtime: NativeMessagingRuntime | null = defaultRuntime(),
): Promise<boolean> {
  if (!runtime || typeof runtime.sendNativeMessage !== "function") return false;
  try {
    const raw = await sendNative(runtime, DESKTOP_BRIDGE_HOST, {
      op: "ping",
      origin: "extension",
    });
    return !!raw && typeof raw === "object" && (raw as { ok?: unknown }).ok === true;
  } catch {
    return false;
  }
}
