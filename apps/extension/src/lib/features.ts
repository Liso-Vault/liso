// SPDX-License-Identifier: AGPL-3.0-only
/**
 * Build-time feature flags. `wxt.config.ts` sets `__LISO_GIFT_CODES__` per target browser, the
 * same way it picks manifest keys per browser.
 */

declare const __LISO_GIFT_CODES__: boolean | undefined;

/**
 * Gift code redemption: on for Chrome, Edge and Firefox, off for Safari (an App Store build may
 * not offer a code field, gift plan §3). `LISO_GIFT_CODES=on|off` at build time overrides.
 */
export function giftCodesForBrowser(browser: string, override?: string): boolean {
  if (override === "on") return true;
  if (override === "off") return false;
  return browser !== "safari";
}

/** Whether this build includes "Have a Code?". */
export function giftCodesBuildEnabled(): boolean {
  if (typeof __LISO_GIFT_CODES__ === "boolean") return __LISO_GIFT_CODES__;
  return giftCodesForBrowser(import.meta.env.BROWSER ?? "chrome");
}
