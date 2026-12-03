// SPDX-License-Identifier: Apache-2.0
/**
 * Domain knowledge from installed packs, ported from `dart/liso_packs` `DomainMatcher`
 * (same semantics, PLAN §7 rules 1-2): equivalence groups carry a trust flag; groups from packs
 * that are not first-party or gallery-reviewed only ever produce `suggestion` matches, which
 * must never autofill until the user confirms that group for the item.
 */
import type { Domains } from "@liso/pack-formats";
import { hostOf, httpsHost, registrableDomain } from "./psl.js";

export type DomainMatchKind = "none" | "exactHost" | "sameSite" | "equivalent" | "suggestion";

export interface DomainMatch {
  kind: DomainMatchKind;
  /** `<domains doc id>#<group id>` for equivalence matches. */
  groupId?: string;
  /** True when the client may fill without asking. */
  autofill: boolean;
}

export interface AppLink {
  platform: string;
  appId: string;
  domain: string;
  autofill: boolean;
}

interface Group {
  id: string;
  domains: Set<string>;
  autofill: boolean;
}

const match = (kind: DomainMatchKind, groupId?: string): DomainMatch => ({
  kind,
  ...(groupId ? { groupId } : {}),
  autofill: kind === "exactHost" || kind === "sameSite" || kind === "equivalent",
});

export class DomainMatcher {
  private readonly groups: Group[] = [];
  private readonly apps: AppLink[] = [];
  private readonly change = new Map<string, string>();
  private readonly twoFactor = new Map<string, Set<string>>();

  /** Adds one decoded `domains` document. `elevated` is true for first-party or reviewed packs. */
  addDocument(doc: Domains, opts: { elevated: boolean }): void {
    for (const g of doc.equivalences ?? []) {
      this.groups.push({
        id: `${doc.id}#${g.id}`,
        domains: new Set(g.domains),
        autofill: opts.elevated,
      });
    }
    for (const a of doc.apps ?? []) {
      this.apps.push({
        platform: a.platform,
        appId: a.id,
        domain: a.domain,
        autofill: opts.elevated,
      });
    }
    for (const c of doc.passwordChange ?? []) {
      const reg = registrableDomain(c.domain);
      const host = httpsHost(c.url);
      // Never follow a change URL off the item's site (PLAN §7 rule 2).
      if (reg && host && registrableDomain(host) === reg && !this.change.has(c.domain)) {
        this.change.set(c.domain, c.url);
      }
    }
    for (const t of doc.twoFactor ?? []) {
      const reg = registrableDomain(t.domain);
      if (!reg) continue;
      let set = this.twoFactor.get(reg);
      if (!set) {
        set = new Set();
        this.twoFactor.set(reg, set);
      }
      for (const m of t.methods) set.add(m);
    }
  }

  /** The registrable domain of a URL or host. */
  static siteOf(urlOrHost: string): string | null {
    const host = hostOf(urlOrHost) ?? urlOrHost.trim().toLowerCase();
    return registrableDomain(host);
  }

  /**
   * How `itemUrl` relates to `pageUrl`. Groups in `confirmedGroups` (the user confirmed them for
   * this item) count as `equivalent`.
   */
  match(
    itemUrl: string,
    pageUrl: string,
    confirmedGroups: ReadonlySet<string> = new Set(),
  ): DomainMatch {
    const a = hostOf(itemUrl);
    const b = hostOf(pageUrl);
    if (!a || !b) return match("none");
    if (a === b) return match("exactHost");
    const ra = registrableDomain(a);
    const rb = registrableDomain(b);
    if (!ra || !rb) return match("none");
    if (ra === rb) return match("sameSite");
    let suggestion: DomainMatch | null = null;
    for (const g of this.groups) {
      if (g.domains.has(ra) && g.domains.has(rb)) {
        if (g.autofill || confirmedGroups.has(g.id)) return match("equivalent", g.id);
        suggestion ??= match("suggestion", g.id);
      }
    }
    return suggestion ?? match("none");
  }

  /** Domains linked to a native app id. */
  appLinks(platform: string, appId: string): AppLink[] {
    return this.apps.filter((l) => l.platform === platform && l.appId === appId);
  }

  /** A pack-provided change-password page on the same site, else `/.well-known/change-password`. */
  passwordChangeUrl(url: string): string | null {
    const host = hostOf(url);
    if (!host) return null;
    const reg = registrableDomain(host);
    if (!reg) return null;
    return (
      this.change.get(host) ?? this.change.get(reg) ?? `https://${reg}/.well-known/change-password`
    );
  }

  hasPasswordChangePage(url: string): boolean {
    const host = hostOf(url);
    const reg = host ? registrableDomain(host) : null;
    return !!reg && (this.change.has(host as string) || this.change.has(reg));
  }

  /** Two-factor methods the site behind `url` supports (empty when unknown). */
  twoFactorMethods(url: string): ReadonlySet<string> {
    const site = DomainMatcher.siteOf(url);
    return (site && this.twoFactor.get(site)) || new Set();
  }
}
