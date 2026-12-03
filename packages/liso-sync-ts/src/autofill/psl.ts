// SPDX-License-Identifier: Apache-2.0
/**
 * eTLD+1 over the full Public Suffix List (ICANN + PRIVATE sections, wildcard and exception
 * rules, default rule `*`), from the pinned snapshot in `@liso/pack-formats` (data/psl.json,
 * MPL-2.0). Same matcher as `@liso/pack-check` and Dart `liso_packs` `Psl`. IP literals have no
 * registrable domain and only match themselves exactly.
 */
export { isIpLiteral, publicSuffix, registrableDomain } from "@liso/pack-formats";

/** Host of an https URL, or null. */
export function httpsHost(url: string): string | null {
  const m = /^https:\/\/([a-z0-9.-]+)(:[0-9]{1,5})?(\/.*)?$/i.exec(url);
  return m?.[1] ? m[1].toLowerCase() : null;
}

const ANY_URL = /^[a-z][a-z0-9+.-]*:\/\/(?:[^@/?#]*@)?(\[[^\]]*\]|[^:/?#]+)/i;
const BARE = /^([a-z0-9.-]+\.[a-z]{2,})(?::\d+)?(?:[/?#]|$)/i;

/** Host of any `scheme://` URL (or of a bare `host/path`), lowercased, or null. */
export function hostOf(url: string): string | null {
  const u = url.trim();
  const m = ANY_URL.exec(u);
  if (m?.[1]) return m[1].toLowerCase();
  const b = BARE.exec(u);
  return b?.[1] ? b[1].toLowerCase() : null;
}

/** Lowercase scheme of a URL (`https`, `http`, `android`, ...), or null for bare hosts. */
export function schemeOf(url: string): string | null {
  const m = /^([a-z][a-z0-9+.-]*):/i.exec(url.trim());
  return m?.[1] ? m[1].toLowerCase() : null;
}
