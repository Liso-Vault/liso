// SPDX-License-Identifier: AGPL-3.0-only
/**
 * The single decision point for "may these values go into this frame?". The background runs it
 * with browser-provided frame URLs (`sender.url`, `sender.tab.url`), never page-claimed ones;
 * the content script runs the visibility half before it asks.
 */
import type { SiteMatch } from "./matching.ts";
import type { HostAssessment } from "./phishing.ts";
import { parsePage } from "./url.ts";

export type FillKind = "login" | "card" | "identity";

export type FillRefusal =
  | "locked"
  | "not_http"
  | "cross_origin_iframe"
  | "invisible_field"
  | "site_mismatch"
  | "suggestion_unconfirmed"
  | "site_unconfirmed"
  | "homograph"
  | "insecure_http";

export interface FillContext {
  kind: FillKind;
  unlocked: boolean;
  /** URL of the frame that will receive the values (browser-provided). */
  frameUrl: string | undefined;
  /** URL of the tab's top frame (browser-provided). */
  topUrl: string | undefined;
  /** 0 for the top frame. */
  frameId: number;
  /** For logins: how the item matched the frame (null = no match at all). */
  match: Pick<SiteMatch, "kind" | "autofill" | "insecure"> | null;
  assessment: Pick<HostAssessment, "risk"> | null;
  /** Every target field passed the visibility / clickjacking checks. */
  fieldsVisible: boolean;
  /** The user confirmed filling on a plain http page. */
  confirmInsecure?: boolean;
  /** The user confirmed filling despite the IDN / lookalike warning. */
  confirmHomograph?: boolean;
  /**
   * Cards and identities: the item is already associated with this page's site (one of its URLs
   * matches the page as exact host or same site, or a trusted equivalence).
   */
  siteAssociated?: boolean;
  /** Cards and identities: the user confirmed using the item on this (new) site. */
  confirmSite?: boolean;
}

export type FillDecision =
  | { ok: true }
  | {
      ok: false;
      reason: FillRefusal;
      /** The user may override this refusal with an explicit confirmation. */
      overridable: boolean;
    };

const refuse = (reason: FillRefusal, overridable = false): FillDecision => ({
  ok: false,
  reason,
  overridable,
});

export function decideFill(ctx: FillContext): FillDecision {
  if (!ctx.unlocked) return refuse("locked");
  const frame = parsePage(ctx.frameUrl);
  if (!frame) return refuse("not_http");
  if (ctx.frameId !== 0) {
    // Never fill a cross-origin iframe: its host must equal the top frame's host. Cards and
    // identities need the full origin (scheme, host and port) to match.
    const top = parsePage(ctx.topUrl);
    if (!top || top.host !== frame.host) return refuse("cross_origin_iframe");
    if (ctx.kind !== "login" && top.origin !== frame.origin) return refuse("cross_origin_iframe");
  }
  if (!ctx.fieldsVisible) return refuse("invisible_field");
  if (ctx.kind === "login") {
    if (!ctx.match) return refuse("site_mismatch");
    if (ctx.match.kind === "suggestion") return refuse("suggestion_unconfirmed");
  } else if (!ctx.siteAssociated && !ctx.confirmSite) {
    // A card or identity goes to a site only after the user said so once (audit E5b): one
    // stray click on a page the item was never used on must not leak a card number.
    return refuse("site_unconfirmed", true);
  }
  if (ctx.assessment?.risk === "homograph" && !ctx.confirmHomograph)
    return refuse("homograph", true);
  if (frame.scheme === "http" && !ctx.confirmInsecure) return refuse("insecure_http", true);
  return { ok: true };
}

/** Card fill slots that never go into a subframe (the security code). */
export const TOP_FRAME_ONLY_SLOTS = ["ccCsc"] as const;
