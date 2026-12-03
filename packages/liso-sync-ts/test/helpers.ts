import { existsSync, readdirSync, readFileSync } from "node:fs";
import { fileURLToPath } from "node:url";
import { type PackBundle, PackRegistry, type PackTrust } from "../src/index.js";

export const repoRoot = fileURLToPath(new URL("../../../", import.meta.url));

function readJsonDir(dir: string): unknown[] {
  if (!existsSync(dir)) return [];
  return readdirSync(dir)
    .filter((f) => f.endsWith(".json"))
    .sort()
    .map((f) => JSON.parse(readFileSync(`${dir}/${f}`, "utf8")));
}

/** Reads a pack folder the way a bundler would inline it. */
export function readPack(dir: string, trust: PackTrust = "first-party"): PackBundle {
  const base = `${dir}/dev.liso`;
  const wordlists: Record<string, string> = {};
  if (existsSync(`${base}/wordlists`)) {
    for (const f of readdirSync(`${base}/wordlists`)) {
      if (f.endsWith(".txt"))
        wordlists[f.slice(0, -4)] = readFileSync(`${base}/wordlists/${f}`, "utf8");
    }
  }
  return {
    manifest: JSON.parse(readFileSync(`${base}/pack.json`, "utf8")),
    trust,
    templates: readJsonDir(`${base}/templates`),
    domains: readJsonDir(`${base}/domains`),
    policies: readJsonDir(`${base}/policies`),
    wordlists,
  };
}

export function corePacks(): PackRegistry {
  const r = new PackRegistry();
  for (const p of ["core-domains", "core-vault", "core-wordlists"]) {
    const rep = r.load(readPack(`${repoRoot}packs/${p}`));
    if (rep.errors.length) throw new Error(`${p}: ${rep.errors.join("; ")}`);
  }
  return r;
}
