// SPDX-License-Identifier: AGPL-3.0-only
/** Non-secret extension preferences, kept in `storage.local`. */
import { browser } from "wxt/browser";

export const LISO_CLOUD_URL = "https://api.lisovault.com";

export type Theme = "system" | "light" | "dark";

export interface Settings {
  serverMode: "cloud" | "self";
  /** Self-hosted server base URL (used when `serverMode` is `self`). */
  selfHostedUrl: string;
  /** Minutes of inactivity before the vault locks; 0 = only when the browser closes. */
  autoLockMinutes: number;
  /** Seconds before a copied secret is cleared; 0 = never. */
  clipboardClearSeconds: number;
  theme: Theme;
  inlineMenu: boolean;
  offerSave: boolean;
  totpAutoCopy: boolean;
  passkeyProvider: boolean;
  neverSave: string[];
}

export const AUTO_LOCK_CHOICES = [1, 5, 15, 30, 60, 240, 0] as const;
export const CLIPBOARD_CHOICES = [15, 30, 60, 0] as const;

export const DEFAULT_SETTINGS: Settings = {
  serverMode: "cloud",
  selfHostedUrl: "",
  autoLockMinutes: 15,
  clipboardClearSeconds: 30,
  theme: "system",
  inlineMenu: true,
  offerSave: true,
  totpAutoCopy: true,
  passkeyProvider: true,
  neverSave: [],
};

const KEY = "liso.settings";

/** Validates a stored or incoming patch; unknown keys and bad values are dropped. */
export function sanitizeSettings(raw: unknown, base: Settings = DEFAULT_SETTINGS): Settings {
  const out: Settings = { ...base, neverSave: [...base.neverSave] };
  if (!raw || typeof raw !== "object") return out;
  const r = raw as Record<string, unknown>;
  if (r.serverMode === "cloud" || r.serverMode === "self") out.serverMode = r.serverMode;
  if (typeof r.selfHostedUrl === "string" && r.selfHostedUrl.length <= 2048)
    out.selfHostedUrl = r.selfHostedUrl.trim();
  if (AUTO_LOCK_CHOICES.includes(r.autoLockMinutes as never))
    out.autoLockMinutes = r.autoLockMinutes as number;
  if (CLIPBOARD_CHOICES.includes(r.clipboardClearSeconds as never))
    out.clipboardClearSeconds = r.clipboardClearSeconds as number;
  if (r.theme === "system" || r.theme === "light" || r.theme === "dark") out.theme = r.theme;
  for (const k of ["inlineMenu", "offerSave", "totpAutoCopy", "passkeyProvider"] as const)
    if (typeof r[k] === "boolean") out[k] = r[k] as boolean;
  if (Array.isArray(r.neverSave))
    out.neverSave = r.neverSave
      .filter((s): s is string => typeof s === "string" && s.length < 254)
      .slice(0, 500);
  return out;
}

/**
 * Validates a server URL: https anywhere, http only on loopback (local dev servers).
 * Returns the normalized origin + path without a trailing slash, or null.
 */
export function normalizeServerInput(raw: string): string | null {
  let u: URL;
  try {
    u = new URL(raw.trim());
  } catch {
    return null;
  }
  const loopback = u.hostname === "localhost" || u.hostname === "127.0.0.1";
  if (u.protocol !== "https:" && !(u.protocol === "http:" && loopback)) return null;
  if (u.username || u.password || u.search || u.hash) return null;
  return `${u.origin}${u.pathname}`.replace(/\/+$/, "");
}

export function serverUrlOf(s: Settings): string {
  return s.serverMode === "self" ? (normalizeServerInput(s.selfHostedUrl) ?? "") : LISO_CLOUD_URL;
}

export async function loadSettings(): Promise<Settings> {
  const got = await browser.storage.local.get(KEY);
  return sanitizeSettings(got[KEY]);
}

export async function saveSettings(patch: Partial<Settings>): Promise<Settings> {
  const next = sanitizeSettings(patch, await loadSettings());
  await browser.storage.local.set({ [KEY]: next });
  return next;
}
