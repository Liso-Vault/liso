import * as scure from "@scure/bip39";
import { wordlist as english } from "@scure/bip39/wordlists/english.js";
import { fail } from "./errors.js";

/** The BIP-39 English wordlist (2048 words). */
export const BIP39_ENGLISH_WORDLIST: readonly string[] = english;

function isAscii(text: string): boolean {
  for (let i = 0; i < text.length; i++) if (text.charCodeAt(i) > 0x7f) return false;
  return true;
}

const VALID_WORD_COUNTS = new Set([12, 15, 18, 21, 24]);
const WORD_INDEX = new Map<string, number>(english.map((w, i) => [w, i]));

/**
 * SPEC §1.2: split on ASCII whitespace, lowercase ASCII, join with one space.
 * Non-ASCII input is rejected with `invalid_mnemonic`.
 */
export function normalizeMnemonic(input: string): string {
  if (!isAscii(input)) fail("invalid_mnemonic", "non-ASCII characters");
  const words = input
    .toLowerCase()
    .split(/[ \t\r\n]+/)
    .filter((w) => w.length > 0);
  return words.join(" ");
}

/** Entropy (16, 20, 24, 28 or 32 bytes) to an English mnemonic. */
export function entropyToMnemonic(entropy: Uint8Array): string {
  if (![16, 20, 24, 28, 32].includes(entropy.length)) {
    fail("invalid_argument", "entropy must be 16..32 bytes in steps of 4");
  }
  return scure.entropyToMnemonic(entropy, english);
}

/** Mnemonic to entropy. Throws `invalid_mnemonic` (word count/unknown word) or `invalid_checksum`. */
export function mnemonicToEntropy(mnemonic: string): Uint8Array {
  const normalized = normalizeMnemonic(mnemonic);
  const words = normalized.length === 0 ? [] : normalized.split(" ");
  if (!VALID_WORD_COUNTS.has(words.length)) fail("invalid_mnemonic", "bad word count");
  for (const w of words) {
    if (!WORD_INDEX.has(w)) fail("invalid_mnemonic", "unknown word");
  }
  try {
    return scure.mnemonicToEntropy(normalized, english);
  } catch {
    return fail("invalid_checksum");
  }
}

export function validateMnemonic(mnemonic: string): boolean {
  try {
    mnemonicToEntropy(mnemonic);
    return true;
  } catch {
    return false;
  }
}

/** New random recovery phrase: 12 words (default, 128-bit) or 24 words (256-bit). */
export function generateMnemonic(words: 12 | 24 = 12): string {
  if (words !== 12 && words !== 24) fail("invalid_argument", "words must be 12 or 24");
  return scure.generateMnemonic(english, words === 12 ? 128 : 256);
}

/**
 * BIP-39 seed (64 bytes). Validates the checksum first. Liso always uses an empty
 * passphrase; only ASCII passphrases are portable (Dart has no NFKD).
 */
export function mnemonicToSeed(mnemonic: string, passphrase = ""): Uint8Array {
  mnemonicToEntropy(mnemonic);
  if (!isAscii(passphrase)) fail("invalid_argument", "passphrase must be ASCII");
  return scure.mnemonicToSeedSync(normalizeMnemonic(mnemonic), passphrase);
}
