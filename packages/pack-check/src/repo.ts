// SPDX-License-Identifier: Apache-2.0
/**
 * Checks every pack in the Liso repository with --strict: first-party packs under packs/ (and the
 * agent kit) together, so cross-pack references resolve, and examples/* as third-party packs.
 */
import { existsSync, readdirSync, statSync } from "node:fs";
import { join } from "node:path";
import { type CheckResult, checkPack, type Trust } from "./check.ts";

export interface RepoPackResult {
  dir: string;
  trust: Trust;
  result: CheckResult;
}

const packDirs = (parent: string) =>
  existsSync(parent)
    ? readdirSync(parent)
        .map((n) => join(parent, n))
        .filter((d) => statSync(d).isDirectory() && existsSync(join(d, "plugin.json")))
        .sort()
    : [];

export function checkRepoPacks(root: string): RepoPackResult[] {
  const firstParty = [...packDirs(join(root, "packs")), join(root, "agent-kit")].filter((d) =>
    existsSync(join(d, "plugin.json")),
  );
  const context = firstParty.map((d) => checkPack(d, { trust: "first-party" }).checked);
  const out: RepoPackResult[] = [];
  for (const [i, dir] of firstParty.entries()) {
    const others = context.filter((_, j) => j !== i);
    out.push({
      dir,
      trust: "first-party",
      result: checkPack(dir, { strict: true, trust: "first-party", context: others }),
    });
  }
  for (const dir of packDirs(join(root, "examples")))
    out.push({
      dir,
      trust: "third-party",
      result: checkPack(dir, { strict: true, trust: "third-party" }),
    });
  return out;
}
