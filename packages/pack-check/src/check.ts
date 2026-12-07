// SPDX-License-Identifier: Apache-2.0
/**
 * checkPack: validates a Liso Content Pack (or a plain Agent Plugin) with the same rules as the
 * Dart `liso_packs` validator. Both report the same issue codes for the shared fixtures in
 * packages/pack-formats/fixtures.
 */
import { lstatSync, readdirSync, readFileSync } from "node:fs";
import { join } from "node:path";
import {
  Audit,
  Blueprint,
  type BlueprintFolder,
  CliPlugin,
  Domains,
  Importer,
  type Issue,
  type IssueCode,
  KINDS,
  type Kind,
  LAYOUT_FIELD_TYPES,
  LisoExtension,
  McpManifest,
  PACK_FILE,
  PackManifest,
  PLUGIN_FIELDS,
  PluginManifest,
  Policy,
  predicateSize,
  protectedDomains,
  rules,
  type Severity,
  Template,
  Theme,
} from "@liso/pack-formats";
import type { z } from "zod";
import { registrableDomain, urlHost } from "./psl.ts";
import { checkRegex } from "./regex.ts";
import { scanJson } from "./secrets.ts";
import { checkSvg } from "./svg.ts";

export type Trust = "first-party" | "reviewed" | "third-party";

export interface PackFile {
  /** Relative to the pack root, forward slashes. */
  path: string;
  bytes: Uint8Array;
}

export interface CheckOptions {
  /** Promote warnings to errors. */
  strict?: boolean;
  /** Who stands behind the pack. Only first-party packs may use the reserved namespaces. */
  trust?: Trust;
  /** Other packs (already checked) whose templates and wordlists refs may point at. */
  context?: CheckedPack[];
}

export interface EquivalenceSummary {
  id: string;
  owner: string;
  domains: string[];
  /** "autofill": may trigger autofill. "suggestion": the user must confirm per item (PLAN §7). */
  use: "autofill" | "suggestion";
}

export interface CheckedPack {
  id: string | null;
  plugin: string | null;
  templates: Map<string, z.infer<typeof Template>>;
  wordlists: Set<string>;
  policies: Set<string>;
}

export interface CheckResult {
  ok: boolean;
  trust: Trust;
  strict: boolean;
  errors: Issue[];
  warnings: Issue[];
  notices: Issue[];
  pack: { id: string; title: string; kinds: Partial<Record<Kind, number>> } | null;
  plugin: { name: string; version: string } | null;
  equivalences: EquivalenceSummary[];
  files: number;
  bytes: number;
  checked: CheckedPack;
}

const KIND_DIRS: Record<string, Kind> = {
  templates: "templates",
  blueprints: "blueprints",
  domains: "domains",
  policies: "policies",
  wordlists: "wordlists",
  importers: "importers",
  audits: "audits",
  "looks/themes": "themes",
  "looks/icons": "icons",
  "cli-plugins": "cliPlugins",
};
const FILE_NAME = /^[A-Za-z0-9][A-Za-z0-9._-]*$/;
const PROTECTED = new Set<string>(protectedDomains.domains);
const BLOCKED_ENV = new Set<string>(rules.blockedEnv);

/** Reads a folder into PackFiles; symlinks are reported, never followed. */
export function readPackDir(dir: string): { files: PackFile[]; symlinks: string[] } {
  const files: PackFile[] = [];
  const symlinks: string[] = [];
  const walk = (rel: string) => {
    const entries = readdirSync(join(dir, rel), { withFileTypes: true }).sort((a, b) =>
      a.name < b.name ? -1 : a.name > b.name ? 1 : 0,
    );
    for (const e of entries) {
      if (e.name === ".git" || e.name === ".DS_Store" || e.name === "node_modules") continue;
      const path = rel ? `${rel}/${e.name}` : e.name;
      const st = lstatSync(join(dir, path));
      if (st.isSymbolicLink()) symlinks.push(path);
      else if (st.isDirectory()) walk(path);
      else if (st.isFile()) files.push({ path, bytes: readFileSync(join(dir, path)) });
    }
  };
  walk("");
  return { files, symlinks };
}

/** Why a pack-relative path is unsafe, or null. */
export function pathProblem(path: string): string | null {
  if (!path || path.length > 255) return "empty or too long";
  if (path.startsWith("/") || /^[A-Za-z]:/.test(path)) return "absolute path";
  if (path.includes("\\")) return "backslash in path";
  // biome-ignore lint/suspicious/noControlCharactersInRegex: rejecting control characters is the point
  if (/[\u0000-\u001f\u007f]/.test(path)) return "control character in path";
  const segs = path.split("/");
  if (segs.some((s) => s === "" || s === "." || s === "..")) return "path traversal";
  if (segs.some((s) => s.length > 100)) return "segment too long";
  return null;
}

function decodeUtf8(bytes: Uint8Array): string | null {
  try {
    return new TextDecoder("utf-8", { fatal: true, ignoreBOM: true }).decode(bytes);
  } catch {
    return null;
  }
}

function luminance(hex: string): number {
  const c = [1, 3, 5].map((i) => Number.parseInt(hex.slice(i, i + 2), 16) / 255);
  const lin = c.map((v) => (v <= 0.03928 ? v / 12.92 : ((v + 0.055) / 1.055) ** 2.4));
  return 0.2126 * (lin[0] as number) + 0.7152 * (lin[1] as number) + 0.0722 * (lin[2] as number);
}

/** WCAG 2 contrast ratio of two #RRGGBB colors (alpha ignored). */
export function contrast(a: string, b: string): number {
  const la = luminance(a);
  const lb = luminance(b);
  return (Math.max(la, lb) + 0.05) / (Math.min(la, lb) + 0.05);
}

function folderPaths(folders: BlueprintFolder[] | undefined, prefix = ""): string[] {
  const out: string[] = [];
  for (const f of folders ?? []) {
    const p = prefix ? `${prefix}/${f.name}` : f.name;
    out.push(p, ...folderPaths(f.children, p));
  }
  return out;
}

function collectIcons(doc: unknown, out: string[]) {
  if (Array.isArray(doc)) for (const v of doc) collectIcons(v, out);
  else if (doc && typeof doc === "object")
    for (const [k, v] of Object.entries(doc)) {
      if (k === "icon" && typeof v === "string") out.push(v);
      else collectIcons(v, out);
    }
}

function collectPredicateTemplates(p: unknown, out: string[]) {
  if (Array.isArray(p)) for (const v of p) collectPredicateTemplates(v, out);
  else if (p && typeof p === "object")
    for (const [k, v] of Object.entries(p)) {
      if (k === "template" && Array.isArray(v)) out.push(...(v as string[]));
      else collectPredicateTemplates(v, out);
    }
}

function zodMessage(err: z.ZodError): string {
  return err.issues
    .slice(0, 3)
    .map((i) => `${i.path.join(".") || "(root)"}: ${i.message}`)
    .join("; ");
}

/** Validates the files of one pack. */
export function checkPackFiles(
  files: PackFile[],
  symlinks: string[] = [],
  options: CheckOptions = {},
): CheckResult {
  const strict = options.strict ?? false;
  const trust: Trust = options.trust ?? "third-party";
  const issues: Issue[] = [];
  const add = (code: IssueCode, severity: Severity, message: string, file?: string) =>
    issues.push(
      file === undefined ? { code, severity, message } : { code, severity, file, message },
    );

  // --- paths, counts, sizes
  const byPath = new Map<string, PackFile>();
  const lower = new Set<string>();
  let bytes = 0;
  for (const s of symlinks) add("path.symlink", "error", "symlinks are not allowed", s);
  for (const f of files) {
    const why = pathProblem(f.path);
    if (why) {
      add("path.unsafe", "error", why, f.path);
      continue;
    }
    const l = f.path.toLowerCase();
    if (lower.has(l)) add("path.duplicate", "error", "two files differ only in case", f.path);
    lower.add(l);
    byPath.set(f.path, f);
    bytes += f.bytes.length;
    if (f.bytes.length > rules.limits.maxFileBytes)
      add("file.size", "error", `file is over ${rules.limits.maxFileBytes} bytes`, f.path);
  }
  if (files.length + symlinks.length > rules.limits.maxFiles)
    add("file.too-many", "error", `more than ${rules.limits.maxFiles} files`);
  if (bytes > rules.limits.maxBytes)
    add("file.too-large", "error", `more than ${rules.limits.maxBytes} bytes`);

  const readJson = (path: string): { ok: true; value: unknown } | { ok: false } => {
    const f = byPath.get(path);
    if (!f) return { ok: false };
    const text = decodeUtf8(f.bytes);
    if (text === null) {
      add("json.invalid", "error", "not UTF-8", path);
      return { ok: false };
    }
    try {
      return { ok: true, value: JSON.parse(text) };
    } catch (e) {
      add("json.invalid", "error", (e as Error).message, path);
      return { ok: false };
    }
  };

  // --- plugin.json
  let plugin: z.infer<typeof PluginManifest> | null = null;
  if (!byPath.has("plugin.json")) add("plugin.missing", "error", "plugin.json is missing");
  else {
    const raw = readJson("plugin.json");
    if (raw.ok) {
      const r = PluginManifest.safeParse(raw.value);
      if (!r.success) add("plugin.schema", "error", zodMessage(r.error), "plugin.json");
      else {
        plugin = r.data;
        for (const k of Object.keys(r.data))
          if (!(PLUGIN_FIELDS as readonly string[]).includes(k))
            add("plugin.unknown-field", "warning", `unknown field ${k}`, "plugin.json");
      }
    }
  }

  // --- layout
  const kindFiles = new Map<Kind, string[]>(KINDS.map((k) => [k, []]));
  const skillDirs = new Set<string>();
  let hasPackDir = false;
  for (const path of byPath.keys()) {
    const segs = path.split("/");
    const top = segs[0] as string;
    if (segs.length === 1) {
      if (!rules.topLevelAllowed.includes(path))
        add("path.unknown", "warning", "unexpected file at the pack root", path);
      continue;
    }
    if (path === ".claude-plugin/plugin.json") continue;
    if (!rules.topLevelDirsAllowed.includes(top)) {
      add("path.unknown", "warning", "unexpected folder at the pack root", path);
      continue;
    }
    if (top === "skills") {
      if (segs.length >= 3) skillDirs.add(segs[1] as string);
      else add("path.unknown", "warning", "skills/ holds one folder per skill", path);
      continue;
    }
    if (top !== "dev.liso") continue;
    hasPackDir = true;
    if (path === PACK_FILE) continue;
    const name = segs[segs.length - 1] as string;
    const dir = segs.slice(1, -1).join("/");
    const kind = KIND_DIRS[dir];
    const ext = name.includes(".") ? name.slice(name.lastIndexOf(".")) : "";
    const allowed = kind
      ? (rules.kindDirs as Record<string, { ext: string[] }>)[dir]?.ext
      : undefined;
    if (!kind || !allowed?.includes(ext) || !FILE_NAME.test(name)) {
      add(
        "path.unknown",
        "error",
        "not a known pack file (see the kind folders in FORMAT.md)",
        path,
      );
      continue;
    }
    kindFiles.get(kind)?.push(path);
  }
  for (const k of KINDS) kindFiles.get(k)?.sort();

  const ext = plugin?.extensions?.["dev.liso"];
  if (plugin && hasPackDir && !ext)
    add(
      "plugin.extension-missing",
      "error",
      'dev.liso/ exists but plugin.json has no extensions["dev.liso"]',
      "plugin.json",
    );
  if (plugin && ext && !byPath.has(PACK_FILE))
    add("pack.missing", "error", "dev.liso/pack.json is missing");
  if (ext) {
    const r = LisoExtension.safeParse(ext);
    if (!r.success)
      add("plugin.schema", "error", `extensions.dev.liso: ${zodMessage(r.error)}`, "plugin.json");
  }

  // --- mcp.json
  if (byPath.has("mcp.json")) {
    const raw = readJson("mcp.json");
    if (raw.ok) {
      const r = McpManifest.safeParse(raw.value);
      if (!r.success) add("mcp.schema", "error", zodMessage(r.error), "mcp.json");
    }
  }

  // --- skills
  for (const s of [...skillDirs].sort()) {
    const path = `skills/${s}/SKILL.md`;
    const f = byPath.get(path);
    const text = f ? decodeUtf8(f.bytes) : null;
    const problem = text === null ? "SKILL.md is missing or not UTF-8" : skillProblem(text, s);
    if (problem) add("skill.invalid", "error", problem, path);
  }

  // --- pack.json
  let manifest: z.infer<typeof PackManifest> | null = null;
  if (byPath.has(PACK_FILE)) {
    const raw = readJson(PACK_FILE);
    if (raw.ok) {
      const r = PackManifest.safeParse(raw.value);
      if (!r.success) add("pack.schema", "error", zodMessage(r.error), PACK_FILE);
      else manifest = r.data;
    }
    if (raw.ok)
      for (const h of scanJson(raw.value))
        add("secret.literal", "error", `${h.path} looks like a ${h.kind}`, PACK_FILE);
  }
  if (manifest?.id.startsWith(rules.reservedPackIdPrefix) && trust !== "first-party")
    add(
      "id.reserved",
      "error",
      `pack ids starting with ${rules.reservedPackIdPrefix} are first-party`,
      PACK_FILE,
    );
  if (manifest)
    for (const k of KINDS) {
      const declared = manifest.kinds[k] ?? 0;
      const actual = kindFiles.get(k)?.length ?? 0;
      if (declared !== actual)
        add(
          "pack.kinds-mismatch",
          "error",
          `kinds.${k} says ${declared}, the pack has ${actual}`,
          PACK_FILE,
        );
    }

  // --- parse kind documents
  const parse = <S extends z.ZodType>(kind: Kind, schema: S) => {
    const out: Array<{ path: string; doc: z.infer<S>; raw: unknown }> = [];
    for (const path of kindFiles.get(kind) ?? []) {
      const raw = readJson(path);
      if (!raw.ok) continue;
      const r = schema.safeParse(raw.value);
      if (!r.success) add("schema.invalid", "error", zodMessage(r.error), path);
      else out.push({ path, doc: r.data, raw: raw.value });
    }
    return out;
  };
  const templates = parse("templates", Template);
  const blueprints = parse("blueprints", Blueprint);
  const domains = parse("domains", Domains);
  const policies = parse("policies", Policy);
  const importers = parse("importers", Importer);
  const audits = parse("audits", Audit);
  const themes = parse("themes", Theme);
  const cliPlugins = parse("cliPlugins", CliPlugin);

  // --- ids
  const ids = new Map<string, string>();
  for (const { path, doc } of [
    ...templates,
    ...blueprints,
    ...domains,
    ...policies,
    ...importers,
    ...audits,
    ...themes,
    ...cliPlugins,
  ] as Array<{ path: string; doc: { id: string } }>) {
    if (ids.has(doc.id))
      add("id.duplicate", "error", `id ${doc.id} is also used by ${ids.get(doc.id)}`, path);
    else ids.set(doc.id, path);
    if (doc.id.startsWith(rules.reservedItemIdPrefix) && trust !== "first-party")
      add(
        "id.reserved",
        "error",
        `ids starting with ${rules.reservedItemIdPrefix} are first-party`,
        path,
      );
  }

  // --- reference resolution
  const localTemplates = new Map(templates.map((t) => [t.doc.id, t.doc]));
  const localPolicies = new Set(policies.map((p) => p.doc.id));
  const localWordlists = new Set(
    (kindFiles.get("wordlists") ?? []).map((p) => p.slice(p.lastIndexOf("/") + 1, -".txt".length)),
  );
  const context = options.context ?? [];
  const findTemplate = (id: string) => {
    const local = localTemplates.get(id);
    if (local) return { found: true as const, template: local };
    for (const c of context) {
      const t = c.templates.get(id);
      if (t) return { found: true as const, template: t };
    }
    // Ids in the first-party namespace ship with the app; accepted unless a context was given.
    if (id.startsWith(rules.reservedItemIdPrefix) && context.length === 0)
      return { found: true as const, template: null };
    return { found: false as const, template: null };
  };
  const refTemplate = (id: string, path: string, where: string) => {
    const r = findTemplate(id);
    if (!r.found) add("ref.unresolved", "error", `${where}: template ${id} not found`, path);
    return r.template;
  };
  const refField = (
    tpl: z.infer<typeof Template> | null,
    key: string,
    path: string,
    where: string,
  ) => {
    if (tpl && !tpl.fields.some((f) => f.key === key))
      add("ref.unresolved", "error", `${where}: ${tpl.id} has no field ${key}`, path);
  };
  const refPolicy = (id: string, path: string, where: string) => {
    if (localPolicies.has(id) || context.some((c) => c.policies.has(id))) return;
    if (id.startsWith(rules.reservedItemIdPrefix) && context.length === 0) return;
    add("ref.unresolved", "error", `${where}: policy ${id} not found`, path);
  };
  const iconFiles = new Set(kindFiles.get("icons") ?? []);
  const refIcons = (doc: unknown, path: string) => {
    const icons: string[] = [];
    collectIcons(doc, icons);
    for (const i of icons)
      if (i.startsWith("looks/") && !iconFiles.has(`dev.liso/${i}`))
        add("ref.unresolved", "error", `icon ${i} not found`, path);
  };
  if (manifest) refIcons(manifest, PACK_FILE);

  // --- secret scan (everything a user could copy into an item)
  for (const group of [templates, blueprints, policies, importers, audits, cliPlugins])
    for (const { path, raw } of group as Array<{ path: string; raw: unknown }>)
      for (const h of scanJson(raw))
        add("secret.literal", "error", `${h.path} looks like a ${h.kind}`, path);

  // --- templates
  for (const { path, doc } of templates) {
    refIcons(doc, path);
    const keys = new Set<string>();
    for (const [i, f] of doc.fields.entries()) {
      const layout = (LAYOUT_FIELD_TYPES as readonly string[]).includes(f.type);
      if (!layout && !f.key)
        add("template.key-missing", "error", `fields[${i}] (${f.type}) needs a key`, path);
      if (f.key) {
        if (keys.has(f.key))
          add("template.key-duplicate", "error", `field key ${f.key} is used twice`, path);
        keys.add(f.key);
      }
      if (f.type === "choices" && !(f.choices && f.choices.length > 0))
        add(
          "template.choices-missing",
          "error",
          `fields[${i}] has type choices but no choices`,
          path,
        );
      if (f.min !== undefined && f.max !== undefined && f.min > f.max)
        add("range.invalid", "error", `fields[${i}] min is above max`, path);
      if (f.validation) {
        const r = checkRegex(f.validation.pattern);
        if (r) add(r, "error", `fields[${i}].validation.pattern`, path);
      }
      if (f.generator) refPolicy(f.generator, path, `fields[${i}].generator`);
    }
    if (doc.primaryField) {
      const pf = doc.fields.find((f) => f.key === doc.primaryField);
      if (!pf || (LAYOUT_FIELD_TYPES as readonly string[]).includes(pf.type))
        add(
          "template.primary-field",
          "error",
          `primaryField ${doc.primaryField} is not a field`,
          path,
        );
    }
  }

  // --- blueprints
  for (const { path, doc } of blueprints) {
    refIcons(doc, path);
    const folders = new Set(folderPaths(doc.folders));
    for (const [i, item] of (doc.items ?? []).entries()) {
      refTemplate(item.template, path, `items[${i}]`);
      if (item.folder !== undefined && !folders.has(item.folder))
        add("ref.unresolved", "error", `items[${i}].folder ${item.folder} is not in folders`, path);
    }
    for (const [i, v] of (doc.smartViews ?? []).entries()) {
      const s = predicateSize(v.where);
      if (s.depth > rules.limits.maxPredicateDepth || s.nodes > rules.limits.maxPredicateNodes)
        add("predicate.limits", "error", `smartViews[${i}] is too deep or too large`, path);
      const refs: string[] = [];
      collectPredicateTemplates(v.where, refs);
      for (const r of refs) refTemplate(r, path, `smartViews[${i}]`);
    }
  }

  // --- domains
  const equivalences: EquivalenceSummary[] = [];
  const seenDomains = new Map<string, string>();
  const elevated = trust === "first-party" || trust === "reviewed";
  for (const { path, doc } of domains) {
    for (const g of doc.equivalences ?? []) {
      let hijack = false;
      for (const d of g.domains) {
        if (registrableDomain(d) !== d)
          add(
            "domain.not-registrable",
            "error",
            `${g.id}: ${d} is not a registrable domain (eTLD+1)`,
            path,
          );
        if (seenDomains.has(d))
          add(
            "domain.duplicate",
            "error",
            `${d} is in groups ${seenDomains.get(d)} and ${g.id}`,
            path,
          );
        else seenDomains.set(d, g.id);
        if (!elevated && PROTECTED.has(d)) hijack = true;
      }
      if (hijack)
        add(
          "domain.hijack",
          "error",
          `${g.id}: a ${trust} pack may not add equivalences for protected domains`,
          path,
        );
      else if (!elevated)
        add(
          "domain.suggestion-only",
          "info",
          `${g.id}: suggestion only; never autofills until the user confirms`,
          path,
        );
      equivalences.push({
        id: g.id,
        owner: g.owner,
        domains: g.domains,
        use: elevated ? "autofill" : "suggestion",
      });
    }
    for (const [i, a] of (doc.apps ?? []).entries()) {
      const reg = registrableDomain(a.domain);
      if (reg === null)
        add("domain.not-registrable", "error", `apps[${i}]: ${a.domain} is a public suffix`, path);
      if (!elevated && (PROTECTED.has(a.domain) || (reg !== null && PROTECTED.has(reg))))
        add(
          "domain.hijack",
          "error",
          `apps[${i}]: a ${trust} pack may not link apps to ${a.domain}`,
          path,
        );
    }
    for (const [i, h] of (doc.formHints ?? []).entries())
      if (registrableDomain(h.domain) === null)
        add(
          "domain.not-registrable",
          "error",
          `formHints[${i}]: ${h.domain} is a public suffix`,
          path,
        );
    for (const rule of doc.rules ?? [])
      for (const domain of rule.domains)
        if (registrableDomain(domain) !== domain) {
          add("domain.not-registrable", "error", `rules: ${domain} is not registrable`, path);
        }
    for (const [i, t] of (doc.twoFactor ?? []).entries())
      if (registrableDomain(t.domain) === null)
        add(
          "domain.not-registrable",
          "error",
          `twoFactor[${i}]: ${t.domain} is a public suffix`,
          path,
        );
    for (const [i, c] of (doc.passwordChange ?? []).entries()) {
      const reg = registrableDomain(c.domain);
      const host = urlHost(c.url);
      if (reg === null)
        add(
          "domain.not-registrable",
          "error",
          `passwordChange[${i}]: ${c.domain} is a public suffix`,
          path,
        );
      else if (!host || registrableDomain(host) !== reg)
        add(
          "domain.change-url-mismatch",
          "error",
          `passwordChange[${i}]: ${c.url} is not on ${reg}`,
          path,
        );
    }
  }

  // --- policies and wordlists
  const refWordlist = (ref: string, path: string) => {
    const slash = ref.indexOf("/");
    if (slash < 0) {
      if (!localWordlists.has(ref))
        add("ref.unresolved", "error", `wordlist ${ref} not found`, path);
      return;
    }
    const pack = ref.slice(0, slash);
    const name = ref.slice(slash + 1);
    const ctx = context.find((c) => c.id === pack);
    if (ctx ? !ctx.wordlists.has(name) : !(manifest?.requires ?? []).includes(pack))
      add("ref.unresolved", "error", `wordlist ${ref} not found (list ${pack} in requires)`, path);
  };
  for (const { path, doc } of policies) {
    const range = doc.kind === "passphrase" ? doc.words : doc.length;
    if (range.min > range.max || range.default < range.min || range.default > range.max)
      add("range.invalid", "error", "min <= default <= max is required", path);
    if (doc.kind === "password") {
      const classes = [doc.lower, doc.upper, doc.digits, doc.symbols].filter(Boolean).length;
      if (classes === 0)
        add("range.invalid", "error", "at least one character class is required", path);
      if ((doc.minEach ?? 0) * classes > range.min)
        add(
          "range.invalid",
          "error",
          "minEach for every class does not fit the minimum length",
          path,
        );
    }
    if (doc.kind === "passphrase") refWordlist(doc.wordlist, path);
  }
  for (const path of kindFiles.get("wordlists") ?? []) {
    const f = byPath.get(path) as PackFile;
    const problem = wordlistProblem(f.bytes);
    if (problem) add("wordlist.invalid", "error", problem, path);
  }

  // --- importers
  for (const { path, doc } of importers) {
    if (doc.format === "json" && !doc.json)
      add("importer.config", "error", "json importers need json.root", path);
    if (doc.format === "csv" && doc.json)
      add("importer.config", "error", "csv importers cannot have json", path);
    if (doc.format === "json" && doc.csv)
      add("importer.config", "error", "json importers cannot have csv", path);
    for (const [i, rule] of doc.rules.entries()) {
      const tpl = refTemplate(rule.template, path, `rules[${i}]`);
      for (const key of Object.keys(rule.fields)) refField(tpl, key, path, `rules[${i}].fields`);
    }
  }

  // --- audits
  for (const { path, doc } of audits) {
    const s = predicateSize(doc.where);
    if (s.depth > rules.limits.maxPredicateDepth || s.nodes > rules.limits.maxPredicateNodes)
      add("predicate.limits", "error", "where is too deep or too large", path);
    const refs = [...(doc.templates ?? [])];
    collectPredicateTemplates(doc.where, refs);
    for (const r of refs) refTemplate(r, path, "templates");
  }

  // --- looks
  let defaults = 0;
  const themeIds = new Set(themes.map((t) => t.doc.id));
  for (const { path, doc } of themes) {
    if (doc.default) defaults++;
    if (doc.pair && !themeIds.has(doc.pair))
      add("ref.unresolved", "error", `pair ${doc.pair} not found`, path);
    const t = doc.tokens;
    const pairs: Array<[string, string, string, number]> = [
      ["text", t.text, t.background, rules.contrast.minText],
      ["text on surface", t.text, t.surface, rules.contrast.minText],
      ["onPrimary", t.onPrimary, t.primary, rules.contrast.minText],
      ["primary", t.primary, t.background, rules.contrast.minLarge],
    ];
    for (const [name, fg, bg, min] of pairs) {
      const c = contrast(fg, bg);
      if (c < min)
        add("theme.contrast", "warning", `${name} contrast ${c.toFixed(2)} is below ${min}`, path);
    }
  }
  if (defaults > 1)
    add("theme.default-multiple", "error", "more than one theme says default", PACK_FILE);
  for (const path of kindFiles.get("icons") ?? []) {
    const f = byPath.get(path) as PackFile;
    if (f.bytes.length > rules.limits.maxSvgBytes) {
      add("svg.invalid", "error", `icon is over ${rules.limits.maxSvgBytes} bytes`, path);
      continue;
    }
    const text = decodeUtf8(f.bytes);
    if (text === null) {
      add("svg.invalid", "error", "not UTF-8", path);
      continue;
    }
    const r = checkSvg(text);
    if (r.code) add(r.code, "error", r.problems.slice(0, 3).join("; "), path);
  }

  // --- cli plugins
  for (const { path, doc } of cliPlugins) {
    const tpl = refTemplate(doc.template, path, "template");
    const names = new Set<string>();
    for (const e of doc.env ?? []) {
      if (BLOCKED_ENV.has(e.name) || rules.blockedEnvPrefixes.some((p) => e.name.startsWith(p)))
        add("cli.env-blocked", "error", `${e.name} cannot be set by a pack`, path);
      if (names.has(e.name)) add("cli.duplicate", "error", `${e.name} is bound twice`, path);
      names.add(e.name);
      refField(tpl, e.field, path, `env ${e.name}`);
    }
    for (const f of doc.flags ?? []) {
      if (names.has(f.flag)) add("cli.duplicate", "error", `${f.flag} is bound twice`, path);
      names.add(f.flag);
      refField(tpl, f.field, path, `flag ${f.flag}`);
    }
  }

  // --- result
  const severityOf = (i: Issue): Severity =>
    strict && i.severity === "warning" ? "error" : i.severity;
  const errors = issues
    .filter((i) => severityOf(i) === "error")
    .map((i) => ({ ...i, severity: "error" as const }));
  const warnings = issues.filter((i) => severityOf(i) === "warning");
  const notices = issues.filter((i) => i.severity === "info");
  const kinds: Partial<Record<Kind, number>> = {};
  for (const k of KINDS) {
    const n = kindFiles.get(k)?.length ?? 0;
    if (n) kinds[k] = n;
  }
  return {
    ok: errors.length === 0,
    trust,
    strict,
    errors,
    warnings,
    notices,
    pack: manifest ? { id: manifest.id, title: manifest.title, kinds } : null,
    plugin: plugin ? { name: plugin.name, version: plugin.version } : null,
    equivalences,
    files: files.length,
    bytes,
    checked: {
      id: manifest?.id ?? null,
      plugin: plugin?.name ?? null,
      templates: localTemplates,
      wordlists: localWordlists,
      policies: localPolicies,
    },
  };
}

/** Problems with a wordlist file, or null. */
export function wordlistProblem(bytes: Uint8Array): string | null {
  if (bytes.length > rules.limits.maxWordlistBytes)
    return `over ${rules.limits.maxWordlistBytes} bytes`;
  const text = decodeUtf8(bytes);
  if (text === null) return "not UTF-8";
  const lines = text.split("\n");
  if (lines[lines.length - 1] === "") lines.pop();
  const words = new Set<string>();
  for (const [i, raw] of lines.entries()) {
    const line = raw.endsWith("\r") ? raw.slice(0, -1) : raw;
    const word = line.replace(/^[0-9]+\t/, "");
    if (!/^\S+$/.test(word)) return `line ${i + 1} is not a single word`;
    if (words.has(word)) return `line ${i + 1} repeats ${word}`;
    words.add(word);
  }
  if (words.size < rules.limits.minWordlistWords)
    return `fewer than ${rules.limits.minWordlistWords} words`;
  return null;
}

/** Problems with a SKILL.md (front matter with a name matching its folder and a description). */
export function skillProblem(text: string, folder: string): string | null {
  const m = /^﻿?---\r?\n([\s\S]*?)\r?\n---\r?\n?([\s\S]*)$/.exec(text);
  if (!m) return "SKILL.md must start with front matter between --- lines";
  const meta: Record<string, string> = {};
  for (const line of (m[1] ?? "").split(/\r?\n/)) {
    const kv = /^([A-Za-z0-9_-]+):\s*(.*)$/.exec(line);
    if (kv?.[1]) meta[kv[1]] = (kv[2] ?? "").trim().replace(/^(["'])(.*)\1$/, "$2");
  }
  const name = meta.name ?? "";
  if (!/^[a-z0-9][a-z0-9_-]{0,62}$/.test(name))
    return "name must be lowercase letters, digits, - or _";
  if (name !== folder) return `name ${name} must match its folder ${folder}`;
  if (!meta.description) return "description is required";
  return null;
}

/** Checks a pack folder. */
export function checkPack(dir: string, options: CheckOptions = {}): CheckResult {
  const { files, symlinks } = readPackDir(dir);
  return checkPackFiles(files, symlinks, options);
}
