// SPDX-License-Identifier: AGPL-3.0-only
/**
 * Phishing guards for hosts: IDN (punycode) detection, mixed-script labels and lookalikes of
 * sites the user has items for (UTS #39-style skeletons over a small confusables table).
 */
import { registrableDomain } from "@liso/sync-ts";
import { toUnicodeHost } from "./punycode.ts";

/** Common Cyrillic / Greek / Latin-extended letters that render like ASCII letters. */
const CONFUSABLES: Record<string, string> = {
  а: "a",
  е: "e",
  о: "o",
  р: "p",
  с: "c",
  у: "y",
  х: "x",
  і: "i",
  ј: "j",
  ѕ: "s",
  ԁ: "d",
  ԛ: "q",
  ԝ: "w",
  һ: "h",
  ӏ: "l",
  к: "k",
  м: "m",
  н: "h",
  т: "t",
  в: "b",
  ɡ: "g",
  ο: "o",
  α: "a",
  ν: "v",
  ι: "i",
  κ: "k",
  ρ: "p",
  τ: "t",
  υ: "u",
  χ: "x",
  ε: "e",
  ı: "i",
  ℓ: "l",
  ɑ: "a",
  ǀ: "l",
  ᴏ: "o",
  ꞵ: "b",
};

type Script = "latin" | "cyrillic" | "greek" | "other" | "common";

function scriptOf(ch: string): Script {
  if (/[0-9\-_]/.test(ch)) return "common";
  if (/\p{Script=Latin}/u.test(ch)) return "latin";
  if (/\p{Script=Cyrillic}/u.test(ch)) return "cyrillic";
  if (/\p{Script=Greek}/u.test(ch)) return "greek";
  return "other";
}

/** A lowercase ASCII-ish skeleton: NFKC, diacritics stripped, confusables mapped. */
export function skeleton(unicodeHost: string): string {
  return [...unicodeHost.normalize("NFKD").toLowerCase()]
    .filter((c) => !/\p{Mark}/u.test(c))
    .map((c) => CONFUSABLES[c] ?? c)
    .join("");
}

export type HostRisk = "none" | "idn" | "homograph";

export interface HostAssessment {
  host: string;
  unicodeHost: string;
  idn: boolean;
  mixedScript: boolean;
  /** A site the user has items for that this host imitates. */
  lookalikeOf: string | null;
  risk: HostRisk;
}

/**
 * Rates a page host. `knownSites` are eTLD+1s from the user's items. `homograph` means: a label
 * mixes scripts, or the host is an IDN whose skeleton is pure ASCII (an all-Cyrillic `аррӏе`),
 * or it skeletonizes to a known site without being it.
 */
export function assessHost(host: string, knownSites: Iterable<string> = []): HostAssessment {
  const ascii = host.toLowerCase();
  const unicodeHost = toUnicodeHost(ascii);
  const idn = ascii.split(".").some((l) => l.startsWith("xn--"));
  let mixedScript = false;
  let asciiSkeletonIdn = false;
  for (const label of unicodeHost.split(".")) {
    const scripts = new Set([...label].map(scriptOf).filter((s) => s !== "common"));
    if (scripts.size > 1) mixedScript = true;
    // Whole-script confusable: a Cyrillic/Greek-only label that reads as ASCII (`аррӏе`).
    const only = scripts.size === 1 ? [...scripts][0] : undefined;
    if ((only === "cyrillic" || only === "greek") && /^[a-z0-9-]+$/.test(skeleton(label)))
      asciiSkeletonIdn = true;
  }
  const skel = skeleton(unicodeHost);
  let lookalikeOf: string | null = null;
  const skelSite = registrableDomain(skel) ?? skel;
  const ownSite = registrableDomain(ascii);
  for (const s of knownSites) {
    if (s === ownSite) {
      lookalikeOf = null;
      break;
    }
    if (!lookalikeOf && skeleton(s) === skelSite) lookalikeOf = s;
  }
  const risk: HostRisk =
    mixedScript || asciiSkeletonIdn || lookalikeOf ? "homograph" : idn ? "idn" : "none";
  return { host: ascii, unicodeHost, idn, mixedScript, lookalikeOf, risk };
}
