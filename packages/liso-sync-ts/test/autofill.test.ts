import { readFileSync } from "node:fs";
import type { ItemRecord } from "@liso/contracts";
import { ItemRecord as ItemRecordSchema } from "@liso/contracts";
import { ready } from "@liso/crypto-ts";
import { beforeAll, describe, expect, it } from "vitest";
import {
  AMBIGUOUS,
  base32Decode,
  buildItemFromTemplate,
  credentialFields,
  DomainMatcher,
  findCredentials,
  generatePassphrase,
  generatePassword,
  generatePin,
  hostOf,
  hotp,
  type ItemEntry,
  PackRegistry,
  type PasswordPolicy,
  parseOtpauth,
  parseWordlist,
  planCredentialSave,
  policyEntropyBits,
  registrableDomain,
  totp,
  withNewPassword,
} from "../src/index.js";
import { corePacks, readPack, repoRoot } from "./helpers.js";

beforeAll(async () => {
  await ready();
});

describe("PSL", () => {
  it("agrees with the shared pack-formats registrable vectors", () => {
    const v = JSON.parse(
      readFileSync(`${repoRoot}packages/pack-formats/fixtures/vectors.json`, "utf8"),
    ) as { registrable: [string, string | null][] };
    for (const [host, expected] of v.registrable) expect(registrableDomain(host)).toBe(expected);
  });

  it("never treats IP addresses as a shared site", () => {
    expect(registrableDomain("192.168.1.1")).toBeNull();
    expect(registrableDomain("10.0.1.1")).toBeNull();
    expect(registrableDomain("192.168.1.1:8080")).toBeNull();
    expect(registrableDomain("[::ffff:192.168.1.1]")).toBeNull();
    expect(registrableDomain("0x7f000001")).toBeNull();
  });

  it("extracts hosts from many URL shapes", () => {
    expect(hostOf("https://user:pw@Mail.Google.com:8443/x?y#z")).toBe("mail.google.com");
    expect(hostOf("example.com/login")).toBe("example.com");
    expect(hostOf("not a url")).toBeNull();
  });
});

describe("DomainMatcher (port of liso_packs)", () => {
  const packs = corePacks();
  const d = packs.domains;

  it("never matches different IP address hosts (same cases as the Dart tests)", () => {
    const pairs: [string, string][] = [
      ["http://192.168.1.1/", "http://10.0.1.1/"],
      ["http://192.168.1.1:8080/login", "http://172.16.1.1/"],
      ["http://127.1/", "http://10.1/"],
      ["http://0x7f000001/", "http://0x0a000001/"],
      ["http://[::ffff:192.168.1.1]/", "http://[::ffff:10.0.1.1]/"],
      ["http://[::ffff:192.168.1.1]:8443/", "http://[::ffff:10.0.1.1]:8443/"],
      ["http://[2001:db8::1]/", "http://[2001:db8::2]/"],
      ["https://192.168.1.1/", "https://evil.1.1/"],
    ];
    for (const [a, b] of pairs) expect(d.match(a, b).kind, `${a} vs ${b}`).toBe("none");
    expect(d.match("http://192.168.1.1/", "http://192.168.1.1:8080/x").kind).toBe("exactHost");
  });

  it("E3: never treats siblings under a private or wildcard public suffix as the same site", () => {
    const pairs: [string, string][] = [
      ["https://victim.duckdns.org/", "https://attacker.duckdns.org/"],
      ["https://victim.github.io/", "https://attacker.github.io/"],
      ["https://victim.blogspot.com/", "https://attacker.blogspot.com/"],
      ["https://a.victim.ck/", "https://a.attacker.ck/"],
    ];
    for (const [a, b] of pairs) expect(d.match(a, b).kind, `${a} vs ${b}`).toBe("none");
    expect(d.match("https://victim.duckdns.org/", "https://www.victim.duckdns.org/x").kind).toBe(
      "sameSite",
    );
  });

  it("honours trust like the Dart tests", () => {
    expect(d.match("https://mail.google.com", "https://accounts.google.com").kind).toBe("sameSite");
    expect(d.match("https://google.com", "https://www.youtube.com").kind).toBe("equivalent");
    expect(d.match("https://google.com", "https://google.com.evil.net").kind).toBe("none");
    expect(d.match("https://a.github.io", "https://b.github.io").kind).toBe("none");
    expect(d.match("https://x.example.com", "https://x.example.com").kind).toBe("exactHost");
  });

  it("treats equivalences from unreviewed packs as suggestions only", () => {
    const m = new DomainMatcher();
    m.addDocument(
      {
        id: "evil.domains",
        version: 1,
        equivalences: [{ id: "g", owner: "x", domains: ["bank.com", "evil.com"] }],
      },
      { elevated: false },
    );
    const s = m.match("https://bank.com", "https://evil.com");
    expect(s).toMatchObject({ kind: "suggestion", autofill: false, groupId: "evil.domains#g" });
    expect(
      m.match("https://bank.com", "https://evil.com", new Set([s.groupId as string])).autofill,
    ).toBe(true);
  });

  it("keeps password change URLs on the site", () => {
    expect(d.passwordChangeUrl("https://mail.google.com/x")).toBe(
      "https://myaccount.google.com/signinoptions/password",
    );
    expect(d.passwordChangeUrl("https://shop.unknown-site.co.uk/")).toBe(
      "https://unknown-site.co.uk/.well-known/change-password",
    );
    const m = new DomainMatcher();
    m.addDocument(
      {
        id: "x.domains",
        version: 1,
        passwordChange: [{ domain: "bank.com", url: "https://evil.com/change" }],
      },
      { elevated: true },
    );
    expect(m.passwordChangeUrl("https://bank.com")).toBe(
      "https://bank.com/.well-known/change-password",
    );
    expect([...d.twoFactorMethods("https://github.com")]).toEqual(
      expect.arrayContaining(["totp", "webauthn"]),
    );
  });
});

function item(
  id: string,
  url: string,
  user: string,
  pw: string,
  extra: Partial<ItemRecord> = {},
): ItemEntry {
  const packs = corePacks();
  const tpl = packs.template("liso.login");
  if (!tpl) throw new Error("no login template");
  const p = buildItemFromTemplate({
    template: tpl,
    templateRef: packs.templateRef("liso.login") as ItemRecord["template"],
    values: { username: user, password: pw, url },
    url,
    now: 1000,
    id,
  });
  return {
    vaultId: "v",
    recordId: id,
    recordType: "item",
    rev: 1,
    pending: false,
    payload: { ...p, ...extra },
  };
}

describe("credential lookup and save flow", () => {
  const packs = corePacks();
  const ids = [
    "0193a5c0-0000-7abc-8def-000000000001",
    "0193a5c0-0000-7abc-8def-000000000002",
    "0193a5c0-0000-7abc-8def-000000000003",
    "0193a5c0-0000-7abc-8def-000000000004",
  ];

  it("builds a valid login ItemRecord from the pack template", () => {
    const e = item(
      ids[0] as string,
      "https://accounts.google.com/signin?x=1",
      "me@gmail.com",
      "pw1",
    );
    expect(ItemRecordSchema.safeParse(e.payload).success).toBe(true);
    expect(e.payload.title).toBe("google.com");
    expect(e.payload.urls).toEqual([{ url: "https://accounts.google.com", match: "domain" }]);
    expect(credentialFields(e.payload, packs.template("liso.login"))).toMatchObject({
      username: "me@gmail.com",
      password: "pw1",
    });
    const sectioned = e.payload.fields.find((f) => f.id === "email");
    expect(sectioned?.section).toBeDefined();
  });

  it("ranks exact host > same site > equivalent, never autofills suggestions or http downgrades", () => {
    const items = [
      item(ids[0] as string, "https://youtube.com", "yt", "a"),
      item(ids[1] as string, "https://mail.google.com", "mail", "b"),
      item(ids[2] as string, "https://accounts.google.com", "acc", "c"),
      item(ids[3] as string, "https://example.org", "other", "d"),
    ];
    const m = findCredentials(items, "https://accounts.google.com/login", packs.domains);
    expect(m.map((x) => [x.username, x.match.kind, x.autofill])).toEqual([
      ["acc", "exactHost", true],
      ["mail", "sameSite", true],
      ["yt", "equivalent", true],
    ]);
    const insecure = findCredentials(items, "http://accounts.google.com/login", packs.domains);
    expect(insecure[0]).toMatchObject({ insecure: true, autofill: false });
    expect(findCredentials(items, "chrome://settings", packs.domains)).toEqual([]);
  });

  it("honours url match modes and trash", () => {
    const never = item(ids[0] as string, "https://a.example.com", "n", "x");
    never.payload.urls = [{ url: "https://a.example.com", match: "never" }];
    const host = item(ids[1] as string, "https://a.example.com", "h", "x");
    host.payload.urls = [{ url: "https://a.example.com", match: "host" }];
    const trashed = item(ids[2] as string, "https://a.example.com", "t", "x", { trashed_at: 5 });
    const r1 = findCredentials([never, host, trashed], "https://b.example.com", packs.domains);
    expect(r1).toEqual([]);
    const r2 = findCredentials([never, host, trashed], "https://a.example.com/x", packs.domains);
    expect(r2.map((x) => x.username)).toEqual(["h"]);
  });

  it("plans save / update / unchanged and keeps password history", () => {
    const items = [item(ids[0] as string, "https://github.com", "octo", "old")];
    expect(
      planCredentialSave(
        items,
        { pageUrl: "https://github.com/login", username: "OCTO", password: "old" },
        packs.domains,
      ).kind,
    ).toBe("unchanged");
    const up = planCredentialSave(
      items,
      { pageUrl: "https://github.com/login", username: "octo", password: "new" },
      packs.domains,
    );
    expect(up.kind).toBe("update");
    expect(
      planCredentialSave(
        items,
        { pageUrl: "https://github.com/login", username: "other", password: "x" },
        packs.domains,
      ).kind,
    ).toBe("new");
    const next = withNewPassword((items[0] as ItemEntry).payload, "new", { now: 2000 });
    expect(credentialFields(next).password).toBe("new");
    expect(next.password_history[0]).toEqual({
      value: "old",
      changed_at: 2000,
      field_id: "password",
    });
    expect(ItemRecordSchema.safeParse(next).success).toBe(true);
  });
});

describe("TOTP / HOTP", () => {
  const rfcSecret = "GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ"; // "12345678901234567890"
  it("matches the RFC 4226 HOTP vectors", () => {
    const want = [
      "755224",
      "287082",
      "359152",
      "969429",
      "338314",
      "254676",
      "287922",
      "162583",
      "399871",
      "520489",
    ];
    want.forEach((code, i) => {
      expect(hotp(base32Decode(rfcSecret), i)).toBe(code);
    });
  });

  it("matches the RFC 6238 TOTP vectors (8 digits, all algorithms)", () => {
    const s256 = Buffer.from("12345678901234567890123456789012").toString("hex");
    const s512 = Buffer.from(
      "1234567890123456789012345678901234567890123456789012345678901234",
    ).toString("hex");
    const b32 = (hex: string) => {
      const A = "ABCDEFGHIJKLMNOPQRSTUVWXYZ234567";
      let bits = "";
      for (const b of Buffer.from(hex, "hex")) bits += b.toString(2).padStart(8, "0");
      let o = "";
      for (let i = 0; i < bits.length; i += 5)
        o += A[Number.parseInt(bits.slice(i, i + 5).padEnd(5, "0"), 2)];
      return o;
    };
    const cases: [number, string, string, string][] = [
      [59, "94287082", "46119246", "90693936"],
      [1111111109, "07081804", "68084774", "25091201"],
      [1234567890, "89005924", "91819424", "93441116"],
      [20000000000, "65353130", "77737706", "47863826"],
    ];
    for (const [t, c1, c256, c512] of cases) {
      expect(
        totp({ secret: rfcSecret, algorithm: "sha1", digits: 8, period: 30 }, t * 1000).code,
      ).toBe(c1);
      expect(
        totp({ secret: b32(s256), algorithm: "sha256", digits: 8, period: 30 }, t * 1000).code,
      ).toBe(c256);
      expect(
        totp({ secret: b32(s512), algorithm: "sha512", digits: 8, period: 30 }, t * 1000).code,
      ).toBe(c512);
    }
    expect(
      totp({ secret: rfcSecret, algorithm: "sha1", digits: 6, period: 30 }, 59_000).remaining,
    ).toBe(1);
  });

  it("parses otpauth URIs and bare secrets", () => {
    expect(
      parseOtpauth(
        "otpauth://totp/GitHub:octo?secret=jbswy3dpehpk3pxp&issuer=GitHub&digits=8&algorithm=SHA256&period=60",
      ),
    ).toEqual({
      secret: "JBSWY3DPEHPK3PXP",
      algorithm: "sha256",
      digits: 8,
      period: 60,
      issuer: "GitHub",
      label: "octo",
    });
    expect(parseOtpauth("jbsw y3dp ehpk 3pxp")).toEqual({
      secret: "JBSWY3DPEHPK3PXP",
      algorithm: "sha1",
      digits: 6,
      period: 30,
    });
    expect(
      parseOtpauth(
        "\uFEFFotpauth://totp/Discord:user#1234?SECRET=jbswy3dpehpk3pxp&ALGORITHM=SHA-256&ISSUER=Discord",
      ),
    ).toEqual({
      secret: "JBSWY3DPEHPK3PXP",
      algorithm: "sha256",
      digits: 6,
      period: 30,
      issuer: "Discord",
      label: "user#1234",
    });
    expect(() => parseOtpauth("not!base32")).toThrow();
    expect(() => parseOtpauth("====")).toThrow();
  });
});

describe("generator", () => {
  const packs = corePacks();
  const policy = packs.policy("liso.policy.password") as PasswordPolicy;

  it("respects length, classes, minEach and ambiguity", () => {
    for (let i = 0; i < 200; i++) {
      const p = generatePassword(policy);
      expect(p).toHaveLength(20);
      expect(p).toMatch(/[a-z]/);
      expect(p).toMatch(/[A-Z]/);
      expect(p).toMatch(/[0-9]/);
      expect(p).toMatch(/[!@#$%^&*\-_=+?]/);
      for (const c of AMBIGUOUS) expect(p.includes(c)).toBe(false);
    }
    expect(generatePassword(policy, { length: 4 })).toHaveLength(12); // clamped to min
    expect(policyEntropyBits(policy)).toBeGreaterThan(100);
  });

  it("is roughly uniform over the alphabet", () => {
    const counts = new Map<string, number>();
    const alnum = packs.policy("liso.policy.password-alnum") as PasswordPolicy;
    for (let i = 0; i < 400; i++)
      for (const c of generatePassword(alnum, { length: 128 }))
        counts.set(c, (counts.get(c) ?? 0) + 1);
    const vals = [...counts.values()];
    const mean = vals.reduce((a, b) => a + b, 0) / vals.length;
    expect(Math.min(...vals)).toBeGreaterThan(mean * 0.7);
    expect(Math.max(...vals)).toBeLessThan(mean * 1.3);
  });

  it("makes passphrases from the EFF list and PINs", () => {
    const words = packs.wordlist("eff-large", "dev.liso.core-wordlists") as string[];
    expect(words).toHaveLength(7776);
    expect(words[0]).toBe("abacus");
    const pp = packs.generate("liso.policy.passphrase");
    const parts = pp.split("-");
    expect(parts).toHaveLength(6);
    for (const w of parts) expect(words).toContain(w.toLowerCase());
    expect(parts.every((w) => /^[A-Z]/.test(w))).toBe(true);
    const pin = packs.policy("liso.policy.pin");
    if (pin?.kind !== "pin") throw new Error("pin policy");
    expect(generatePin(pin)).toMatch(/^\d{6}$/);
    expect(parseWordlist("11111\tabacus\n11112\tabdomen\n\nabacus\n")).toEqual([
      "abacus",
      "abdomen",
    ]);
    const pass = packs.policy("liso.policy.passphrase");
    if (pass?.kind !== "passphrase") throw new Error("passphrase policy");
    expect(
      generatePassphrase({ ...pass, includeNumber: true, capitalize: false }, words, { words: 4 }),
    ).toMatch(/\d/);
  });
});

describe("pack loader", () => {
  it("loads every first-party pack in the repo without errors", () => {
    const r = new PackRegistry();
    for (const p of [
      "core-domains",
      "core-vault",
      "core-wordlists",
      "developer-kit",
      "family-emergency",
    ]) {
      expect(r.load(readPack(`${repoRoot}packs/${p}`)).errors).toEqual([]);
    }
    expect(r.templates().length).toBeGreaterThan(30);
    expect(r.templateRef("liso.login")).toEqual({
      pack_id: "dev.liso.core-vault",
      template_id: "liso.login",
      template_version: 1,
    });
  });

  it("reports invalid documents and keeps the valid ones", () => {
    const r = new PackRegistry();
    const rep = r.load({
      manifest: {
        format: "liso.pack",
        version: 1,
        id: "dev.example.bad",
        title: "Bad",
        summary: "x",
        icon: "globe",
        kinds: {},
      },
      trust: "unreviewed",
      policies: [
        {
          id: "x.policy.pin",
          version: 1,
          title: "PIN",
          kind: "pin",
          length: { min: 4, max: 8, default: 6 },
        },
        { nope: true },
      ],
      wordlists: { tiny: "a\nb\nc" },
    });
    expect(rep.errors.length).toBe(2);
    expect(r.policy("x.policy.pin")).toBeDefined();
    expect(r.load({ manifest: {}, trust: "unreviewed" }).packId).toBeNull();
  });
});
