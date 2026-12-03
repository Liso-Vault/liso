// SPDX-License-Identifier: Apache-2.0
/**
 * Public Suffix List matching over the pinned snapshot in data/psl.json (ICANN and PRIVATE
 * sections, generated from data/public_suffix_list.dat by scripts/gen-psl.mjs; MPL-2.0).
 *
 * The algorithm is the PSL formal algorithm (https://github.com/publicsuffix/list/wiki/Format):
 * a rule matches when each of its labels, right to left, equals the host's label or is `*`; an
 * exception rule (`!`) that matches wins and its public suffix is the rule minus its leftmost
 * label; otherwise the matching rule with the most labels wins; if none matches, the default
 * rule `*` applies (the last label). Both sections are used, as browsers do, so
 * `victim.duckdns.org` and `attacker.duckdns.org` are different sites.
 *
 * `@liso/pack-check`, `@liso/sync-ts` and Dart `liso_packs` (`Psl`) implement the same
 * behaviour; the shared vectors are `fixtures/vectors.json` → `registrable`.
 */
import pslData from "../data/psl.json" with { type: "json" };

export interface PslRules {
  /** Normal rules (`co.uk`). */
  readonly exact: ReadonlySet<string>;
  /** Wildcard rules without their leading `*.` (`*.ck` → `ck`). */
  readonly wildcard: ReadonlySet<string>;
  /** Exception rules without their leading `!` (`!www.ck` → `www.ck`). */
  readonly exception: ReadonlySet<string>;
}

/** Compiles PSL rule strings (`foo`, `*.foo`, `!bar.foo`) into lookup sets. */
export function compilePslRules(rules: Iterable<string>): PslRules {
  const exact = new Set<string>();
  const wildcard = new Set<string>();
  const exception = new Set<string>();
  for (const r of rules) {
    if (r.startsWith("!")) exception.add(r.slice(1));
    else if (r.startsWith("*.")) wildcard.add(r.slice(2));
    else exact.add(r);
  }
  return { exact, wildcard, exception };
}

let compiled: PslRules | null = null;
function rules(): PslRules {
  compiled ??= compilePslRules([...pslData.icann, ...pslData.private]);
  return compiled;
}

/** The pinned snapshot's provenance (sha256 of the source .dat and rule counts). */
export const pslSnapshot = {
  source: pslData.source,
  sha256: pslData.sha256,
  icannRules: pslData.icann.length,
  privateRules: pslData.private.length,
} as const;

function normalize(host: string): string {
  let h = host.trim().toLowerCase();
  if (h.endsWith(".")) h = h.slice(0, -1);
  return h;
}

/**
 * Number of labels in the public suffix of `labels` under `r`. Always ≥ 1 for a non-empty host
 * (default rule `*`).
 */
function suffixLength(labels: string[], r: PslRules): number {
  const n = labels.length;
  // Exception rules win over everything (PSL step 5).
  for (let i = 0; i < n; i++) {
    if (r.exception.has(labels.slice(i).join("."))) return n - i - 1;
  }
  let best = 1;
  for (let i = 0; i < n; i++) {
    const tail = labels.slice(i).join(".");
    if (r.exact.has(tail)) best = Math.max(best, n - i);
    // `*.tail` matches when there is at least one label to the left of `tail`.
    if (i > 0 && r.wildcard.has(tail)) best = Math.max(best, n - i + 1);
  }
  return best;
}

/**
 * The public suffix of a host under the full PSL (ICANN + PRIVATE, wildcard and exception
 * rules; default rule `*`). Pass `r` to use a different rule set (tests).
 */
export function publicSuffix(host: string, r: PslRules = rules()): string {
  const labels = normalize(host).split(".");
  const k = suffixLength(labels, r);
  return labels.slice(labels.length - k).join(".");
}

/**
 * True for an IP address literal in any form a URL parser accepts: IPv6 (bracketed or not, with
 * or without a port), anything with a port, and every host whose last label is a number (WHATWG
 * "ends in a number": `192.168.1.1`, `127.1`, `0x7f000001`). Such hosts have no registrable
 * domain and only ever match themselves exactly.
 */
export function isIpLiteral(host: string): boolean {
  const h = normalize(host);
  if (h.startsWith("[") || h.includes(":")) return true;
  const labels = h.split(".");
  return /^(?:0x[0-9a-f]*|[0-9]+)$/.test(labels[labels.length - 1] ?? "");
}

/**
 * The registrable domain (eTLD+1: the public suffix plus one label), or null when the host is
 * empty, has an empty label, is an IP literal, or is itself a public suffix.
 */
export function registrableDomain(host: string, r: PslRules = rules()): string | null {
  const h = normalize(host);
  if (!h || h.split(".").some((l) => l === "")) return null;
  if (isIpLiteral(h)) return null;
  const labels = h.split(".");
  const k = suffixLength(labels, r);
  if (labels.length <= k) return null;
  return labels.slice(labels.length - k - 1).join(".");
}
