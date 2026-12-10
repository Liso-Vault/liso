// SPDX-License-Identifier: AGPL-3.0-only
/**
 * Message protocol between extension pages (popup, options), content scripts and the
 * background. Every request is validated on arrival; the background decides trust from the
 * browser-provided `sender`, never from fields in the message.
 */
import type { FillKind, FillRefusal } from "./fill-policy.ts";
import type { GiftPlan } from "./gift-code.ts";
import type { FillValues, ItemKind, ItemSummary } from "./items.ts";
import type { SiteMatch } from "./matching.ts";
import type { HostRisk } from "./phishing.ts";
import type { Settings } from "./settings.ts";
import type { AssertionCredentialJSON, RegistrationCredentialJSON } from "./webauthn.ts";

export type CopyWhat = "username" | "password" | "totp" | { fieldId: string };

/** Requests only extension pages (popup / options) may send. */
export type UiRequest =
  | { type: "status" }
  | { type: "popup.opened" }
  | { type: "setup.recover"; serverUrl: string; phrase: string; password?: string }
  | { type: "pair.start"; serverUrl: string }
  | { type: "pair.status" }
  | { type: "pair.code"; code: string }
  | { type: "pair.finish"; password?: string }
  | { type: "pair.cancel" }
  | { type: "unlock"; password: string }
  | { type: "lock" }
  | { type: "signout" }
  | { type: "search"; query: string }
  | { type: "site.matches" }
  | { type: "site.confirm"; vaultId: string; recordId: string }
  | { type: "item.get"; vaultId: string; recordId: string }
  | { type: "item.reveal"; vaultId: string; recordId: string; fieldId: string }
  | { type: "copy"; vaultId: string; recordId: string; what: CopyWhat }
  | { type: "copy.text"; text: string }
  | { type: "totp.code"; vaultId: string; recordId: string }
  | { type: "generate" }
  | { type: "fill.tab"; vaultId: string; recordId: string; confirmInsecure?: boolean }
  | { type: "settings.get" }
  | { type: "settings.set"; patch: Partial<Settings> }
  | { type: "sync.now" }
  | { type: "passkey.list" }
  | { type: "passkey.enrollBegin"; password: string }
  | {
      type: "passkey.enrollFinish";
      ticket: string;
      /** base64url raw credential id. */
      credentialId: string;
      /** base64url `prf.results.first` (32 bytes). */
      prfOutput: string;
      attachment: "platform" | "cross-platform" | null;
    }
  | { type: "passkey.enrollCancel" }
  | { type: "passkey.remove"; id: string }
  | { type: "passkey.unlockBegin" }
  | { type: "passkey.unlock"; credentialId: string; prfOutput: string }
  | { type: "UNLOCK_WITH_DESKTOP" }
  | { type: "desktop.available" }
  | { type: "move.follow" }
  | { type: "gift.availability" }
  | { type: "gift.preview"; code: string }
  | { type: "gift.redeem"; code: string }
  | { type: "pin.status" }
  | { type: "pin.set"; pin: string; persistAcrossRestart: boolean }
  | { type: "pin.remove" }
  | { type: "pin.unlock"; pin: string }
  | { type: "vaults.list" }
  | {
      type: "item.create";
      vaultId?: string;
      kind: "login" | "card" | "identity" | "note";
      title: string;
      fields: Record<string, string>;
      urls?: string[];
      notes?: string;
      favorite?: boolean;
    }
  | {
      type: "item.update";
      vaultId: string;
      recordId: string;
      title: string;
      fields: Record<string, string>;
      urls?: string[];
      notes?: string;
      favorite?: boolean;
    }
  | { type: "item.delete"; vaultId: string; recordId: string }
  | { type: "item.toggleFavorite"; vaultId: string; recordId: string }
  | {
      type: "generate.passphrase";
      words?: number;
      separator?: string;
      capitalize?: boolean;
      includeNumber?: boolean;
    }
  | { type: "gen.history" }
  | { type: "gen.historyPush"; value: string };

/** Requests content scripts send (scoped to their own frame by the background). */
export type ContentRequest =
  | { type: "cs.matches" }
  | {
      type: "cs.fill";
      vaultId: string;
      recordId: string;
      kind: FillKind;
      fieldsVisible: boolean;
      confirmInsecure?: boolean;
      confirmHomograph?: boolean;
      /** Cards and identities: the user confirmed using the item on this site. */
      confirmSite?: boolean;
    }
  | {
      type: "cs.submitted";
      username: string;
      password: string;
      newPassword?: string;
      /** The kind of form submitted (sign-up / change forms carry a new password). */
      kind?: SubmittedFormKind;
    }
  /** Step one of a two-step sign-in: the username, remembered briefly for the password step. */
  | { type: "cs.stepUsername"; username: string }
  | { type: "cs.pendingSave" }
  | { type: "cs.saveAction"; action: SaveBarAction }
  | { type: "cs.generate" }
  | { type: "cs.totp"; vaultId: string; recordId: string }
  | { type: "cs.openPopup" }
  | {
      type: "PASSKEY_LIST";
      rpId: string;
      allowCredentialIds?: string[];
      excludeCredentialIds?: string[];
      pubKeyCredParams?: number[];
    }
  | {
      type: "PASSKEY_CREATE";
      rpId: string;
      rpName?: string;
      userId: string;
      userName: string;
      userDisplayName?: string;
      challenge: string;
      discoverable?: boolean;
      pubKeyCredParams?: number[];
      excludeCredentialIds?: string[];
    }
  | {
      type: "PASSKEY_GET";
      rpId: string;
      challenge: string;
      allowCredentialIds?: string[];
      selectedCredentialId?: string;
    };

export interface PasskeyCandidate {
  credentialId: string;
  rpId: string;
  userName: string;
  userDisplayName?: string;
}

export interface PasskeyListResponse {
  available: boolean;
  reason?: string;
  /** True when an existing Liso passkey matches `excludeCredentialIds`. */
  excluded?: boolean;
  matches: PasskeyCandidate[];
}

export type PasskeyCreateResponse =
  | { handled: true; credential: RegistrationCredentialJSON }
  | { handled: false; reason: string; error?: "InvalidStateError" };

export type PasskeyGetResponse =
  | { handled: true; credential: AssertionCredentialJSON }
  | { handled: false; reason: string };

export type SubmittedFormKind = "login" | "signup" | "change";

/** Buttons of the save bar ("unlock" while the vault is locked). */
export type SaveBarAction = "save" | "update" | "never" | "dismiss" | "unlock";

/** Messages the background pushes to a tab's content scripts. */
export type TabMessage =
  | {
      type: "tab.fill";
      vaultId?: string;
      recordId?: string;
      confirmInsecure?: boolean;
      /**
       * Second round after the top frame found nothing to fill: "sub" lets same-site subframes
       * with a login form act, "focused" only the subframe that has focus.
       */
      frames?: "sub" | "focused";
    }
  | { type: "tab.generateAndFill" };

/** A frame's answer to `tab.fill`. */
export interface TabFillResult {
  handled: boolean;
  /** The top frame had nothing to fill: who should try next. */
  delegate?: "sub" | "focused";
}

/** Messages the background sends to the Chrome offscreen document. */
export type OffscreenMessage = { target: "offscreen"; type: "clipboard.write"; text: string };

export type Request = UiRequest | ContentRequest;

export type Response<T = unknown> =
  | { ok: true; data: T }
  | { ok: false; error: string; detail?: unknown };

export interface StatusData {
  enrolled: boolean;
  unlocked: boolean;
  lisoId: string | null;
  serverUrl: string | null;
  realtime: boolean;
  pending: number;
  lastSyncAt: number;
  pairing: boolean;
  /** False on Liso Cloud Free: 2FA codes are Premium (the secret stays stored). */
  totpCodes: boolean;
  /** The account uses post-quantum keys (X-Wing sharing, ML-DSA-65 identity and device). */
  postQuantum: boolean;
  /** False for passwordless fast-start accounts until a master password is added. */
  hasPassword?: boolean;
  /** The account moved to another server and this browser has not switched yet. */
  moved?: { toServer: string; cloud: boolean; fromDevice?: string } | null;
}

/** `GET /cloud/v1/gifts/preview`: what a code gives, or not valid (never why). */
export type GiftPreviewData =
  | { valid: true; plan: GiftPlan; months: number | null }
  | { valid: false };

/** A redeemed gift: the plan and its end (null = Lifetime, yours for life). */
export interface GiftRedeemData {
  plan: GiftPlan;
  months: number | null;
  endsAt: number | null;
  /** The account also has a renewing store or Dodo subscription it may want to cancel. */
  alsoSubscribed: string | null;
}

export interface ContentMatches {
  unlocked: boolean;
  /** False in cross-origin iframes and on non-http pages: show nothing. */
  allowed: boolean;
  inlineMenu: boolean;
  risk: HostRisk;
  unicodeHost: string | null;
  lookalikeOf: string | null;
  insecure: boolean;
  logins: Pick<
    SiteMatch,
    "vaultId" | "recordId" | "title" | "username" | "kind" | "autofill" | "insecure" | "hasTotp"
  >[];
  suggestions: Pick<SiteMatch, "vaultId" | "recordId" | "title" | "username">[];
  cards: Pick<ItemSummary, "vaultId" | "recordId" | "title" | "subtitle">[];
  identities: Pick<ItemSummary, "vaultId" | "recordId" | "title" | "subtitle">[];
}

export type FillResult =
  | { filled: true; values: FillValues; kind: FillKind }
  | {
      filled: false;
      reason: FillRefusal;
      overridable: boolean;
      /** For `site_unconfirmed`: the item title and the site to show in the confirmation. */
      title?: string;
      site?: string;
    };

export interface PendingSaveView {
  /** "locked": the vault is locked; the bar offers to unlock, then saves. */
  mode: "save" | "update" | "locked";
  title: string;
  username: string;
  /** Where the login was typed (shown even when the bar appears on another site). */
  host: string;
  kind: SubmittedFormKind;
  /** The bar is shown on a different site than `host` (a sign-in redirect). */
  crossSite: boolean;
}

export interface ItemDetailField {
  id: string;
  label: string;
  type: string;
  sensitive: boolean;
  /** Plain value for non-sensitive fields; null for sensitive ones (use `item.reveal`). */
  value: string | null;
}

export interface ItemDetail extends ItemSummary {
  kindLabel: ItemKind;
  urls: string[];
  notes: string;
  fields: ItemDetailField[];
}

export interface PairStatus {
  state: "idle" | "waiting" | "approver_joined" | "code_rejected" | "granted" | "done" | "failed";
  qrText?: string;
  expiresAt?: number;
  attemptsLeft?: number;
  error?: string;
}

const UI_TYPES = new Set<string>([
  "status",
  "popup.opened",
  "setup.recover",
  "pair.start",
  "pair.status",
  "pair.code",
  "pair.finish",
  "pair.cancel",
  "unlock",
  "lock",
  "signout",
  "search",
  "site.matches",
  "site.confirm",
  "item.get",
  "item.reveal",
  "copy",
  "copy.text",
  "totp.code",
  "generate",
  "fill.tab",
  "settings.get",
  "settings.set",
  "sync.now",
  "passkey.list",
  "passkey.enrollBegin",
  "passkey.enrollFinish",
  "passkey.enrollCancel",
  "passkey.remove",
  "passkey.unlockBegin",
  "passkey.unlock",
  "UNLOCK_WITH_DESKTOP",
  "desktop.available",
  "move.follow",
  "gift.availability",
  "gift.preview",
  "gift.redeem",
  "pin.status",
  "pin.set",
  "pin.remove",
  "pin.unlock",
  "vaults.list",
  "item.create",
  "item.update",
  "item.delete",
  "item.toggleFavorite",
  "generate.passphrase",
  "gen.history",
  "gen.historyPush",
]);

const CS_TYPES = new Set<string>([
  "cs.matches",
  "cs.fill",
  "cs.submitted",
  "cs.stepUsername",
  "cs.pendingSave",
  "cs.saveAction",
  "cs.generate",
  "cs.totp",
  "cs.openPopup",
  "PASSKEY_LIST",
  "PASSKEY_CREATE",
  "PASSKEY_GET",
]);

const isStr = (v: unknown, max = 4096): v is string => typeof v === "string" && v.length <= max;
const optStr = (v: unknown, max = 4096) => v === undefined || isStr(v, max);
const optBool = (v: unknown) => v === undefined || typeof v === "boolean";
const B64URL = /^[A-Za-z0-9_-]+$/;
/** base64url of 1..1023 bytes (a WebAuthn credential id). */
const isCredId = (v: unknown) => isStr(v, 1364) && v.length > 0 && B64URL.test(v);
/** base64url of exactly 32 bytes (a PRF output), unpadded. */
const isPrf = (v: unknown) => isStr(v, 43) && v.length === 43 && B64URL.test(v);

/** Structural validation of an incoming request (types and size limits). */
export function parseRequest(raw: unknown): Request | null {
  if (!raw || typeof raw !== "object") return null;
  const m = raw as Record<string, unknown>;
  if (typeof m.type !== "string" || (!UI_TYPES.has(m.type) && !CS_TYPES.has(m.type))) return null;
  const ids = () => isStr(m.vaultId, 64) && isStr(m.recordId, 64);
  switch (m.type) {
    case "setup.recover":
      return isStr(m.serverUrl, 2048) && isStr(m.phrase, 1024) && optStr(m.password, 1024)
        ? (m as Request)
        : null;
    case "pair.start":
      return isStr(m.serverUrl, 2048) ? (m as Request) : null;
    case "pair.code":
      return isStr(m.code, 16) ? (m as Request) : null;
    case "pair.finish":
      return optStr(m.password, 1024) ? (m as Request) : null;
    case "unlock":
    case "passkey.enrollBegin":
      return isStr(m.password, 1024) ? (m as Request) : null;
    case "passkey.enrollFinish":
      return isStr(m.ticket, 64) &&
        isCredId(m.credentialId) &&
        isPrf(m.prfOutput) &&
        (m.attachment === "platform" || m.attachment === "cross-platform" || m.attachment === null)
        ? (m as Request)
        : null;
    case "passkey.remove":
      return isCredId(m.id) ? (m as Request) : null;
    case "passkey.unlock":
      return isCredId(m.credentialId) && isPrf(m.prfOutput) ? (m as Request) : null;
    case "search":
      return isStr(m.query, 256) ? (m as Request) : null;
    case "site.confirm":
    case "item.get":
    case "totp.code":
      return ids() ? (m as Request) : null;
    case "item.reveal":
      return ids() && isStr(m.fieldId, 64) ? (m as Request) : null;
    case "copy": {
      const w = m.what;
      const okWhat =
        w === "username" ||
        w === "password" ||
        w === "totp" ||
        (!!w && typeof w === "object" && isStr((w as { fieldId?: unknown }).fieldId, 64));
      return ids() && okWhat ? (m as Request) : null;
    }
    case "copy.text":
      return isStr(m.text, 1024) ? (m as Request) : null;
    case "gift.preview":
    case "gift.redeem":
      return isStr(m.code, 2048) ? (m as Request) : null;
    case "pin.set":
      return isStr(m.pin, 64) && typeof m.persistAcrossRestart === "boolean"
        ? (m as Request)
        : null;
    case "pin.unlock":
      return isStr(m.pin, 64) ? (m as Request) : null;
    case "item.create": {
      const okKind =
        m.kind === "login" || m.kind === "card" || m.kind === "identity" || m.kind === "note";
      const okFields =
        !!m.fields &&
        typeof m.fields === "object" &&
        !Array.isArray(m.fields) &&
        Object.entries(m.fields as Record<string, unknown>).every(
          ([k, v]) => isStr(k, 64) && isStr(v, 4096),
        );
      const okUrls =
        m.urls === undefined ||
        (Array.isArray(m.urls) && m.urls.length <= 20 && m.urls.every((u) => isStr(u, 2048)));
      return optStr(m.vaultId, 64) &&
        okKind &&
        isStr(m.title, 256) &&
        okFields &&
        okUrls &&
        optStr(m.notes, 32_768) &&
        optBool(m.favorite)
        ? (m as Request)
        : null;
    }
    case "item.update": {
      const okFields =
        !!m.fields &&
        typeof m.fields === "object" &&
        !Array.isArray(m.fields) &&
        Object.entries(m.fields as Record<string, unknown>).every(
          ([k, v]) => isStr(k, 64) && isStr(v, 4096),
        );
      const okUrls =
        m.urls === undefined ||
        (Array.isArray(m.urls) && m.urls.length <= 20 && m.urls.every((u) => isStr(u, 2048)));
      return ids() &&
        isStr(m.title, 256) &&
        okFields &&
        okUrls &&
        optStr(m.notes, 32_768) &&
        optBool(m.favorite)
        ? (m as Request)
        : null;
    }
    case "item.delete":
    case "item.toggleFavorite":
    case "cs.totp":
      return ids() ? (m as Request) : null;
    case "generate.passphrase":
      return (m.words === undefined ||
        (typeof m.words === "number" && m.words >= 3 && m.words <= 12)) &&
        optStr(m.separator, 4) &&
        optBool(m.capitalize) &&
        optBool(m.includeNumber)
        ? (m as Request)
        : null;
    case "gen.historyPush":
      return isStr(m.value, 512) ? (m as Request) : null;
    case "fill.tab":
      return ids() && optBool(m.confirmInsecure) ? (m as Request) : null;
    case "settings.set":
      return m.patch && typeof m.patch === "object" ? (m as Request) : null;
    case "cs.fill":
      return ids() &&
        (m.kind === "login" || m.kind === "card" || m.kind === "identity") &&
        typeof m.fieldsVisible === "boolean" &&
        optBool(m.confirmInsecure) &&
        optBool(m.confirmHomograph) &&
        optBool(m.confirmSite)
        ? (m as Request)
        : null;
    case "cs.submitted":
      return isStr(m.username, 512) &&
        isStr(m.password, 1024) &&
        optStr(m.newPassword, 1024) &&
        (m.kind === undefined || m.kind === "login" || m.kind === "signup" || m.kind === "change")
        ? (m as Request)
        : null;
    case "cs.stepUsername":
      return isStr(m.username, 512) && m.username.trim().length > 0 ? (m as Request) : null;
    case "cs.saveAction":
      return ["save", "update", "never", "dismiss", "unlock"].includes(m.action as string)
        ? (m as Request)
        : null;
    case "PASSKEY_LIST":
      return isStr(m.rpId, 253) &&
        (m.allowCredentialIds === undefined ||
          (Array.isArray(m.allowCredentialIds) &&
            m.allowCredentialIds.length <= 64 &&
            m.allowCredentialIds.every((id) => isCredId(id)))) &&
        (m.excludeCredentialIds === undefined ||
          (Array.isArray(m.excludeCredentialIds) &&
            m.excludeCredentialIds.length <= 64 &&
            m.excludeCredentialIds.every((id) => isCredId(id)))) &&
        (m.pubKeyCredParams === undefined ||
          (Array.isArray(m.pubKeyCredParams) &&
            m.pubKeyCredParams.length <= 32 &&
            m.pubKeyCredParams.every((a) => typeof a === "number" && Number.isInteger(a))))
        ? (m as Request)
        : null;
    case "PASSKEY_CREATE":
      return isStr(m.rpId, 253) &&
        optStr(m.rpName, 200) &&
        isStr(m.userId, 100) &&
        B64URL.test(m.userId) &&
        isStr(m.userName, 500) &&
        optStr(m.userDisplayName, 500) &&
        isStr(m.challenge, 512) &&
        B64URL.test(m.challenge) &&
        optBool(m.discoverable) &&
        (m.pubKeyCredParams === undefined ||
          (Array.isArray(m.pubKeyCredParams) &&
            m.pubKeyCredParams.length <= 32 &&
            m.pubKeyCredParams.every((a) => typeof a === "number" && Number.isInteger(a)))) &&
        (m.excludeCredentialIds === undefined ||
          (Array.isArray(m.excludeCredentialIds) &&
            m.excludeCredentialIds.length <= 64 &&
            m.excludeCredentialIds.every((id) => isCredId(id))))
        ? (m as Request)
        : null;
    case "PASSKEY_GET":
      return isStr(m.rpId, 253) &&
        isStr(m.challenge, 512) &&
        B64URL.test(m.challenge) &&
        (m.allowCredentialIds === undefined ||
          (Array.isArray(m.allowCredentialIds) &&
            m.allowCredentialIds.length <= 64 &&
            m.allowCredentialIds.every((id) => isCredId(id)))) &&
        (m.selectedCredentialId === undefined || isCredId(m.selectedCredentialId))
        ? (m as Request)
        : null;
    default:
      return m as Request;
  }
}

export function isContentRequest(r: Request): r is ContentRequest {
  return CS_TYPES.has(r.type);
}
