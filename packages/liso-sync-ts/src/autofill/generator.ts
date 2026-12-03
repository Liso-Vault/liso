// SPDX-License-Identifier: Apache-2.0
/**
 * Password, passphrase and PIN generation from pack policies (`@liso/pack-formats` Policy) or the
 * synced `settings.generator`. Randomness is libsodium `randombytes_buf` with rejection sampling,
 * so every character / word is uniform.
 */
import type { GeneratorSettings } from "@liso/contracts";
import type { Policy } from "@liso/pack-formats";
import { randomInt } from "../util.js";

export type PasswordPolicy = Extract<Policy, { kind: "password" }>;
export type PassphrasePolicy = Extract<Policy, { kind: "passphrase" }>;
export type PinPolicy = Extract<Policy, { kind: "pin" }>;

export const LOWER = "abcdefghijklmnopqrstuvwxyz";
export const UPPER = "ABCDEFGHIJKLMNOPQRSTUVWXYZ";
export const DIGITS = "0123456789";
export const DEFAULT_SYMBOLS = "!@#$%^&*-_=+?";
/** Characters easy to confuse when read or typed. */
export const AMBIGUOUS = "Il1O0o|`'\"";

function pick(chars: string): string {
  return chars[randomInt(chars.length)] as string;
}

function shuffle<T>(a: T[]): T[] {
  for (let i = a.length - 1; i > 0; i--) {
    const j = randomInt(i + 1);
    [a[i], a[j]] = [a[j] as T, a[i] as T];
  }
  return a;
}

function clamp(n: number, min: number, max: number): number {
  return Math.min(max, Math.max(min, Math.round(n)));
}

/** A random password: `minEach` of every enabled class, the rest from their union. */
export function generatePassword(policy: PasswordPolicy, opts: { length?: number } = {}): string {
  const length = clamp(opts.length ?? policy.length.default, policy.length.min, policy.length.max);
  const strip = (s: string) =>
    policy.excludeAmbiguous ? [...s].filter((c) => !AMBIGUOUS.includes(c)).join("") : s;
  const classes = [
    policy.lower ? strip(LOWER) : "",
    policy.upper ? strip(UPPER) : "",
    policy.digits ? strip(DIGITS) : "",
    policy.symbols ? strip(policy.symbolSet ?? DEFAULT_SYMBOLS) : "",
  ].filter((c) => c.length > 0);
  if (!classes.length) throw new RangeError("policy enables no character class");
  const minEach = Math.min(policy.minEach ?? 0, Math.floor(length / classes.length));
  const out: string[] = [];
  for (const c of classes) for (let i = 0; i < minEach; i++) out.push(pick(c));
  const all = classes.join("");
  while (out.length < length) out.push(pick(all));
  return shuffle(out).join("");
}

/** Words of a wordlist file: one per line, optionally EFF dice format (`11111<TAB>abacus`). */
export function parseWordlist(text: string): string[] {
  const words: string[] = [];
  const seen = new Set<string>();
  for (const raw of text.split(/\r?\n/)) {
    const line = raw.trim();
    if (!line) continue;
    const w = (/^[1-6]+\s+(\S.*)$/.exec(line)?.[1] ?? line).trim();
    if (!seen.has(w)) {
      seen.add(w);
      words.push(w);
    }
  }
  return words;
}

export function generatePassphrase(
  policy: PassphrasePolicy,
  wordlist: readonly string[],
  opts: { words?: number } = {},
): string {
  if (wordlist.length < 2) throw new RangeError("wordlist too small");
  const n = clamp(opts.words ?? policy.words.default, policy.words.min, policy.words.max);
  const words: string[] = [];
  for (let i = 0; i < n; i++) {
    const w = wordlist[randomInt(wordlist.length)] as string;
    words.push(policy.capitalize ? w.charAt(0).toUpperCase() + w.slice(1) : w);
  }
  if (policy.includeNumber) {
    const i = randomInt(n);
    words[i] = `${words[i]}${randomInt(10)}`;
  }
  return words.join(policy.separator);
}

export function generatePin(policy: PinPolicy, opts: { length?: number } = {}): string {
  const length = clamp(opts.length ?? policy.length.default, policy.length.min, policy.length.max);
  let s = "";
  for (let i = 0; i < length; i++) s += pick(DIGITS);
  return s;
}

/** Generates a value for any policy kind (`wordlist` is required for passphrases). */
export function generateFromPolicy(
  policy: Policy,
  opts: { length?: number; words?: number; wordlist?: readonly string[] } = {},
): string {
  switch (policy.kind) {
    case "password":
      return generatePassword(policy, opts.length !== undefined ? { length: opts.length } : {});
    case "pin":
      return generatePin(policy, opts.length !== undefined ? { length: opts.length } : {});
    case "passphrase":
      if (!opts.wordlist) throw new RangeError("passphrase policies need a wordlist");
      return generatePassphrase(
        policy,
        opts.wordlist,
        opts.words !== undefined ? { words: opts.words } : {},
      );
  }
}

/** Generates from the synced `settings.generator` defaults. */
export function generateFromSettings(s: GeneratorSettings, wordlist?: readonly string[]): string {
  if (s.mode === "pin") {
    return generatePin({
      id: "settings.pin",
      version: 1,
      title: "PIN",
      kind: "pin",
      length: { min: 4, max: 128, default: s.length },
    });
  }
  if (s.mode === "passphrase") {
    if (!wordlist) throw new RangeError("passphrase mode needs a wordlist");
    return generatePassphrase(
      {
        id: "settings.passphrase",
        version: 1,
        title: "Passphrase",
        kind: "passphrase",
        wordlist: "eff-large",
        words: { min: 3, max: 20, default: s.words },
        separator: s.separator,
      },
      wordlist,
    );
  }
  return generatePassword({
    id: "settings.password",
    version: 1,
    title: "Password",
    kind: "password",
    length: { min: 4, max: 128, default: s.length },
    lower: s.lowercase,
    upper: s.uppercase,
    digits: s.digits,
    symbols: s.symbols,
    excludeAmbiguous: s.avoid_ambiguous,
    minEach: 1,
  });
}

/** Entropy in bits of a generated value under its policy (for strength meters). */
export function policyEntropyBits(
  policy: Policy,
  opts: { length?: number; words?: number; wordlistSize?: number } = {},
): number {
  if (policy.kind === "pin") return (opts.length ?? policy.length.default) * Math.log2(10);
  if (policy.kind === "passphrase") {
    const n = opts.words ?? policy.words.default;
    return (
      n * Math.log2(opts.wordlistSize ?? 7776) + (policy.includeNumber ? Math.log2(10 * n) : 0)
    );
  }
  const strip = (s: string) =>
    policy.excludeAmbiguous ? [...s].filter((c) => !AMBIGUOUS.includes(c)).length : s.length;
  const size =
    (policy.lower ? strip(LOWER) : 0) +
    (policy.upper ? strip(UPPER) : 0) +
    (policy.digits ? strip(DIGITS) : 0) +
    (policy.symbols ? strip(policy.symbolSet ?? DEFAULT_SYMBOLS) : 0);
  return (opts.length ?? policy.length.default) * Math.log2(Math.max(size, 1));
}
