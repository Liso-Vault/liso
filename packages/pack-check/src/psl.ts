// SPDX-License-Identifier: Apache-2.0
/**
 * eTLD+1 over the full Public Suffix List (ICANN + PRIVATE, wildcard and exception rules). The
 * matcher and the pinned list live in `@liso/pack-formats` (src/psl.ts, data/psl.json) so
 * pack-check, `@liso/sync-ts` and Dart `liso_packs` share one data file and one set of vectors.
 */
export { isIpLiteral, publicSuffix, registrableDomain } from "@liso/pack-formats";

/** Host of an https URL, or null. */
export function urlHost(url: string): string | null {
  const m = /^https:\/\/([a-z0-9.-]+)(:[0-9]{1,5})?(\/.*)?$/i.exec(url);
  return m?.[1] ? m[1].toLowerCase() : null;
}
