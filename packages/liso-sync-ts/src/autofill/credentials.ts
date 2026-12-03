// SPDX-License-Identifier: Apache-2.0
/**
 * Credential lookup for a page URL and the save/update flow that builds `ItemRecord`s from the
 * login template. Matching follows PLAN §7: `suggestion` matches (unreviewed equivalences) are
 * returned for display but always have `autofill: false`.
 */
import type { ItemField, ItemRecord, TotpValue } from "@liso/contracts";
import { MAX_PASSWORD_HISTORY } from "@liso/contracts";
import { randomBytes } from "@liso/crypto-ts";
import { SENSITIVE_FIELD_TYPES, type Template } from "@liso/pack-formats";
import { b64, uuidv7 } from "../util.js";
import type { IndexedRecord } from "../vault/index.js";
import { type DomainMatch, DomainMatcher } from "./domains.js";
import { hostOf, registrableDomain, schemeOf } from "./psl.js";
import { parseOtpauth } from "./totp.js";

export type ItemEntry = IndexedRecord & { payload: ItemRecord };

/** Roles of the login template fields (`liso.login`) used when no template is supplied. */
const FALLBACK_ROLES: Record<string, string> = {
  username: "username",
  email: "email",
  password: "password",
  totp: "totp",
  website: "url",
};

export interface CredentialFields {
  username: string | null;
  email: string | null;
  password: string | null;
  totp: TotpValue | null;
}

/** Username, password and TOTP of an item, by template autofill role (or login field ids). */
export function credentialFields(item: ItemRecord, template?: Template): CredentialFields {
  const roles = new Map<string, string>();
  for (const f of template?.fields ?? []) if (f.key && f.autofill) roles.set(f.key, f.autofill);
  const role = (f: ItemField) => roles.get(f.id) ?? (template ? undefined : FALLBACK_ROLES[f.id]);
  const out: CredentialFields = { username: null, email: null, password: null, totp: null };
  for (const f of item.fields) {
    const r = role(f);
    if (!("value" in f)) continue;
    if (r === "username" && typeof f.value === "string" && f.value && !out.username)
      out.username = f.value;
    if (r === "email" && typeof f.value === "string" && f.value && !out.email) out.email = f.value;
    if (
      (r === "password" || (!r && f.type === "password")) &&
      typeof f.value === "string" &&
      f.value &&
      !out.password
    )
      out.password = f.value;
    if (f.type === "totp" && f.value && !out.totp) out.totp = f.value as TotpValue;
  }
  if (!out.username && out.email) out.username = out.email;
  return out;
}

export interface CredentialMatch {
  record: ItemEntry;
  /** The item URL that matched. */
  itemUrl: string;
  match: DomainMatch;
  /** May fill without asking (never for suggestions or http downgrades). */
  autofill: boolean;
  /** The page is plain http while the item is https. */
  insecure: boolean;
  username: string | null;
  hasPassword: boolean;
  hasTotp: boolean;
}

const RANK: Record<DomainMatch["kind"], number> = {
  exactHost: 0,
  sameSite: 1,
  equivalent: 2,
  suggestion: 3,
  none: 9,
};

function pathKey(url: string): string | null {
  try {
    const u = new URL(url);
    return `${u.protocol}//${u.host}${u.pathname}`.toLowerCase();
  } catch {
    return null;
  }
}

/**
 * Logins for `pageUrl`, best first: exact host, same site, trusted equivalence, then
 * suggestions. Honours each item URL's `match` (`never`, `host`, `exact`, `domain`).
 */
export function findCredentials(
  items: readonly ItemEntry[],
  pageUrl: string,
  matcher: DomainMatcher,
  opts: {
    /** Equivalence groups the user confirmed, per record id. */
    confirmedGroups?: ReadonlyMap<string, ReadonlySet<string>>;
    templates?: (templateId: string) => Template | undefined;
    includeSuggestions?: boolean;
  } = {},
): CredentialMatch[] {
  const scheme = schemeOf(pageUrl);
  if (scheme !== "https" && scheme !== "http") return [];
  const pageHost = hostOf(pageUrl);
  if (!pageHost) return [];
  const out: CredentialMatch[] = [];
  for (const rec of items) {
    const item = rec.payload;
    if (item.trashed_at !== null) continue;
    let best: { url: string; m: DomainMatch } | null = null;
    for (const u of item.urls) {
      let m: DomainMatch;
      if (u.match === "never") continue;
      if (u.match === "host") {
        m =
          hostOf(u.url) === pageHost
            ? { kind: "exactHost", autofill: true }
            : { kind: "none", autofill: false };
      } else if (u.match === "exact") {
        const a = pathKey(u.url);
        m =
          a !== null && a === pathKey(pageUrl)
            ? { kind: "exactHost", autofill: true }
            : { kind: "none", autofill: false };
      } else {
        m = matcher.match(u.url, pageUrl, opts.confirmedGroups?.get(rec.recordId) ?? new Set());
      }
      if (m.kind === "none") continue;
      if (!best || RANK[m.kind] < RANK[best.m.kind]) best = { url: u.url, m };
    }
    if (!best) continue;
    if (best.m.kind === "suggestion" && opts.includeSuggestions === false) continue;
    const insecure = scheme === "http" && schemeOf(best.url) === "https";
    const tpl = opts.templates?.(item.template.template_id);
    const f = credentialFields(item, tpl);
    out.push({
      record: rec,
      itemUrl: best.url,
      match: best.m,
      autofill: best.m.autofill && !insecure,
      insecure,
      username: f.username,
      hasPassword: f.password !== null,
      hasTotp: f.totp !== null,
    });
  }
  out.sort(
    (a, b) =>
      RANK[a.match.kind] - RANK[b.match.kind] ||
      Number(b.record.payload.favorite) - Number(a.record.payload.favorite) ||
      b.record.payload.updated_at - a.record.payload.updated_at,
  );
  return out;
}

// ---------------------------------------------------------------- save / update

const LAYOUT = new Set(["section", "divider", "spacer"]);

function emptyValue(type: string): unknown {
  switch (type) {
    case "toggle":
      return false;
    case "tags":
      return [];
    case "slider":
    case "address":
    case "coordinates":
    case "totp":
    case "hotp":
    case "passkey":
    case "sshKey":
    case "file":
      return null;
    default:
      return "";
  }
}

function randomFieldId(): string {
  return `f_${b64(randomBytes(9))}`;
}

/** Origin (`scheme://host[:port]`) of a page URL, used as the saved item URL. */
export function originOf(url: string): string {
  try {
    return new URL(url).origin;
  } catch {
    return url;
  }
}

/**
 * Builds a new `ItemRecord` from a template (normally `liso.login`), filling the fields whose
 * autofill role is `username` / `password` / `url` / `totp` / `email`.
 */
export function buildItemFromTemplate(input: {
  template: Template;
  templateRef: ItemRecord["template"];
  values: Partial<Record<"username" | "email" | "password" | "url" | "totp", string>>;
  title?: string;
  url?: string;
  now?: number;
  id?: string;
}): ItemRecord {
  const now = input.now ?? Date.now();
  const fields: ItemField[] = [];
  let section: string | undefined;
  for (const tf of input.template.fields) {
    const id = tf.key ?? randomFieldId();
    const sensitive =
      tf.sensitive ?? (SENSITIVE_FIELD_TYPES as readonly string[]).includes(tf.type);
    const base: Record<string, unknown> = { type: tf.type, id, sensitive };
    if (section && tf.type !== "section") base.section = section;
    if (LAYOUT.has(tf.type)) {
      if (tf.type === "section") section = id;
      fields.push(base as ItemField);
      continue;
    }
    let value: unknown =
      tf.default !== undefined && typeof emptyValue(tf.type) === "string"
        ? tf.default
        : emptyValue(tf.type);
    const role = tf.autofill;
    const v = role ? input.values[role as keyof typeof input.values] : undefined;
    if (v !== undefined && v !== "") {
      if (tf.type === "totp") value = parseOtpauth(v);
      else if (typeof emptyValue(tf.type) === "string") value = v;
    }
    fields.push({ ...base, value } as ItemField);
  }
  const url = input.url ?? input.values.url;
  const host = url ? hostOf(url) : null;
  const title = input.title ?? (host ? (registrableDomain(host) ?? host) : input.template.title);
  return {
    type: "item",
    schema: 1,
    id: input.id ?? uuidv7(now),
    template: input.templateRef,
    title,
    fields,
    urls: url ? [{ url: originOf(url), match: "domain" }] : [],
    app_ids: [],
    tags: [],
    folder_id: null,
    favorite: false,
    protected: false,
    trashed_at: null,
    notes: "",
    attachments: [],
    password_history: [],
    created_at: now,
    updated_at: now,
  };
}

/** The new item's password field id (by role), and a copy with the password replaced. */
export function withNewPassword(
  item: ItemRecord,
  newPassword: string,
  opts: { now?: number; template?: Template } = {},
): ItemRecord {
  const now = opts.now ?? Date.now();
  const roles = new Map<string, string>();
  for (const f of opts.template?.fields ?? [])
    if (f.key && f.autofill) roles.set(f.key, f.autofill);
  const next = structuredClone(item) as ItemRecord;
  const target =
    next.fields.find(
      (f) => (roles.get(f.id) ?? FALLBACK_ROLES[f.id]) === "password" && f.type === "password",
    ) ?? next.fields.find((f) => f.type === "password");
  if (!target) {
    next.fields.push({ type: "password", id: "password", sensitive: true, value: newPassword });
  } else if ("value" in target && target.value !== newPassword) {
    const old = target.value;
    (target as { value: string }).value = newPassword;
    if (typeof old === "string" && old) {
      next.password_history = [
        { value: old, changed_at: now, field_id: target.id },
        ...next.password_history,
      ].slice(0, MAX_PASSWORD_HISTORY);
    }
  }
  next.updated_at = Math.max(now, item.updated_at);
  return next;
}

export type SavePlan =
  | { kind: "new" }
  | { kind: "update"; record: ItemEntry }
  | { kind: "unchanged"; record: ItemEntry };

/**
 * What a "save login?" prompt should offer after a form submit: update the item for this site
 * and username when its password differs, nothing when it is the same, else a new item.
 * Only autofill-grade matches (not suggestions) count as "this site".
 */
export function planCredentialSave(
  items: readonly ItemEntry[],
  input: { pageUrl: string; username: string; password: string },
  matcher: DomainMatcher,
  opts: { templates?: (templateId: string) => Template | undefined } = {},
): SavePlan {
  const user = input.username.trim().toLowerCase();
  const matches = findCredentials(items, input.pageUrl, matcher, {
    includeSuggestions: false,
    ...(opts.templates ? { templates: opts.templates } : {}),
  }).filter((m) => m.match.autofill);
  for (const m of matches) {
    if ((m.username ?? "").trim().toLowerCase() !== user) continue;
    const f = credentialFields(
      m.record.payload,
      opts.templates?.(m.record.payload.template.template_id),
    );
    return f.password === input.password
      ? { kind: "unchanged", record: m.record }
      : { kind: "update", record: m.record };
  }
  return { kind: "new" };
}

export { DomainMatcher };
