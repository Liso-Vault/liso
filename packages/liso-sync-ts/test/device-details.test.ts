import { SINGLETON_RECORD_IDS } from "@liso/contracts";
import { describe, expect, it } from "vitest";
import {
  browserDeviceDetails,
  type LisoVault,
  normalizeDeviceDetails,
  publishDeviceDetails,
} from "../src/index.js";

const CHROME_MAC =
  "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.6778.86 Safari/537.36";
const EDGE_WIN =
  "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36 Edg/131.0.2903.70";
const FIREFOX_LINUX = "Mozilla/5.0 (X11; Linux x86_64; rv:133.0) Gecko/20100101 Firefox/133.0";

describe("browserDeviceDetails", () => {
  it("reads browser and OS", () => {
    expect(browserDeviceDetails(CHROME_MAC)).toEqual({
      browser: "Chrome",
      browser_version: "131.0",
      os: "macOS",
      os_version: "10.15.7",
    });
    expect(browserDeviceDetails(EDGE_WIN)).toMatchObject({ browser: "Edge", os: "Windows" });
    expect(browserDeviceDetails(FIREFOX_LINUX)).toMatchObject({
      browser: "Firefox",
      browser_version: "133.0",
      os: "Linux",
    });
  });

  it("normalizes", () => {
    expect(normalizeDeviceDetails({ os: "  macOS ", model: "", browser: "x".repeat(300) })).toEqual(
      { v: 1, os: "macOS", browser: "x".repeat(128) },
    );
  });
});

function fakeVault() {
  const records = new Map<string, unknown>();
  const puts: unknown[] = [];
  const vault = {
    deviceId: "dev-1",
    isUnlocked: true,
    personalVaultId: async () => "pv",
    get: (_v: string, id: string) => {
      const payload = records.get(id);
      return payload ? { payload } : undefined;
    },
    put: async (_v: string, payload: unknown, id: string) => {
      records.set(id, payload);
      puts.push(payload);
      return id;
    },
  };
  return { vault: vault as unknown as LisoVault, records, puts };
}

describe("publishDeviceDetails", () => {
  it("writes the pref once per change and keeps other prefs and added_via", async () => {
    const { vault, records, puts } = fakeVault();
    records.set(SINGLETON_RECORD_IDS.settings, {
      type: "settings",
      schema: 1,
      generator: {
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
      autolock_seconds: 60,
      clipboard_clear_seconds: 30,
      prefs: { travel_mode: true, "device.dev-1": { v: 1, added_via: "pairing" } },
      updated_at: 1,
    });
    const d = { ...browserDeviceDetails(CHROME_MAC), form_factor: "browser" };
    expect(await publishDeviceDetails(vault, d, () => 5)).toBe(true);
    expect(await publishDeviceDetails(vault, d, () => 6)).toBe(false);
    expect(puts).toHaveLength(1);
    const s = records.get(SINGLETON_RECORD_IDS.settings) as { prefs: Record<string, any> };
    expect(s.prefs.travel_mode).toBe(true);
    expect(s.prefs["device.dev-1"]).toMatchObject({
      browser: "Chrome",
      added_via: "pairing",
      updated_at: 5,
    });
  });

  it("does nothing while locked", async () => {
    const { vault, puts } = fakeVault();
    (vault as unknown as { isUnlocked: boolean }).isUnlocked = false;
    expect(await publishDeviceDetails(vault, { os: "macOS" })).toBe(false);
    expect(puts).toHaveLength(0);
  });
});
