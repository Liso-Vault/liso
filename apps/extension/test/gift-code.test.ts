// SPDX-License-Identifier: AGPL-3.0-only
// Gift code parsing (gift plan Appendix A), error mapping, the build flag and when Settings
// shows "Have a Code?".
import { describe, expect, it } from "vitest";
import { giftCodesBuildEnabled, giftCodesForBrowser } from "../src/lib/features.ts";
import {
  displayGiftInput,
  formatGiftCode,
  giftErrorCode,
  normalizeGiftCode,
  showGiftEntry,
} from "../src/lib/gift-code.ts";

const VALID: [string, string][] = [
  ["LISO-7K3QX-M9TZ4", "7K3QXM9TZ4"],
  ["liso-7k3qx-m9tz4", "7K3QXM9TZ4"],
  ["7K3QXM9TZ4", "7K3QXM9TZ4"],
  ["7k3qx m9tz4", "7K3QXM9TZ4"],
  ["  LISO 7K3QX M9TZ4  ", "7K3QXM9TZ4"],
  ["LISO7K3QXM9TZ4", "7K3QXM9TZ4"],
  ["7K3QX--M9TZ4", "7K3QXM9TZ4"],
  ["https://lisovault.com/g/LISO-7K3QX-M9TZ4", "7K3QXM9TZ4"],
  ["lisovault.com/g/LISO-7K3QX-M9TZ4", "7K3QXM9TZ4"],
  ["https://lisovault.com/g/LISO-7K3QX-M9TZ4/", "7K3QXM9TZ4"],
  ["https://app.lisovault.com/redeem?code=LISO-7K3QX-M9TZ4", "7K3QXM9TZ4"],
  ["app.lisovault.com/redeem?code=liso-7k3qx-m9tz4&utm_source=x", "7K3QXM9TZ4"],
  // Look-alikes: O→0, I/L→1, U→V.
  ["LISO-ABCDE-FGHOO", "ABCDEFGH00"],
  ["LISO-IIIII-LLLLL", "1111111111"],
  ["LISO-UUUUU-00000", "VVVVV00000"],
  // A code that itself starts with L1S0 keeps it when only 10 characters are left.
  ["L1S0ABCDEF", "11S0ABCDEF"],
];

const INVALID = [
  "",
  "LISO",
  "LISO-7K3QX",
  "LISO-7K3QX-M9TZ",
  "LISO-7K3QX-M9TZ45",
  "XXXX7K3QXM9TZ4",
  "7K3QX-M9TZ4-EXTRA",
  "https://lisovault.com/g/",
  "https://app.lisovault.com/redeem?code=",
  "!!!!!!!!!!",
  "x".repeat(3000),
];

describe("normalizeGiftCode", () => {
  it.each(VALID)("%s → %s", (input, want) => {
    expect(normalizeGiftCode(input)).toBe(want);
  });

  it.each(INVALID)("rejects %j", (input) => {
    expect(normalizeGiftCode(input)).toBeNull();
  });

  it("formats and shows a parsed code; leaves partial input alone", () => {
    expect(formatGiftCode("7K3QXM9TZ4")).toBe("LISO-7K3QX-M9TZ4");
    expect(displayGiftInput("https://lisovault.com/g/liso-7k3qx-m9tz4")).toBe("LISO-7K3QX-M9TZ4");
    expect(displayGiftInput("liso-7k3")).toBe("liso-7k3");
  });
});

describe("giftErrorCode", () => {
  const apiErr = (code: string, reason?: string) =>
    Object.assign(new Error(code), { code, details: reason ? { reason } : undefined });

  it("maps each details.reason and the rate limit", () => {
    expect(giftErrorCode(apiErr("not_found", "gift_invalid"))).toBe("gift_invalid");
    expect(giftErrorCode(apiErr("not_found", "gift_unavailable"))).toBe("gift_unavailable");
    expect(giftErrorCode(apiErr("conflict", "gift_already_redeemed"))).toBe(
      "gift_already_redeemed",
    );
    expect(giftErrorCode(apiErr("conflict", "gift_not_needed"))).toBe("gift_not_needed");
    expect(giftErrorCode(apiErr("rate_limited"))).toBe("rate_limited");
  });

  it("leaves other errors alone", () => {
    expect(giftErrorCode(apiErr("not_found"))).toBeNull();
    expect(giftErrorCode(apiErr("conflict", "needs_plan_families"))).toBeNull();
    expect(giftErrorCode(apiErr("device_revoked"))).toBeNull();
    expect(giftErrorCode(null)).toBeNull();
  });
});

describe("build flag and entry visibility", () => {
  it("is on for Chrome, Edge and Firefox, off for Safari, and can be overridden", () => {
    expect(giftCodesForBrowser("chrome")).toBe(true);
    expect(giftCodesForBrowser("edge")).toBe(true);
    expect(giftCodesForBrowser("firefox")).toBe(true);
    expect(giftCodesForBrowser("safari")).toBe(false);
    expect(giftCodesForBrowser("safari", "on")).toBe(true);
    expect(giftCodesForBrowser("chrome", "off")).toBe(false);
    // Tests build for Chrome.
    expect(giftCodesBuildEnabled()).toBe(true);
  });

  it("shows only with the flag, on Liso Cloud, enrolled, and when available", () => {
    const on = { buildEnabled: true, enrolled: true, cloud: true, available: true };
    expect(showGiftEntry(on)).toBe(true);
    expect(showGiftEntry({ ...on, buildEnabled: false })).toBe(false);
    expect(showGiftEntry({ ...on, enrolled: false })).toBe(false);
    expect(showGiftEntry({ ...on, cloud: false })).toBe(false);
    expect(showGiftEntry({ ...on, available: false })).toBe(false);
  });
});
