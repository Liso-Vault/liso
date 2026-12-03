#!/usr/bin/env node
// SPDX-License-Identifier: Apache-2.0
/**
 * pack-check [--strict] [--json] [--trust first-party|reviewed|third-party] [--context <dir>]... <dir>...
 *
 * Checks each pack folder. When several are given, each one's template and wordlist refs are
 * resolved against the others (and any --context packs), so first-party packs check together.
 */
import { existsSync, statSync } from "node:fs";
import { resolve } from "node:path";
import { type CheckedPack, type CheckResult, checkPack, type Trust } from "./check.ts";

const USAGE =
  "usage: pack-check [--strict] [--json] [--trust first-party|reviewed|third-party] [--context <dir>]... <dir>...";

function main(argv: string[]): number {
  let strict = false;
  let json = false;
  let trust: Trust = "third-party";
  const dirs: string[] = [];
  const contextDirs: string[] = [];
  for (let i = 0; i < argv.length; i++) {
    const a = argv[i] as string;
    if (a === "--strict") strict = true;
    else if (a === "--json") json = true;
    else if (a === "--trust") {
      const t = argv[++i];
      if (t !== "first-party" && t !== "reviewed" && t !== "third-party") {
        console.error(USAGE);
        return 2;
      }
      trust = t;
    } else if (a === "--context") contextDirs.push(argv[++i] ?? "");
    else if (a === "-h" || a === "--help") {
      console.log(USAGE);
      return 0;
    } else if (a.startsWith("-")) {
      console.error(`unknown option ${a}\n${USAGE}`);
      return 2;
    } else dirs.push(a);
  }
  if (!dirs.length) {
    console.error(USAGE);
    return 2;
  }
  for (const d of [...dirs, ...contextDirs])
    if (!existsSync(d) || !statSync(d).isDirectory()) {
      console.error(`not a folder: ${d}`);
      return 2;
    }
  const first = new Map<string, CheckedPack>();
  for (const d of [...dirs, ...contextDirs]) first.set(resolve(d), checkPack(d, { trust }).checked);
  const results: Array<{ dir: string; result: CheckResult }> = [];
  for (const d of dirs) {
    const context = [...first.entries()].filter(([k]) => k !== resolve(d)).map(([, v]) => v);
    results.push({ dir: d, result: checkPack(d, { strict, trust, context }) });
  }
  if (json) {
    console.log(
      JSON.stringify(
        results.map(({ dir, result: { checked: _c, ...r } }) => ({ dir, ...r })),
        null,
        2,
      ),
    );
  } else {
    for (const { dir, result: r } of results) {
      const name = r.pack ? `${r.pack.id} (${r.pack.title})` : (r.plugin?.name ?? dir);
      console.log(
        `${r.ok ? "PASS" : "FAIL"} ${dir}: ${name}, ${r.files} files, ${r.bytes} bytes, trust ${r.trust}`,
      );
      if (r.pack)
        console.log(
          `  kinds: ${
            Object.entries(r.pack.kinds)
              .map(([k, n]) => `${k} ${n}`)
              .join(", ") || "none"
          }`,
        );
      for (const i of r.errors) console.log(`  error   ${i.code} ${i.file ?? ""}: ${i.message}`);
      for (const i of r.warnings) console.log(`  warning ${i.code} ${i.file ?? ""}: ${i.message}`);
      const suggestions = r.equivalences.filter((e) => e.use === "suggestion").length;
      if (suggestions)
        console.log(
          `  ${suggestions} domain equivalence group(s) are suggestion-only (not first-party)`,
        );
    }
  }
  return results.every((r) => r.result.ok) ? 0 : 1;
}

process.exitCode = main(process.argv.slice(2));
