// SPDX-License-Identifier: Apache-2.0
// What a device reports about itself on the account's Devices screen: the same encrypted
// settings-record pref the Dart SDK writes (`device.<device_id>`, RECORDS.md). Only the
// account's own devices can read it.
import { RECORD_SCHEMA_VERSIONS, type SettingsRecord, SINGLETON_RECORD_IDS } from "@liso/contracts";
import type { LisoVault } from "../engine.js";

export const DEVICE_DETAILS_PREF_PREFIX = "device.";

export interface DeviceDetails {
  model?: string | undefined;
  manufacturer?: string | undefined;
  os?: string | undefined;
  os_version?: string | undefined;
  app_version?: string | undefined;
  app_build?: string | undefined;
  browser?: string | undefined;
  browser_version?: string | undefined;
  form_factor?: string | undefined;
  locale?: string | undefined;
  time_zone?: string | undefined;
  hostname?: string | undefined;
  added_via?: "created" | "pairing" | "recovery" | undefined;
}

const KEYS: (keyof DeviceDetails)[] = [
  "model",
  "manufacturer",
  "os",
  "os_version",
  "app_version",
  "app_build",
  "browser",
  "browser_version",
  "form_factor",
  "locale",
  "time_zone",
  "hostname",
  "added_via",
];

/** Trimmed, capped (128 chars) fields in a fixed order, without empty ones. */
export function normalizeDeviceDetails(d: DeviceDetails): Record<string, unknown> {
  const out: Record<string, unknown> = { v: 1 };
  for (const k of KEYS) {
    const v = d[k];
    if (typeof v !== "string") continue;
    const t = v.trim().slice(0, 128);
    if (t) out[k] = t;
  }
  return out;
}

function major(v: string | undefined): string | undefined {
  if (!v) return undefined;
  const p = v.split(".");
  return p.length > 1 ? `${p[0]}.${p[1]}` : p[0];
}

const BROWSERS: [string, RegExp][] = [
  ["Edge", /Edg(?:e|A|iOS)?\/([\d.]+)/],
  ["Opera", /(?:OPR|Opera)\/([\d.]+)/],
  ["Samsung Internet", /SamsungBrowser\/([\d.]+)/],
  ["Firefox", /Firefox\/([\d.]+)/],
  ["Chrome", /(?:Chrome|CriOS)\/([\d.]+)/],
  ["Safari", /Version\/([\d.]+).*Safari/],
];

function userAgentOs(ua: string): { os?: string; os_version?: string } {
  const ios = /(?:iPhone|CPU) OS ([\d_]+)/.exec(ua)?.[1];
  if (ios)
    return { os: ua.includes("iPad") ? "iPadOS" : "iOS", os_version: ios.replaceAll("_", ".") };
  const android = /Android ([\d.]+)/.exec(ua)?.[1];
  if (android) return { os: "Android", os_version: android };
  const mac = /Mac OS X ([\d_.]+)/.exec(ua)?.[1];
  if (mac) return { os: "macOS", os_version: mac.replaceAll("_", ".") };
  if (ua.includes("Windows NT")) return { os: "Windows" };
  if (ua.includes("CrOS")) return { os: "ChromeOS" };
  if (ua.includes("Linux")) return { os: "Linux" };
  return {};
}

/** Browser, browser version and OS from a user agent (the OS version is a hint; browsers freeze it). */
export function browserDeviceDetails(ua: string): DeviceDetails {
  const out: DeviceDetails = {};
  for (const [name, re] of BROWSERS) {
    const version = re.exec(ua)?.[1];
    if (!version) continue;
    out.browser = name;
    const v = major(version);
    if (v) out.browser_version = v;
    break;
  }
  return { ...out, ...userAgentOs(ua) };
}

function sameContent(a: unknown, b: Record<string, unknown>): boolean {
  if (!a || typeof a !== "object") return false;
  const { updated_at: _, ...rest } = a as Record<string, unknown>;
  const ka = Object.keys(rest).sort();
  const kb = Object.keys(b).sort();
  return ka.length === kb.length && ka.every((k, i) => k === kb[i] && rest[k] === b[k]);
}

/**
 * Writes this device's details to the personal vault's settings record when they changed.
 * Keeps an `added_via` already stored. Returns whether it wrote.
 */
export async function publishDeviceDetails(
  vault: LisoVault,
  details: DeviceDetails,
  now: () => number = Date.now,
): Promise<boolean> {
  const deviceId = vault.deviceId;
  if (!vault.isUnlocked || !deviceId) return false;
  const vaultId = await vault.personalVaultId();
  if (!vaultId) return false;
  const rec = vault.get(vaultId, SINGLETON_RECORD_IDS.settings);
  const cur = rec?.payload?.type === "settings" ? (rec.payload as SettingsRecord) : null;
  const key = `${DEVICE_DETAILS_PREF_PREFIX}${deviceId}`;
  const prev = cur?.prefs[key] as Record<string, unknown> | undefined;
  const next = normalizeDeviceDetails({
    ...details,
    ...(details.added_via
      ? {}
      : typeof prev?.added_via === "string"
        ? { added_via: prev.added_via as DeviceDetails["added_via"] }
        : {}),
  });
  if (sameContent(prev, next)) return false;
  const t = now();
  const payload: SettingsRecord = {
    type: "settings",
    schema: cur?.schema ?? RECORD_SCHEMA_VERSIONS.settings,
    generator: cur?.generator ?? {
      mode: "password",
      length: 20,
      uppercase: true,
      lowercase: true,
      digits: true,
      symbols: true,
      avoid_ambiguous: true,
      words: 5,
      separator: "-",
    },
    autolock_seconds: cur?.autolock_seconds ?? 300,
    clipboard_clear_seconds: cur?.clipboard_clear_seconds ?? 30,
    prefs: { ...(cur?.prefs ?? {}), [key]: { ...next, updated_at: t } },
    updated_at: t,
    ...(cur?.conflicts ? { conflicts: cur.conflicts } : {}),
  };
  await vault.put(vaultId, payload, SINGLETON_RECORD_IDS.settings);
  return true;
}
