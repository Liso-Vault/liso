// SPDX-License-Identifier: AGPL-3.0-only
/** Item classification and the values the extension fills, read by template autofill role. */
import type { AddressValue, ItemField, ItemRecord, TotpValue } from "@liso/contracts";
import type { Template } from "@liso/pack-formats";
import { credentialFields, hostOf, type ItemEntry } from "@liso/sync-ts";

export type ItemKind = "login" | "card" | "identity" | "other";

export interface ItemSummary {
  vaultId: string;
  recordId: string;
  title: string;
  subtitle: string;
  kind: ItemKind;
  templateId: string;
  favorite: boolean;
  hasPassword: boolean;
  hasTotp: boolean;
  host: string | null;
}

type TemplateLookup = (id: string) => Template | undefined;

/** Template field key → autofill role (`username`, `cardNumber`, `givenName`, ...). */
export function rolesOf(template: Template | undefined): Map<string, string> {
  const roles = new Map<string, string>();
  for (const f of template?.fields ?? []) if (f.key && f.autofill) roles.set(f.key, f.autofill);
  return roles;
}

export function kindOf(item: ItemRecord, template?: Template): ItemKind {
  const roles = new Set(rolesOf(template).values());
  const types = new Set(item.fields.map((f) => f.type));
  if (roles.has("cardNumber") || types.has("cardNumber")) return "card";
  if (
    roles.has("givenName") ||
    roles.has("familyName") ||
    item.template.template_id.endsWith("identity")
  )
    return "identity";
  if (roles.has("password") || roles.has("username") || types.has("password")) return "login";
  return "other";
}

export function summarize(entry: ItemEntry, templates: TemplateLookup): ItemSummary {
  const item = entry.payload;
  const tpl = templates(item.template.template_id);
  const kind = kindOf(item, tpl);
  const cred = credentialFields(item, tpl);
  const firstUrl = item.urls[0]?.url;
  let subtitle = cred.username ?? "";
  if (kind === "card") {
    const n = valuesByRole(item, tpl).cardNumber;
    subtitle = typeof n === "string" && n.length >= 4 ? `•••• ${n.slice(-4)}` : "";
  } else if (kind === "identity") {
    const v = valuesByRole(item, tpl);
    subtitle = [v.givenName, v.familyName].filter((s) => typeof s === "string" && s).join(" ");
  }
  return {
    vaultId: entry.vaultId,
    recordId: entry.recordId,
    title: item.title,
    subtitle,
    kind,
    templateId: item.template.template_id,
    favorite: item.favorite,
    hasPassword: cred.password !== null,
    hasTotp: cred.totp !== null,
    host: firstUrl ? hostOf(firstUrl) : null,
  };
}

/** Field values keyed by autofill role (first non-empty value per role). */
export function valuesByRole(item: ItemRecord, template?: Template): Record<string, unknown> {
  const roles = rolesOf(template);
  const out: Record<string, unknown> = {};
  for (const f of item.fields) {
    if (!("value" in f)) continue;
    const role = roles.get(f.id) ?? defaultRole(f);
    if (!role || out[role] !== undefined) continue;
    if (f.value === null || f.value === "") continue;
    out[role] = f.value;
  }
  return out;
}

function defaultRole(f: ItemField): string | undefined {
  switch (f.type) {
    case "cardNumber":
      return "cardNumber";
    case "monthYear":
      return "cardExpiry";
    case "email":
      return "email";
    case "phone":
      return "phone";
    case "address":
      return "address";
    case "totp":
      return "totp";
    default:
      return undefined;
  }
}

/** The values a content script may put into a form, by fill slot. Strings only. */
export type FillValues = Partial<Record<FillSlot, string>>;

export type FillSlot =
  | "username"
  | "email"
  | "password"
  | "totp"
  | "ccName"
  | "ccNumber"
  | "ccExp"
  | "ccExpMonth"
  | "ccExpYear"
  | "ccCsc"
  | "givenName"
  | "familyName"
  | "fullName"
  | "tel"
  | "street1"
  | "street2"
  | "city"
  | "state"
  | "zip"
  | "country"
  | "bday";

const str = (v: unknown): string | undefined => (typeof v === "string" && v ? v : undefined);

function put(out: FillValues, slot: FillSlot, v: unknown) {
  const s = str(v);
  if (s !== undefined) out[slot] = s;
}

/** Card fill values; accepts `YYYY-MM`, `MM/YYYY` (core template format), or `MM/YY`. */
export function cardValues(item: ItemRecord, template?: Template): FillValues {
  const v = valuesByRole(item, template);
  const out: FillValues = {};
  put(out, "ccName", v.cardholder);
  put(out, "ccNumber", v.cardNumber);
  put(out, "ccCsc", v.cardCvc);
  const exp = str(v.cardExpiry)?.trim();
  const parsed = exp ? parseCardExpiry(exp) : null;
  if (parsed) {
    out.ccExpMonth = parsed.month;
    out.ccExpYear = parsed.year;
    out.ccExp = `${parsed.month}/${parsed.year.slice(2)}`;
  }
  return out;
}

function parseCardExpiry(exp: string): { month: string; year: string } | null {
  const iso = /^(\d{4})[-/](0[1-9]|1[0-2])$/.exec(exp);
  if (iso?.[1] && iso[2]) return { year: iso[1], month: iso[2] };
  const mmyyyy = /^(0[1-9]|1[0-2])[/-](\d{4})$/.exec(exp);
  if (mmyyyy?.[1] && mmyyyy[2]) return { month: mmyyyy[1], year: mmyyyy[2] };
  const mmyy = /^(0[1-9]|1[0-2])[/-](\d{2})$/.exec(exp);
  if (mmyy?.[1] && mmyy[2]) return { month: mmyy[1], year: `20${mmyy[2]}` };
  return null;
}

export function identityValues(item: ItemRecord, template?: Template): FillValues {
  const v = valuesByRole(item, template);
  const out: FillValues = {};
  put(out, "givenName", v.givenName);
  put(out, "familyName", v.familyName);
  const full = [str(v.givenName), str(v.familyName)].filter(Boolean).join(" ");
  if (full) out.fullName = full;
  put(out, "email", v.email);
  put(out, "tel", v.phone);
  put(out, "bday", v.birthDate);
  const a = v.address as AddressValue | undefined;
  if (a && typeof a === "object") {
    put(out, "street1", a.street1);
    put(out, "street2", a.street2);
    put(out, "city", a.city);
    put(out, "state", a.state);
    put(out, "zip", a.zip);
    put(out, "country", a.country);
  }
  return out;
}

export function loginValues(item: ItemRecord, template?: Template): FillValues {
  const c = credentialFields(item, template);
  const out: FillValues = {};
  put(out, "username", c.username);
  put(out, "email", c.email ?? c.username);
  put(out, "password", c.password);
  return out;
}

export function totpOf(item: ItemRecord, template?: Template): TotpValue | null {
  return credentialFields(item, template).totp;
}
