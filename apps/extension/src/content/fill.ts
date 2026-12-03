// SPDX-License-Identifier: AGPL-3.0-only
/** Puts values into inputs the way a user would (works with React/Vue controlled inputs). */
import type { FillSlot, FillValues } from "../lib/items.ts";
import type { LoginForm, SlottedField } from "./form-detect.ts";

function nativeSetter(el: HTMLInputElement | HTMLSelectElement): ((v: string) => void) | undefined {
  const proto = Object.getPrototypeOf(el) as object;
  const desc = Object.getOwnPropertyDescriptor(proto, "value");
  return desc?.set?.bind(el);
}

export function setValue(el: HTMLInputElement | HTMLSelectElement, value: string): boolean {
  if (el instanceof HTMLSelectElement) return selectOption(el, value);
  el.focus({ preventScroll: true });
  const set = nativeSetter(el);
  if (set) set(value);
  else el.value = value;
  el.dispatchEvent(new Event("input", { bubbles: true, composed: true }));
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

/** Fills a login form; returns the slots it filled. */
export function fillLogin(form: LoginForm, values: FillValues): FillSlot[] {
  const done: FillSlot[] = [];
  const user = form.username;
  if (user) {
    const v =
      user.type === "email" ? (values.email ?? values.username) : (values.username ?? values.email);
    if (v && setValue(user, v)) done.push("username");
  }
  if (form.password && values.password && setValue(form.password, values.password))
    done.push("password");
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
