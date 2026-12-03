// SPDX-License-Identifier: AGPL-3.0-only
/**
 * Current-site matching (PLAN §7, §9.2) on top of `@liso/sync-ts` `findCredentials`:
 * - exact host first, then same eTLD+1, then trusted (first-party/reviewed) equivalences;
 * - IP addresses and localhost/private names only ever match the exact host and port;
 * - unreviewed equivalences come back as `suggestions` that never autofill until the user
 *   confirms them for that item (which adds the site to the item's URLs);
 * - on a homograph page nothing autofills.
 */
import type { Template } from "@liso/pack-formats";
import { type DomainMatcher, findCredentials, type ItemEntry } from "@liso/sync-ts";
import { assessHost, type HostAssessment } from "./phishing.ts";
import { type PageInfo, parseItemUrl, parsePage } from "./url.ts";

export interface SiteMatch {
  vaultId: string;
  recordId: string;
  title: string;
  username: string | null;
  itemUrl: string;
  kind: "exactHost" | "sameSite" | "equivalent" | "suggestion";
  groupId?: string;
  /** May be filled on user request without a confirmation step. */
  autofill: boolean;
  /** The page is http while the item is https (fill needs confirmation). */
  insecure: boolean;
  hasPassword: boolean;
  hasTotp: boolean;
}

export interface SiteMatches {
  page: PageInfo | null;
  assessment: HostAssessment | null;
  /** Autofill-grade matches, best first. */
  matches: SiteMatch[];
  /** Unreviewed equivalences: shown, never filled until confirmed. */
  suggestions: SiteMatch[];
}

/** eTLD+1s of every item URL (for lookalike detection). */
export function knownSites(items: readonly ItemEntry[]): Set<string> {
  const out = new Set<string>();
  for (const r of items) {
    for (const u of r.payload.urls) {
      const p = parseItemUrl(u.url);
      if (p?.site) out.add(p.site);
    }
  }
  return out;
}

function exactOrigin(itemUrl: string, page: PageInfo): boolean {
  const i = parseItemUrl(itemUrl);
  return !!i && i.host === page.host && i.port === page.port;
}

export function matchSite(
  items: readonly ItemEntry[],
  pageUrl: string | undefined,
  matcher: DomainMatcher,
  opts: { templates?: (templateId: string) => Template | undefined } = {},
): SiteMatches {
  const page = parsePage(pageUrl);
  if (!page) return { page: null, assessment: null, matches: [], suggestions: [] };
  const assessment = assessHost(page.host, knownSites(items));
  const raw = findCredentials(items, page.url, matcher, {
    includeSuggestions: true,
    ...(opts.templates ? { templates: opts.templates } : {}),
  });
  const matches: SiteMatch[] = [];
  const suggestions: SiteMatch[] = [];
  for (const m of raw) {
    if (m.match.kind === "none") continue;
    const item = parseItemUrl(m.itemUrl);
    // Never fuzzy-match IPs or local names, on either side.
    if (page.isIp || page.isLocal || item?.isIp || item?.isLocal) {
      if (m.match.kind !== "exactHost" || !exactOrigin(m.itemUrl, page)) continue;
    }
    const s: SiteMatch = {
      vaultId: m.record.vaultId,
      recordId: m.record.recordId,
      title: m.record.payload.title,
      username: m.username,
      itemUrl: m.itemUrl,
      kind: m.match.kind,
      ...(m.match.groupId ? { groupId: m.match.groupId } : {}),
      autofill: m.autofill && assessment.risk !== "homograph",
      insecure: m.insecure,
      hasPassword: m.hasPassword,
      hasTotp: m.hasTotp,
    };
    if (m.match.kind === "suggestion") suggestions.push({ ...s, autofill: false });
    else matches.push(s);
  }
  return { page, assessment, matches, suggestions };
}
