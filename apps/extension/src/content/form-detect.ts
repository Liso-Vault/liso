// SPDX-License-Identifier: AGPL-3.0-only
/**
 * Login, card and identity field detection. Pure DOM heuristics (autocomplete tokens first, then
 * name/id/label text); no network, no page script access.
 */
import type { FillSlot } from "../lib/items.ts";

export type LoginFormKind = "login" | "signup" | "change" | "username";

export interface LoginForm {
  form: HTMLFormElement | null;
  username: HTMLInputElement | null;
  /** The current password (login / change forms). */
  password: HTMLInputElement | null;
  /** New (and confirm) password fields on sign-up / change forms. */
  newPasswords: HTMLInputElement[];
  kind: LoginFormKind;
}

const TEXTLIKE = new Set(["", "text", "email", "tel", "url", "number"]);
const SKIP_TYPES = new Set([
  "hidden",
  "submit",
  "button",
  "reset",
  "image",
  "file",
  "checkbox",
  "radio",
  "range",
  "color",
  "date",
  "month",
  "week",
  "time",
  "datetime-local",
  "search",
]);

const USER_RE =
  /user|login|e-?mail|mail|account|identifier|phone|mobile|uname|signin|nick|benutzer|usuario|correo/i;
const NOT_USER_RE =
  /search|query|captcha|otp|totp|2fa|mfa|one.?time|verif|code|coupon|promo|zip|postal|city|first.?name|last.?name|address|amount/i;
const OTP_RE = /otp|totp|2fa|mfa|one.?time|verification.?code|auth.?code|security.?code|token/i;
const NEWSLETTER_RE = /newsletter|subscribe|updates|mailing/i;
const NEW_PW_RE = /new|confirm|repeat|retype|again|create|register|signup|sign.?up|verify/i;
const CURRENT_PW_RE = /current|old|existing/i;

function text(el: HTMLInputElement): string {
  const label = el.labels?.[0]?.textContent ?? "";
  return [
    el.name,
    el.id,
    el.getAttribute("placeholder"),
    el.getAttribute("aria-label"),
    label,
    el.className,
  ]
    .filter(Boolean)
    .join(" ");
}

function autocompleteTokens(el: HTMLInputElement | HTMLSelectElement): string[] {
  return (el.getAttribute("autocomplete") ?? "").toLowerCase().split(/\s+/).filter(Boolean);
}

export function isUsable(el: HTMLInputElement): boolean {
  return !el.disabled && !el.readOnly && !SKIP_TYPES.has(el.type.toLowerCase());
}

export function isPasswordField(el: HTMLInputElement): boolean {
  if (el.type.toLowerCase() === "password") return true;
  const ac = autocompleteTokens(el);
  return ac.includes("current-password") || ac.includes("new-password");
}

export function isOtpField(el: HTMLInputElement): boolean {
  if (autocompleteTokens(el).includes("one-time-code")) return true;
  return OTP_RE.test(`${el.name} ${el.id} ${el.getAttribute("aria-label") ?? ""}`);
}

function usernameScore(el: HTMLInputElement, distance: number): number {
  if (!TEXTLIKE.has(el.type.toLowerCase()) || isOtpField(el)) return -100;
  const ac = autocompleteTokens(el);
  let s = 0;
  if (ac.includes("username")) s += 12;
  if (ac.includes("email")) s += 10;
  if (ac.includes("tel")) s += 3;
  if (el.type.toLowerCase() === "email") s += 6;
  const tx = text(el);
  if (USER_RE.test(tx)) s += 5;
  if (NOT_USER_RE.test(tx)) s -= 12;
  s -= Math.min(distance, 5);
  return s;
}

function scope(el: Element): Element {
  return el.closest("form") ?? el.ownerDocument.body ?? el.ownerDocument.documentElement;
}

function inputsIn(root: Element): HTMLInputElement[] {
  return [...root.querySelectorAll("input")].filter(isUsable);
}

function hasSubmitControl(root: Element): boolean {
  return !!root.querySelector('button, input[type="submit"], input[type="image"], [role="button"]');
}

function pickUsername(
  inputs: HTMLInputElement[],
  before: HTMLInputElement | null,
): HTMLInputElement | null {
  const end = before ? inputs.indexOf(before) : inputs.length;
  let best: HTMLInputElement | null = null;
  let bestScore = -1;
  for (let i = 0; i < end; i++) {
    const el = inputs[i];
    if (!el || isPasswordField(el)) continue;
    const s = usernameScore(el, end - 1 - i);
    if (s > bestScore) {
      best = el;
      bestScore = s;
    }
  }
  return best;
}

/** Finds login / sign-up / change-password / username-first forms in a document. */
export function detectLoginForms(doc: Document): LoginForm[] {
  const out: LoginForm[] = [];
  const seen = new Set<Element>();
  const all = [...doc.querySelectorAll("input")].filter(isUsable);
  for (const pw of all.filter(isPasswordField)) {
    const root = scope(pw);
    if (seen.has(root)) continue;
    seen.add(root);
    const inputs = inputsIn(root);
    const pws = inputs.filter(isPasswordField);
    const current: HTMLInputElement[] = [];
    const fresh: HTMLInputElement[] = [];
    for (const p of pws) {
      const ac = autocompleteTokens(p);
      if (ac.includes("new-password")) fresh.push(p);
      else if (ac.includes("current-password")) current.push(p);
      else if (CURRENT_PW_RE.test(text(p))) current.push(p);
      else if (NEW_PW_RE.test(text(p))) fresh.push(p);
      else if (pws.length >= 3 && current.length === 0) current.push(p);
      else if (pws.length >= 2) fresh.push(p);
      else current.push(p);
    }
    const first = pws[0] ?? null;
    const username = pickUsername(inputs, first);
    const kind: LoginFormKind =
      current.length && fresh.length ? "change" : fresh.length ? "signup" : "login";
    out.push({
      form: root instanceof HTMLFormElement ? root : null,
      username,
      password: current[0] ?? null,
      newPasswords: fresh,
      kind,
    });
  }
  // Username-first steps (Google, Microsoft, ...): an identifier field and a button, no password.
  for (const el of all) {
    if (isPasswordField(el)) continue;
    const root = scope(el);
    if (seen.has(root)) continue;
    const ac = autocompleteTokens(el);
    const inputs = inputsIn(root).filter((i) => !isOtpField(i));
    const strong = ac.includes("username");
    // Without an explicit `username` hint, only a lone email/identifier field in a form counts,
    // and never a newsletter box.
    const weak =
      root instanceof HTMLFormElement &&
      inputs.length === 1 &&
      (el.type === "email" || ac.includes("email") || USER_RE.test(text(el))) &&
      !NEWSLETTER_RE.test(`${root.textContent ?? ""} ${text(el)} ${root.action}`);
    if (!strong && !weak) continue;
    if (!hasSubmitControl(root)) continue;
    if (inputs.length > 3) continue; // a profile or checkout form, not a sign-in step
    seen.add(root);
    out.push({
      form: root instanceof HTMLFormElement ? root : null,
      username: el,
      password: null,
      newPasswords: [],
      kind: "username",
    });
  }
  return out;
}

// --------------------------------------------------------------------- cards and identities

const AC_SLOTS: Record<string, FillSlot> = {
  "cc-name": "ccName",
  "cc-number": "ccNumber",
  "cc-exp": "ccExp",
  "cc-exp-month": "ccExpMonth",
  "cc-exp-year": "ccExpYear",
  "cc-csc": "ccCsc",
  "given-name": "givenName",
  "family-name": "familyName",
  name: "fullName",
  email: "email",
  tel: "tel",
  "address-line1": "street1",
  "street-address": "street1",
  "address-line2": "street2",
  "address-level2": "city",
  "address-level1": "state",
  "postal-code": "zip",
  country: "country",
  "country-name": "country",
  bday: "bday",
};

const NAME_SLOTS: [RegExp, FillSlot][] = [
  [/card.?(holder|name)|name.?on.?card|cc.?name/i, "ccName"],
  [/card.?(number|no|num)|cc.?(number|num)|cardnumber|pan\b/i, "ccNumber"],
  [/(cvc|cvv|csc|security.?code|card.?code)/i, "ccCsc"],
  [/exp.*month|cc.?month|card.?month/i, "ccExpMonth"],
  [/exp.*year|cc.?year|card.?year/i, "ccExpYear"],
  [/expir|exp.?date|cc.?exp|mm.?yy/i, "ccExp"],
  [/first.?name|given.?name|fname|vorname/i, "givenName"],
  [/last.?name|family.?name|surname|lname|nachname/i, "familyName"],
  [/full.?name|^name$/i, "fullName"],
  [/postal|zip|post.?code|plz/i, "zip"],
  [/address.?(line)?.?2|apartment|suite|apt/i, "street2"],
  [/address.?(line)?.?1|street|address$/i, "street1"],
  [/city|town|locality/i, "city"],
  [/state|province|region|county/i, "state"],
  [/country/i, "country"],
  [/phone|mobile|tel/i, "tel"],
  [/birth|bday|dob/i, "bday"],
];

export const CARD_SLOTS = new Set<FillSlot>([
  "ccName",
  "ccNumber",
  "ccExp",
  "ccExpMonth",
  "ccExpYear",
  "ccCsc",
]);

/** The fill slot of a card / identity field, or null. Login and OTP fields are never slotted. */
export function classifyField(el: HTMLInputElement | HTMLSelectElement): FillSlot | null {
  if (el instanceof HTMLInputElement) {
    if (!isUsable(el) || isPasswordField(el)) return null;
  } else if (el.disabled) return null;
  const ac = autocompleteTokens(el);
  if (ac.includes("one-time-code")) return null;
  for (const tok of ac) {
    const s = AC_SLOTS[tok];
    if (s) return s;
  }
  if (el instanceof HTMLInputElement && isOtpField(el)) return null;
  if (ac.some((t) => t === "username" || t === "current-password")) return null;
  const tx =
    el instanceof HTMLInputElement
      ? text(el)
      : `${el.name} ${el.id} ${el.getAttribute("aria-label") ?? ""}`;
  if (el instanceof HTMLInputElement && el.type === "email") return "email";
  for (const [re, slot] of NAME_SLOTS) if (re.test(tx)) return slot;
  return null;
}

export interface SlottedField {
  el: HTMLInputElement | HTMLSelectElement;
  slot: FillSlot;
}

/** Card and identity fields in a document, in document order. */
export function detectSlottedFields(doc: Document): {
  cards: SlottedField[];
  identity: SlottedField[];
} {
  const cards: SlottedField[] = [];
  const identity: SlottedField[] = [];
  for (const el of doc.querySelectorAll<HTMLInputElement | HTMLSelectElement>("input, select")) {
    const slot = classifyField(el);
    if (!slot) continue;
    (CARD_SLOTS.has(slot) ? cards : identity).push({ el, slot });
  }
  // A lone "name" or "email" field is a newsletter box, not an identity form.
  return {
    cards: cards.some((f) => f.slot === "ccNumber") ? cards : [],
    identity: identity.length >= 3 ? identity : [],
  };
}
