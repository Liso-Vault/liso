// SPDX-License-Identifier: Apache-2.0
/** Validation patterns must compile and avoid constructs prone to catastrophic backtracking. */
import { rules } from "@liso/pack-formats";

const NESTED_QUANTIFIER = /\((?:[^()\\]|\\.)*[*+](?:[^()\\]|\\.)*\)[*+{]/;
const BACKREF = /\\[1-9]/;
const LOOKBEHIND_OR_NAMED = /\(\?</;

export function checkRegex(pattern: string): "regex.invalid" | "regex.unsafe" | null {
  if (pattern.length > rules.limits.maxRegexLength) return "regex.unsafe";
  try {
    new RegExp(pattern);
  } catch {
    return "regex.invalid";
  }
  if (NESTED_QUANTIFIER.test(pattern) || BACKREF.test(pattern) || LOOKBEHIND_OR_NAMED.test(pattern))
    return "regex.unsafe";
  return null;
}
