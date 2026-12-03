// SPDX-License-Identifier: Apache-2.0
/** Finds secret-looking literals in pack data (same rules as liso_packs `SecretScanner`). */
import { rules } from "@liso/pack-formats";

const PATTERNS = rules.secretPatterns.map((p) => ({ code: p.code, re: new RegExp(p.pattern) }));
const CHARSET = new RegExp(rules.entropy.charset);
const HEX = new RegExp(`^[0-9a-fA-F]{${rules.entropy.hexMinLength},}$`);
const SKIP = new Set(rules.secretScanSkipKeys);

/** Shannon entropy in bits per character. */
export function entropy(s: string): number {
  const counts = new Map<string, number>();
  for (const ch of s) counts.set(ch, (counts.get(ch) ?? 0) + 1);
  let bits = 0;
  const n = [...s].length;
  for (const c of counts.values()) {
    const p = c / n;
    bits -= p * Math.log2(p);
  }
  return bits;
}

/** The kind of secret a string looks like, or null. */
export function scanString(s: string): string | null {
  for (const p of PATTERNS) if (p.re.test(s)) return p.code;
  for (const token of s.split(/[^A-Za-z0-9+/=_-]+/)) {
    if (HEX.test(token)) return "hex-secret";
    if (token.length < rules.entropy.minLength || !CHARSET.test(token)) continue;
    const classes = [/[a-z]/, /[A-Z]/, /[0-9]/].filter((r) => r.test(token)).length;
    if (classes >= 2 && entropy(token) >= rules.entropy.minBits) return "high-entropy";
  }
  return null;
}

export interface SecretHit {
  path: string;
  kind: string;
}

/** Every secret-looking string value in a JSON document (keys in rules.secretScanSkipKeys skipped). */
export function scanJson(doc: unknown, path = "$"): SecretHit[] {
  const hits: SecretHit[] = [];
  if (typeof doc === "string") {
    const kind = scanString(doc);
    if (kind) hits.push({ path, kind });
  } else if (Array.isArray(doc)) {
    doc.forEach((v, i) => {
      hits.push(...scanJson(v, `${path}[${i}]`));
    });
  } else if (doc && typeof doc === "object") {
    for (const [k, v] of Object.entries(doc)) {
      if (SKIP.has(k)) continue;
      hits.push(...scanJson(v, `${path}.${k}`));
    }
  }
  return hits;
}
