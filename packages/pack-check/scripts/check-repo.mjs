#!/usr/bin/env node
// SPDX-License-Identifier: Apache-2.0
// `pnpm packs:check`: pack-check --strict on every pack under packs/, agent-kit/ and examples/.
import { relative, resolve } from "node:path";
import { checkRepoPacks } from "../dist/src/repo.js";

const root = resolve(process.argv[2] ?? resolve(import.meta.dirname, "..", "..", ".."));
let failed = 0;
for (const { dir, trust, result: r } of checkRepoPacks(root)) {
  const name = r.pack?.id ?? r.plugin?.name ?? dir;
  console.log(
    `${r.ok ? "PASS" : "FAIL"} ${relative(root, dir)} (${name}, ${trust}, ${r.files} files)`,
  );
  for (const i of [...r.errors, ...r.warnings])
    console.log(`  ${i.code} ${i.file ?? ""}: ${i.message}`);
  if (!r.ok) failed++;
}
process.exitCode = failed ? 1 : 0;
