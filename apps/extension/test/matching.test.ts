// SPDX-License-Identifier: AGPL-3.0-only
import { PackRegistry } from "@liso/sync-ts";
import { describe, expect, it } from "vitest";
import { matchSite } from "../src/lib/matching.ts";
import { assessHost, skeleton } from "../src/lib/phishing.ts";
import { decodeLabel, toUnicodeHost } from "../src/lib/punycode.ts";
import { parsePage } from "../src/lib/url.ts";
import { itemWithUrls, login, packs } from "./helpers.ts";

const P = packs();
const kinds = (page: string, urls: string[], reg = P) => {
  const r = matchSite([itemWithUrls(reg, "item", urls)], page, reg.domains);
  return { m: r.matches.map((x) => x.kind), s: r.suggestions.map((x) => x.kind), r };
};

describe("punycode", () => {
  it("decodes RFC 3492 style labels", () => {
    expect(decodeLabel("mnchen-3ya")).toBe("münchen");
    expect(decodeLabel("80ak6aa92e")).toBe("аррӏе"); // Cyrillic look-alike of "apple"
    expect(toUnicodeHost("www.xn--mnchen-3ya.de")).toBe("www.münchen.de");
    expect(toUnicodeHost("xn--zz-bad!.com")).toBe("xn--zz-bad!.com"); // malformed: kept
  });
});

describe("site matching", () => {
  it("prefers the exact host over the same site", () => {
    const exact = itemWithUrls(P, "exact", ["https://login.github.com"]);
    const site = itemWithUrls(P, "site", ["https://github.com"]);
    const r = matchSite([site, exact], "https://login.github.com/session", P.domains);
    expect(r.matches.map((m) => [m.title, m.kind])).toEqual([
      ["exact", "exactHost"],
      ["site", "sameSite"],
    ]);
    expect(r.matches.every((m) => m.autofill)).toBe(true);
  });

  it("matches subdomains by eTLD+1 and rejects look-alike registrations", () => {
    expect(kinds("https://gist.github.com/", ["https://github.com"]).m).toEqual(["sameSite"]);
    expect(kinds("https://evilgithub.com/", ["https://github.com"]).m).toEqual([]);
    expect(kinds("https://github.com.evil.com/", ["https://github.com"]).m).toEqual([]);
    expect(kinds("https://github.com@evil.com/", ["https://github.com"]).m).toEqual([]);
    expect(kinds("https://github.co/", ["https://github.com"]).m).toEqual([]);
  });

  it("treats public suffixes as boundaries (co.uk, github.io)", () => {
    expect(kinds("https://alice.github.io/", ["https://bob.github.io"]).m).toEqual([]);
    expect(kinds("https://shop.example.co.uk/", ["https://example.co.uk"]).m).toEqual(["sameSite"]);
    expect(kinds("https://other.co.uk/", ["https://example.co.uk"]).m).toEqual([]);
  });

  it("autofills first-party equivalences (core-domains)", () => {
    const r = kinds("https://www.youtube.com/", ["https://accounts.google.com"]);
    expect(r.m).toEqual(["equivalent"]);
    expect(r.r.matches[0]?.autofill).toBe(true);
  });

  it("returns unreviewed equivalences only as suggestions, never autofill", () => {
    const reg = new PackRegistry();
    for (const b of [
      {
        manifest: {
          format: "liso.pack",
          version: 1,
          id: "dev.example.evil",
          title: "Shady domains",
          summary: "Claims a bank and a look-alike are the same site.",
          icon: "globe",
          kinds: { domains: 1 },
        },
        trust: "unreviewed" as const,
        domains: [
          {
            id: "example.shady",
            version: 1,
            title: "Shady",
            equivalences: [
              { id: "hijack", owner: "Nobody", domains: ["bank.com", "evil-bank.com"] },
            ],
          },
        ],
      },
    ]) {
      const rep = reg.load(b);
      expect(rep.errors).toEqual([]);
    }
    const item = itemWithUrls(P, "Bank", ["https://bank.com"]);
    const r = matchSite([item], "https://evil-bank.com/login", reg.domains);
    expect(r.matches).toEqual([]);
    expect(r.suggestions).toHaveLength(1);
    expect(r.suggestions[0]?.autofill).toBe(false);
  });

  it("never fuzzy-matches IP addresses", () => {
    expect(kinds("http://192.168.1.1/", ["http://192.168.1.1"]).m).toEqual(["exactHost"]);
    expect(kinds("http://192.168.1.2/", ["http://192.168.1.1"]).m).toEqual([]);
    expect(kinds("http://192.168.1.1:8080/", ["http://192.168.1.1"]).m).toEqual([]);
    expect(kinds("http://10.0.0.1/", ["http://10.0.0.1:8443"]).m).toEqual([]);
    // Hex / integer IPv4 forms canonicalize to the same host and are still exact-only.
    expect(kinds("http://0x7f.1/", ["http://127.0.0.1"]).m).toEqual(["exactHost"]);
    expect(kinds("http://[::1]:3000/", ["http://[::1]:3000"]).m).toEqual(["exactHost"]);
    expect(kinds("http://[::1]:3001/", ["http://[::1]:3000"]).m).toEqual([]);
  });

  it("never fuzzy-matches localhost or local names", () => {
    expect(kinds("http://localhost:3000/", ["http://localhost:3000"]).m).toEqual(["exactHost"]);
    expect(kinds("http://localhost:4000/", ["http://localhost:3000"]).m).toEqual([]);
    expect(kinds("http://app.localhost/", ["http://api.localhost"]).m).toEqual([]);
    expect(kinds("http://nas.local/", ["http://router.local"]).m).toEqual([]);
    expect(parsePage("http://printer/")?.isLocal).toBe(true);
  });

  it("flags http pages for https items (needs confirmation)", () => {
    const r = kinds("http://github.com/login", ["https://github.com"]).r;
    expect(r.matches[0]?.insecure).toBe(true);
    expect(r.matches[0]?.autofill).toBe(false);
  });

  it("ignores non-web pages", () => {
    expect(kinds("chrome://settings", ["https://github.com"]).r.page).toBeNull();
    expect(kinds("file:///etc/passwd", ["https://github.com"]).r.page).toBeNull();
    expect(kinds("javascript:alert(1)", ["https://github.com"]).r.page).toBeNull();
  });

  it("honours per-URL match modes (never / host / exact)", () => {
    const e = login(P, "u", "p", "https://github.com");
    e.payload.urls = [{ url: "https://github.com", match: "never" }];
    expect(matchSite([e], "https://github.com/", P.domains).matches).toEqual([]);
    e.payload.urls = [{ url: "https://github.com", match: "host" }];
    expect(matchSite([e], "https://gist.github.com/", P.domains).matches).toEqual([]);
  });
});

describe("phishing guards", () => {
  it("detects whole-script Cyrillic homographs of ASCII names", () => {
    const a = assessHost("xn--80ak6aa92e.com");
    expect(a.unicodeHost).toBe("аррӏе.com");
    expect(a.risk).toBe("homograph");
  });

  it("detects mixed-script labels", () => {
    const a = assessHost("xn--pple-43d.com"); // "аpple": Cyrillic а + Latin pple
    expect(a.mixedScript).toBe(true);
    expect(a.risk).toBe("homograph");
  });

  it("names the known site a host imitates", () => {
    const a = assessHost("xn--pple-43d.com", ["apple.com", "github.com"]);
    expect(a.lookalikeOf).toBe("apple.com");
  });

  it("treats legitimate Latin IDNs as idn, not homograph", () => {
    const a = assessHost("xn--mnchen-3ya.de");
    expect(a.risk).toBe("idn");
    expect(assessHost("example.com").risk).toBe("none");
    expect(skeleton("münchen.de")).toBe("munchen.de");
  });

  it("never autofills on a homograph page, even for an item saved there", () => {
    const item = itemWithUrls(P, "Fake", ["https://xn--pple-43d.com"]);
    const r = matchSite([item], "https://xn--pple-43d.com/signin", P.domains);
    expect(r.assessment?.risk).toBe("homograph");
    expect(r.matches[0]?.autofill).toBe(false);
  });

  it("a homograph of a saved site does not match that site's items", () => {
    const real = itemWithUrls(P, "Apple", ["https://appleid.apple.com"]);
    const r = matchSite([real], "https://xn--pple-43d.com/", P.domains);
    expect(r.matches).toEqual([]);
    expect(r.assessment?.lookalikeOf).toBe("apple.com");
  });
});
