// SPDX-License-Identifier: Apache-2.0
/**
 * Loads bundled packs from already-parsed JSON (the extension bundles `packs/core-*` at build
 * time; nothing is fetched). Validates each document with the `@liso/pack-formats` schemas.
 * This is not the full `checkPack` validator (secret scan, SVG, file limits): use it only for
 * packs that passed `@liso/pack-check` in CI (first-party / gallery builds).
 */
import type { ItemTemplateRef } from "@liso/contracts";
import { Domains, PackManifest, Policy, Template } from "@liso/pack-formats";
import { DomainMatcher } from "../autofill/domains.js";
import { generateFromPolicy, parseWordlist } from "../autofill/generator.js";

/** `first-party` and `reviewed` (gallery) equivalences may autofill; `unreviewed` only suggest. */
export type PackTrust = "first-party" | "reviewed" | "unreviewed";

export interface PackBundle {
  /** Parsed `dev.liso/pack.json`. */
  manifest: unknown;
  trust: PackTrust;
  /** Parsed `dev.liso/templates/*.json`. */
  templates?: unknown[];
  /** Parsed `dev.liso/domains/*.json`. */
  domains?: unknown[];
  /** Parsed `dev.liso/policies/*.json`. */
  policies?: unknown[];
  /** `dev.liso/wordlists/<name>.txt` contents by `<name>`. */
  wordlists?: Record<string, string>;
}

export interface LoadedPack {
  id: string;
  title: string;
  trust: PackTrust;
  requires: string[];
}

export interface PackLoadReport {
  packId: string | null;
  errors: string[];
}

const MIN_WORDS = 1024;
const MAX_WORDLIST_BYTES = 1024 * 1024;

export class PackRegistry {
  readonly domains = new DomainMatcher();
  private readonly packList: LoadedPack[] = [];
  private readonly templateMap = new Map<string, { template: Template; packId: string }>();
  private readonly policyMap = new Map<string, { policy: Policy; packId: string }>();
  private readonly wordlistMap = new Map<string, string[]>();

  /** Loads one pack. Invalid documents are skipped and reported; the rest still load. */
  load(bundle: PackBundle): PackLoadReport {
    const errors: string[] = [];
    const m = PackManifest.safeParse(bundle.manifest);
    if (!m.success) return { packId: null, errors: [`pack.json: ${m.error.message}`] };
    const packId = m.data.id;
    if (this.packList.some((p) => p.id === packId))
      return { packId, errors: ["pack already loaded"] };
    this.packList.push({
      id: packId,
      title: m.data.title,
      trust: bundle.trust,
      requires: m.data.requires ?? [],
    });

    (bundle.templates ?? []).forEach((raw, i) => {
      const t = Template.safeParse(raw);
      if (!t.success) errors.push(`templates[${i}]: ${t.error.message}`);
      else if (!this.templateMap.has(t.data.id))
        this.templateMap.set(t.data.id, { template: t.data, packId });
    });
    (bundle.domains ?? []).forEach((raw, i) => {
      const d = Domains.safeParse(raw);
      if (!d.success) errors.push(`domains[${i}]: ${d.error.message}`);
      else this.domains.addDocument(d.data, { elevated: bundle.trust !== "unreviewed" });
    });
    (bundle.policies ?? []).forEach((raw, i) => {
      const p = Policy.safeParse(raw);
      if (!p.success) errors.push(`policies[${i}]: ${p.error.message}`);
      else if (!this.policyMap.has(p.data.id))
        this.policyMap.set(p.data.id, { policy: p.data, packId });
    });
    for (const [name, text] of Object.entries(bundle.wordlists ?? {})) {
      if (text.length > MAX_WORDLIST_BYTES) {
        errors.push(`wordlists/${name}: over 1 MB`);
        continue;
      }
      const words = parseWordlist(text);
      if (words.length < MIN_WORDS) {
        errors.push(`wordlists/${name}: fewer than ${MIN_WORDS} words`);
        continue;
      }
      this.wordlistMap.set(`${packId}/${name}`, words);
    }
    return { packId, errors };
  }

  loadAll(bundles: PackBundle[]): PackLoadReport[] {
    return bundles.map((b) => this.load(b));
  }

  packs(): readonly LoadedPack[] {
    return this.packList;
  }

  template(id: string): Template | undefined {
    return this.templateMap.get(id)?.template;
  }

  templates(): Template[] {
    return [...this.templateMap.values()].map((t) => t.template);
  }

  /** The `ItemRecord.template` reference for a pack template. */
  templateRef(id: string): ItemTemplateRef | undefined {
    const t = this.templateMap.get(id);
    return t
      ? { pack_id: t.packId, template_id: t.template.id, template_version: t.template.version }
      : undefined;
  }

  policy(id: string): Policy | undefined {
    return this.policyMap.get(id)?.policy;
  }

  policies(): Policy[] {
    return [...this.policyMap.values()].map((p) => p.policy);
  }

  /** Resolves a wordlist ref (`name` relative to `fromPackId`, or `<pack-id>/<name>`). */
  wordlist(ref: string, fromPackId?: string): string[] | undefined {
    if (ref.includes("/")) return this.wordlistMap.get(ref);
    if (fromPackId) return this.wordlistMap.get(`${fromPackId}/${ref}`);
    for (const [k, v] of this.wordlistMap) if (k.endsWith(`/${ref}`)) return v;
    return undefined;
  }

  /** Generates a value with a loaded policy (resolving its wordlist). */
  generate(policyId: string, opts: { length?: number; words?: number } = {}): string {
    const entry = this.policyMap.get(policyId);
    if (!entry) throw new RangeError(`unknown policy ${policyId}`);
    const wordlist =
      entry.policy.kind === "passphrase"
        ? this.wordlist(entry.policy.wordlist, entry.packId)
        : undefined;
    return generateFromPolicy(entry.policy, { ...opts, ...(wordlist ? { wordlist } : {}) });
  }
}
