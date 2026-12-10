// SPDX-License-Identifier: AGPL-3.0-only
/** Puts values into inputs the way a user would (works with React/Vue controlled inputs). */
import type { FillSlot, FillValues } from "../lib/items.ts";
import type { LoginForm, SlottedField } from "./form-detect.ts";

/**
 * The built-in `value` setter, found on the prototype chain (not the element itself, where
 * React's value tracker sits, and past custom-element subclasses that do not redefine it).
 */
function nativeSetter(el: HTMLInputElement | HTMLSelectElement): ((v: string) => void) | undefined {
  for (let p = Object.getPrototypeOf(el) as object | null; p; p = Object.getPrototypeOf(p)) {
    const desc = Object.getOwnPropertyDescriptor(p, "value");
    if (desc?.set) return desc.set.bind(el);
  }
  return undefined;
}

function inputEvent(): Event {
  // React, Vue and Angular listen for `input`; some check for a real InputEvent.
  return typeof InputEvent === "function"
    ? new InputEvent("input", { bubbles: true, composed: true, inputType: "insertReplacementText" })
    : new Event("input", { bubbles: true, composed: true });
}

export function setValue(el: HTMLInputElement | HTMLSelectElement, value: string): boolean {
  if (el instanceof HTMLSelectElement) return selectOption(el, value);
  el.focus({ preventScroll: true });
  const set = nativeSetter(el);
  if (set) set(value);
  else el.value = value;
  el.dispatchEvent(inputEvent());
  el.dispatchEvent(new Event("change", { bubbles: true }));
  return el.value === value;
}

const MONTHS = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"];

function selectOption(el: HTMLSelectElement, value: string): boolean {
  const v = value.trim().toLowerCase();
  const num = /^\d+$/.test(v) ? String(Number(v)) : null;
  const month = num && Number(num) >= 1 && Number(num) <= 12 ? MONTHS[Number(num) - 1] : null;
  for (const opt of el.options) {
    const ov = opt.value.trim().toLowerCase();
    const ot = (opt.textContent ?? "").trim().toLowerCase();
    const hit =
      ov === v ||
      ot === v ||
      (num !== null && (String(Number(ov)) === num || ov === v.slice(-2))) ||
      (!!month && ot.startsWith(month)) ||
      (v.length === 4 && (ov === v.slice(2) || ot === v.slice(2)));
    if (hit) {
      el.value = opt.value;
      el.dispatchEvent(new Event("input", { bubbles: true }));
      el.dispatchEvent(new Event("change", { bubbles: true }));
      return true;
    }
  }
  return false;
}

/**
 * Fills a login form; returns the slots it filled. `writable` limits which fields may be written
 * (the visible ones): a hidden username field on a password-only step is left alone.
 */
export function fillLogin(
  form: LoginForm,
  values: FillValues,
  writable: (el: HTMLInputElement) => boolean = () => true,
): FillSlot[] {
  const done: FillSlot[] = [];
  const user = form.username && writable(form.username) ? form.username : null;
  if (user) {
    const v =
      user.type === "email" ? (values.email ?? values.username) : (values.username ?? values.email);
    if (v && setValue(user, v)) done.push("username");
  }
  const pw = form.password && writable(form.password) ? form.password : null;
  if (pw && values.password && setValue(pw, values.password)) done.push("password");
  return done;
}

/** Fills card / identity fields by slot. */
export function fillSlotted(fields: SlottedField[], values: FillValues): FillSlot[] {
  const done: FillSlot[] = [];
  for (const f of fields) {
    const v = values[f.slot];
    if (v !== undefined && setValue(f.el, v)) done.push(f.slot);
  }
  return done;
}
