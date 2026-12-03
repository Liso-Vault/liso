// SPDX-License-Identifier: Apache-2.0
/**
 * The shared fixtures in packages/pack-formats/fixtures. dart/liso_packs runs the same files
 * against the same expectations, so both validators agree on every code.
 */
import { cpSync, mkdtempSync, readFileSync, rmSync, symlinkSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { describe, expect, it } from "vitest";
import { checkPack, checkPackFiles, type Trust } from "../src/check.ts";

const FIXTURES = join(import.meta.dirname, "..", "..", "pack-formats", "fixtures");
const expectations = JSON.parse(
  readFileSync(join(FIXTURES, "expectations.json"), "utf8"),
) as Record<
  string,
  { trust: Trust; strict: boolean; ok: boolean; codes: string[]; notices?: string[] }
>;

const codes = (issues: Array<{ code: string }>) => [...new Set(issues.map((i) => i.code))].sort();

describe("shared fixtures", () => {
  for (const [name, exp] of Object.entries(expectations)) {
    it(name, () => {
      const r = checkPack(join(FIXTURES, name), { trust: exp.trust, strict: exp.strict });
      expect({ ok: r.ok, codes: codes([...r.errors, ...r.warnings]) }).toEqual({
        ok: exp.ok,
        codes: exp.codes,
      });
      expect(codes(r.notices)).toEqual(exp.notices ?? []);
    });
  }

  it("every malicious fixture named in PLAN §14 phase 2 is rejected", () => {
    for (const n of ["domain-hijack", "svg-script", "secret-literal", "traversal-ref"])
      expect(expectations[`invalid/${n}`]?.ok).toBe(false);
  });

  it("rejects symlinks", () => {
    const dir = mkdtempSync(join(tmpdir(), "pack-check-"));
    try {
      cpSync(join(FIXTURES, "valid", "minimal"), dir, { recursive: true });
      symlinkSync("/etc/passwd", join(dir, "dev.liso", "templates", "passwd.json"));
      const r = checkPack(dir, { strict: true });
      expect(codes(r.errors)).toEqual(["path.symlink"]);
    } finally {
      rmSync(dir, { recursive: true, force: true });
    }
  });

  it("rejects traversal and absolute paths in file lists", () => {
    const base = checkPack(join(FIXTURES, "valid", "minimal"));
    expect(base.ok).toBe(true);
    const enc = new TextEncoder();
    const files = [
      {
        path: "plugin.json",
        bytes: readFileSync(join(FIXTURES, "valid", "minimal", "plugin.json")),
      },
      {
        path: "dev.liso/pack.json",
        bytes: enc.encode(
          JSON.stringify({
            format: "liso.pack",
            version: 1,
            id: "com.example.x",
            title: "X",
            summary: "x",
            icon: "box",
            kinds: {},
          }),
        ),
      },
      { path: "../outside.json", bytes: enc.encode("{}") },
      { path: "dev.liso/templates/../../escape.json", bytes: enc.encode("{}") },
      { path: "/etc/passwd", bytes: enc.encode("x") },
      { path: "dev.liso\\templates\\x.json", bytes: enc.encode("{}") },
    ];
    const r = checkPackFiles(files, [], { strict: true });
    expect(codes(r.errors)).toEqual(["path.unsafe"]);
    expect(r.errors.filter((e) => e.code === "path.unsafe")).toHaveLength(4);
  });

  it("enforces the 400-file and 10 MB limits", () => {
    const enc = new TextEncoder();
    const many = Array.from({ length: 401 }, (_, i) => ({
      path: `tests/f${i}.txt`,
      bytes: enc.encode("x"),
    }));
    expect(codes(checkPackFiles(many).errors)).toContain("file.too-many");
    const big = Array.from({ length: 6 }, (_, i) => ({
      path: `tests/big${i}.bin`,
      bytes: new Uint8Array(1_900_000),
    }));
    expect(codes(checkPackFiles(big).errors)).toContain("file.too-large");
  });

  it("classifies equivalences by trust", () => {
    const full = join(FIXTURES, "valid", "full");
    expect(checkPack(full).equivalences.map((e) => e.use)).toEqual(["suggestion"]);
    expect(checkPack(full, { trust: "reviewed" }).equivalences.map((e) => e.use)).toEqual([
      "autofill",
    ]);
    const hijack = join(FIXTURES, "invalid", "domain-hijack");
    expect(checkPack(hijack, { trust: "first-party" }).ok).toBe(true);
  });
});
