// SPDX-License-Identifier: AGPL-3.0-only
/**
 * First-party packs bundled at build time (nothing is fetched at runtime): domain rules
 * (`core-domains`), templates (`core-vault`) and generator wordlists/policies (`core-wordlists`).
 * They passed `pack-check --strict` in CI, so their equivalences are trusted (PLAN §7).
 */
import { type PackBundle, PackRegistry } from "@liso/sync-ts";

const json = import.meta.glob<unknown>(
  [
    "../../../../packs/core-domains/dev.liso/**/*.json",
    "../../../../packs/core-vault/dev.liso/**/*.json",
    "../../../../packs/core-wordlists/dev.liso/**/*.json",
  ],
  { eager: true, import: "default" },
);
const text = import.meta.glob<string>("../../../../packs/core-wordlists/dev.liso/wordlists/*.txt", {
  eager: true,
  query: "?raw",
  import: "default",
});

const PACKS = ["core-domains", "core-vault", "core-wordlists"] as const;

function bundleOf(name: string): PackBundle {
  const prefix = `../../../../packs/${name}/dev.liso/`;
  const pick = (kind: string) =>
    Object.keys(json)
      .filter((k) => k.startsWith(`${prefix}${kind}/`))
      .sort()
      .map((k) => json[k]);
  const wordlists: Record<string, string> = {};
  for (const [k, v] of Object.entries(text)) {
    if (k.startsWith(`${prefix}wordlists/`)) wordlists[k.slice(k.lastIndexOf("/") + 1, -4)] = v;
  }
  return {
    manifest: json[`${prefix}pack.json`],
    trust: "first-party",
    templates: pick("templates"),
    domains: pick("domains"),
    policies: pick("policies"),
    wordlists,
  };
}

let registry: PackRegistry | null = null;

/** The bundled pack registry (built once per background lifetime). */
export function bundledPacks(): PackRegistry {
  if (registry) return registry;
  const r = new PackRegistry();
  for (const name of PACKS) {
    const rep = r.load(bundleOf(name));
    if (rep.errors.length)
      console.warn(`[liso] pack ${name}: ${rep.errors.length} invalid documents`);
  }
  registry = r;
  return r;
}
