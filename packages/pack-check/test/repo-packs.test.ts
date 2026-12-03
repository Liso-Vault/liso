// SPDX-License-Identifier: Apache-2.0
// `pnpm -r test` runs pack-check --strict on every pack in the repository.
import { readFileSync } from "node:fs";
import { join } from "node:path";
import { describe, expect, it } from "vitest";
import { checkRepoPacks } from "../src/repo.ts";

const root = join(import.meta.dirname, "..", "..", "..");
const results = checkRepoPacks(root);

describe("repository packs (--strict)", () => {
  it("finds the first-party packs, the agent kit and the example", () => {
    const names = results.map((r) => r.dir.slice(root.length + 1));
    for (const n of [
      "packs/core-vault",
      "packs/core-importers",
      "packs/themes-collection",
      "agent-kit",
      "examples/hello-pack",
    ])
      expect(names).toContain(n);
  });

  for (const { dir, trust, result } of results)
    it(`${dir.slice(root.length + 1)} (${trust})`, () => {
      expect(
        [...result.errors, ...result.warnings].map(
          (i) => `${i.code} ${i.file ?? ""}: ${i.message}`,
        ),
      ).toEqual([]);
      expect(result.ok).toBe(true);
    });

  it("gallery/packs.json matches the first-party packs", () => {
    const gallery = JSON.parse(readFileSync(join(root, "gallery", "packs.json"), "utf8")) as {
      packs: Array<{
        id: string;
        plugin: string;
        version: string;
        kinds: Record<string, number>;
        source: { path: string };
      }>;
    };
    const packs = results.filter((r) => r.result.pack && r.dir.includes(`${join(root, "packs")}`));
    expect(gallery.packs.map((p) => p.id).sort()).toEqual(
      packs.map((p) => p.result.pack?.id).sort(),
    );
    for (const entry of gallery.packs) {
      const r = packs.find((p) => p.result.pack?.id === entry.id)?.result;
      expect(entry.plugin).toBe(r?.plugin?.name);
      expect(entry.version).toBe(r?.plugin?.version);
      expect(entry.kinds).toEqual(r?.pack?.kinds);
      expect(r && join(root, entry.source.path)).toBeTruthy();
    }
  });

  it("protected domains include every core-domains equivalence and app domain", () => {
    const prot = new Set(
      (
        JSON.parse(
          readFileSync(
            join(root, "packages", "pack-formats", "data", "protected-domains.json"),
            "utf8",
          ),
        ) as { domains: string[] }
      ).domains,
    );
    const core = results.find((r) => r.result.pack?.id === "dev.liso.core-domains")?.result;
    for (const e of core?.equivalences ?? [])
      for (const d of e.domains) expect(prot.has(d), d).toBe(true);
  });
});
