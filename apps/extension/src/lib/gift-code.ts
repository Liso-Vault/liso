// SPDX-License-Identifier: AGPL-3.0-only
/**
 * Liso Cloud gift codes (`LISO-XXXXX-XXXXX`, Crockford base32): parsing what a person types or
 * pastes, and the small pure helpers the Plan panel and the background share. The server is
 * the authority; this only cleans input and maps its answers.
 */

/** Crockford base32 without I, L, O and U. */
export const GIFT_ALPHABET = "0123456789ABCDEFGHJKMNPQRSTVWXYZ";

export type GiftPlan = "pro" | "families" | "lifetime";

/** Server reasons (`error.details.reason`) the panel explains, plus the rate limit. */
export const GIFT_ERROR_CODES = [
  "gift_invalid",
  "gift_already_redeemed",
  "gift_not_needed",
  "gift_unavailable",
  "rate_limited",
] as const;
export type GiftErrorCode = (typeof GIFT_ERROR_CODES)[number];

/** Takes the last path segment of a link, or the `code` query parameter of a `/redeem` link. */
function fromLink(input: string): string {
  const s = input.trim();
  if (!/^(https?:\/\/)?[a-z0-9.-]+\.[a-z]{2,}\//i.test(s)) return s;
  try {
    const u = new URL(/^https?:\/\//i.test(s) ? s : `https://${s}`);
    const q = u.searchParams.get("code");
    if (q) return q;
    const parts = u.pathname.split("/").filter(Boolean);
    return parts[parts.length - 1] ?? "";
  } catch {
    return s;
  }
}

/**
 * Normalizes a typed or pasted code (Appendix A): link → code, upper-case, keep `0-9A-Z`,
 * `O→0`, `I/L→1`, `U→V`, strip a leading `LISO` when 14 characters remain. Returns the
 * 10 characters, or null.
 */
export function normalizeGiftCode(input: string): string | null {
  if (typeof input !== "string" || input.length > 2048) return null;
  let s = fromLink(input)
    .toUpperCase()
    .replace(/[^0-9A-Z]/g, "")
    .replace(/O/g, "0")
    .replace(/[IL]/g, "1")
    .replace(/U/g, "V");
  // Step 3 has already turned `LISO` into `11S0`.
  if (s.length === 14 && s.startsWith("11S0")) s = s.slice(4);
  if (s.length !== 10) return null;
  for (const c of s) if (!GIFT_ALPHABET.includes(c)) return null;
  return s;
}

/** `LISO-XXXXX-XXXXX` for 10 normalized characters. */
export function formatGiftCode(code: string): string {
  return `LISO-${code.slice(0, 5)}-${code.slice(5, 10)}`;
}

/**
 * What the field should show after an edit: the formatted code once the input parses
 * (a pasted link turns into the code), otherwise what the person typed.
 */
export function displayGiftInput(input: string): string {
  const n = normalizeGiftCode(input);
  return n ? formatGiftCode(n) : input;
}

export function isGiftPlan(v: unknown): v is GiftPlan {
  return v === "pro" || v === "families" || v === "lifetime";
}

/** The gift reason or rate limit carried by a Liso API error, or null for anything else. */
export function giftErrorCode(err: unknown): GiftErrorCode | null {
  const e = err as { code?: unknown; details?: unknown } | null | undefined;
  const reason = (e?.details as { reason?: unknown } | null | undefined)?.reason;
  if (typeof reason === "string" && (GIFT_ERROR_CODES as readonly string[]).includes(reason))
    return reason as GiftErrorCode;
  if (e?.code === "rate_limited") return "rate_limited";
  return null;
}

/** Whether Settings shows "Have a Code?" (build flag, enrolled on Liso Cloud, server says yes). */
export function showGiftEntry(o: {
  buildEnabled: boolean;
  enrolled: boolean;
  cloud: boolean;
  available: boolean;
}): boolean {
  return o.buildEnabled && o.enrolled && o.cloud && o.available;
}
