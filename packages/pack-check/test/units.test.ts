// SPDX-License-Identifier: Apache-2.0
import { readFileSync } from "node:fs";
import { join } from "node:path";
import { describe, expect, it } from "vitest";
import { contrast, pathProblem, skillProblem, wordlistProblem } from "../src/check.ts";
import { publicSuffix, registrableDomain } from "../src/psl.ts";
import { checkRegex } from "../src/regex.ts";
import { scanString } from "../src/secrets.ts";
import { checkSvg } from "../src/svg.ts";

const VECTORS = join(import.meta.dirname, "..", "..", "pack-formats", "fixtures", "vectors.json");
const vectors = JSON.parse(readFileSync(VECTORS, "utf8")) as {
  registrable: Array<[string, string | null]>;
  secrets: Array<[string, string | null]>;
  svg: Array<[string, string | null]>;
  regex: Array<[string, string | null]>;
};

describe("shared vectors", () => {
  it("registrable domains", () => {
    for (const [host, want] of vectors.registrable)
      expect([host, registrableDomain(host)]).toEqual([host, want]);
  });
  it("secret scanner", () => {
    for (const [s, want] of vectors.secrets) expect([s, scanString(s)]).toEqual([s, want]);
  });
  it("svg checker", () => {
    for (const [s, want] of vectors.svg) expect([s, checkSvg(s).code]).toEqual([s, want]);
  });
  it("regex safety", () => {
    for (const [s, want] of vectors.regex) expect([s, checkRegex(s)]).toEqual([s, want]);
  });
});

describe("helpers", () => {
  it("public suffix fallback", () => {
    expect(publicSuffix("foo.unknowntld")).toBe("unknowntld");
    expect(registrableDomain("a.b.foo.unknowntld")).toBe("foo.unknowntld");
  });
  it("full PSL: private, wildcard and exception rules (E3)", () => {
    expect(registrableDomain("victim.duckdns.org")).not.toBe(
      registrableDomain("attacker.duckdns.org"),
    );
    expect(registrableDomain("duckdns.org")).toBeNull();
    expect(publicSuffix("x.y.ck")).toBe("y.ck");
    expect(registrableDomain("www.ck")).toBe("www.ck");
  });
  it("paths", () => {
    expect(pathProblem("dev.liso/pack.json")).toBeNull();
    expect(pathProblem("a/./b")).toBe("path traversal");
    expect(pathProblem("C:/x")).toBe("absolute path");
  });
  it("contrast", () => {
    expect(contrast("#000000", "#FFFFFF")).toBeCloseTo(21, 5);
    expect(contrast("#008F58", "#FFFFFF")).toBeGreaterThan(3);
  });
  it("wordlists accept the EFF dice format", () => {
    const lines = Array.from({ length: 1100 }, (_, i) => `${11111 + i}\tw${i}`).join("\n");
    expect(wordlistProblem(new TextEncoder().encode(lines))).toBeNull();
  });
  it("skills", () => {
    expect(skillProblem("---\nname: a\ndescription: b\n---\nbody", "a")).toBeNull();
    expect(skillProblem("no front matter", "a")).not.toBeNull();
  });
});
