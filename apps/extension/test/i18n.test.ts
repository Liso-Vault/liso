// SPDX-License-Identifier: AGPL-3.0-only
// English is the source locale; every UI string used in code exists in it, and every
// translated locale has the same keys and $n substitutions.
import { readdirSync, readFileSync, statSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import { describe, expect, it } from "vitest";

const root = join(dirname(fileURLToPath(import.meta.url)), "..");
const messages = JSON.parse(
  readFileSync(join(root, "public/_locales/en/messages.json"), "utf8"),
) as Record<string, { message: string; description?: string }>;

function walk(dir: string): string[] {
  return readdirSync(dir).flatMap((f) => {
    const p = join(dir, f);
    return statSync(p).isDirectory() ? walk(p) : /\.(ts|html)$/.test(f) ? [p] : [];
  });
}

describe("i18n", () => {
  it("every locale has exactly the English keys and substitutions", () => {
    const locales = readdirSync(join(root, "public/_locales")).filter((l) => l !== "en");
    expect(locales.length).toBeGreaterThanOrEqual(33);
    const subs = (m: string) => [...m.matchAll(/\$\d/g)].map((x) => x[0]).sort();
    for (const l of locales) {
      const tr = JSON.parse(
        readFileSync(join(root, "public/_locales", l, "messages.json"), "utf8"),
      ) as Record<string, { message: string }>;
      expect(Object.keys(tr), l).toEqual(Object.keys(messages));
      for (const [k, v] of Object.entries(messages)) {
        const msg = tr[k]?.message ?? "";
        expect(msg.trim(), `${l}:${k}`).not.toBe("");
        expect(subs(msg), `${l}:${k}`).toEqual(subs(v.message));
      }
    }
  });

  it("defines every key the code uses (t(), refusal_*, error_*)", () => {
    const used = new Set<string>();
    for (const file of walk(join(root, "src"))) {
      const src = readFileSync(file, "utf8");
      for (const m of src.matchAll(/\bt\("([A-Za-z0-9_]+)"/g)) used.add(m[1] as string);
      for (const m of src.matchAll(/__MSG_([A-Za-z0-9_]+)__/g)) used.add(m[1] as string);
    }
    for (const m of readFileSync(join(root, "wxt.config.ts"), "utf8").matchAll(
      /__MSG_([A-Za-z0-9_]+)__/g,
    ))
      used.add(m[1] as string);
    for (const r of [
      "locked",
      "not_http",
      "cross_origin_iframe",
      "invisible_field",
      "site_mismatch",
      "suggestion_unconfirmed",
      "homograph",
      "insecure_http",
    ])
      used.add(`refusal_${r}`);
    const missing = [...used].filter((k) => !messages[k]);
    expect(missing).toEqual([]);
    expect(used.size).toBeGreaterThan(80);
  });

  it("uses only $1..$9 substitutions and no empty messages", () => {
    for (const [k, v] of Object.entries(messages)) {
      expect(v.message.trim(), k).not.toBe("");
      expect(v.message, k).not.toMatch(/\$[A-Za-z_]/);
    }
  });
});
