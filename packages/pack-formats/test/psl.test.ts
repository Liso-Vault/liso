// SPDX-License-Identifier: Apache-2.0
import { readFileSync } from "node:fs";
import { join } from "node:path";
import { describe, expect, it } from "vitest";
// @ts-expect-error -- plain .mjs generator script without type declarations
import { buildPslJson } from "../scripts/gen-psl.mjs";
import {
  compilePslRules,
  isIpLiteral,
  pslSnapshot,
  publicSuffix,
  registrableDomain,
} from "../src/index.ts";

const root = join(import.meta.dirname, "..");
const vectors = JSON.parse(readFileSync(join(root, "fixtures", "vectors.json"), "utf8")) as {
  registrable: [string, string | null][];
};

describe("Public Suffix List", () => {
  it("data/psl.json is generated from the pinned public_suffix_list.dat (run node scripts/gen-psl.mjs)", () => {
    const dat = readFileSync(join(root, "data", "public_suffix_list.dat"), "utf8");
    expect(dat).toContain("Mozilla Public");
    expect(readFileSync(join(root, "data", "psl.json"), "utf8")).toBe(buildPslJson(dat));
  });

  it("ships both sections with wildcard and exception rules", () => {
    expect(pslSnapshot.icannRules).toBeGreaterThan(5000);
    expect(pslSnapshot.privateRules).toBeGreaterThan(1000);
    expect(pslSnapshot.sha256).toMatch(/^[0-9a-f]{64}$/);
  });

  it("agrees with the shared registrable vectors", () => {
    for (const [host, want] of vectors.registrable)
      expect([host, registrableDomain(host)]).toEqual([host, want]);
  });

  it("applies private, wildcard and exception rules", () => {
    expect(registrableDomain("victim.duckdns.org")).toBe("victim.duckdns.org");
    expect(registrableDomain("attacker.duckdns.org")).toBe("attacker.duckdns.org");
    expect(registrableDomain("duckdns.org")).toBeNull();
    expect(publicSuffix("a.b.ck")).toBe("b.ck");
    expect(registrableDomain("b.ck")).toBeNull();
    expect(registrableDomain("www.ck")).toBe("www.ck");
    expect(registrableDomain("a.www.ck")).toBe("www.ck");
    expect(registrableDomain("city.kobe.jp")).toBe("city.kobe.jp");
    expect(registrableDomain("x.y.kobe.jp")).toBe("x.y.kobe.jp");
    expect(registrableDomain("blog.example.blogspot.com")).toBe("example.blogspot.com");
  });

  it("implements the PSL algorithm over an arbitrary rule set", () => {
    const r = compilePslRules(["com", "*.jp", "!pref.jp", "*.x.example", "example"]);
    expect(publicSuffix("a.b.com", r)).toBe("com");
    expect(publicSuffix("a.tokyo.jp", r)).toBe("tokyo.jp");
    expect(publicSuffix("jp", r)).toBe("jp");
    expect(publicSuffix("a.pref.jp", r)).toBe("jp");
    expect(registrableDomain("a.pref.jp", r)).toBe("pref.jp");
    expect(publicSuffix("q.w.x.example", r)).toBe("w.x.example");
    expect(publicSuffix("x.example", r)).toBe("example");
    expect(publicSuffix("a.b.unlisted", r)).toBe("unlisted");
    expect(registrableDomain("tokyo.jp", r)).toBeNull();
  });

  it("treats IP literals as having no registrable domain", () => {
    expect(isIpLiteral("192.168.1.1")).toBe(true);
    expect(isIpLiteral("[::1]")).toBe(true);
    expect(isIpLiteral("example.com")).toBe(false);
  });
});
