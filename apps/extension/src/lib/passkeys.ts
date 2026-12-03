// SPDX-License-Identifier: AGPL-3.0-only
/**
 * "Unlock with Passkey" (crypto SPEC §4.6): shared types and pure policy helpers. The background
 * keeps the slots and does the crypto; an extension page (never the popup, never the worker) runs
 * the WebAuthn ceremony and sends back only the credential id and the PRF output.
 */

/** SPEC §4.5 client guidance: passkey unlock stops after 14 days without the master password. */
export const PASSWORD_MAX_AGE_MS = 14 * 24 * 60 * 60_000;
/** A last-use time further in the future than this means the clock moved back: refuse. */
export const CLOCK_SKEW_MS = 5 * 60_000;
/** How long an enrolment started with the master password stays valid. */
export const ENROLL_TTL_MS = 5 * 60_000;

/** SPEC §4.6 rp_id: a lowercase host name of `[a-z0-9.-]`, 1-253 bytes, no port. */
const RP_ID_RE = /^[a-z0-9.-]{1,253}$/;
const IPV4_RE = /^\d{1,3}(\.\d{1,3}){3}$/;

/**
 * The WebAuthn rp id for a Liso server: its host. Chrome 122+ and Firefox 150+ let an extension
 * use any host it holds a host permission for, and the extension always has one for its server
 * (`api.lisovault.com` in the manifest, self-hosted servers granted at setup). IP addresses cannot be
 * rp ids, so a server addressed by IP gets no passkey unlock.
 */
export function rpIdForServer(serverUrl: string | null | undefined): string | null {
  if (!serverUrl) return null;
  let host: string;
  try {
    host = new URL(serverUrl).hostname.toLowerCase();
  } catch {
    return null;
  }
  if (!RP_ID_RE.test(host) || IPV4_RE.test(host)) return null;
  if (host.startsWith(".") || host.endsWith(".") || host.includes("..")) return null;
  return host;
}

/**
 * The shared rp id of the native apps and the web app (app.lisovault.com). The extension uses it
 * only for a server on lisovault.com that the extension already holds a host permission for at
 * `https://lisovault.com/*`; no host permission is added for it.
 */
export const LISOVAULT_RP_ID = "lisovault.com";
export const LISOVAULT_ORIGIN_PATTERN = "https://lisovault.com/*";

/** True for lisovault.com and its subdomains. */
export function isLisoVaultHost(host: string): boolean {
  return host === LISOVAULT_RP_ID || host.endsWith(`.${LISOVAULT_RP_ID}`);
}

/** Every rp id a slot for this server may carry: the server host, plus lisovault.com under it. */
export function rpIdCandidates(serverUrl: string | null | undefined): string[] {
  const host = rpIdForServer(serverUrl);
  if (!host) return [];
  return isLisoVaultHost(host) && host !== LISOVAULT_RP_ID ? [host, LISOVAULT_RP_ID] : [host];
}

/** True while passkey unlock may be used (SPEC §4.5 14-day rule with the clock-skew guard). */
export function passwordFresh(lastPasswordAt: number | null | undefined, now: number): boolean {
  if (typeof lastPasswordAt !== "number" || !Number.isFinite(lastPasswordAt)) return false;
  if (lastPasswordAt > now + CLOCK_SKEW_MS) return false;
  return now - lastPasswordAt <= PASSWORD_MAX_AGE_MS;
}

export type PasskeyAttachment = "platform" | "cross-platform" | null;

/** One enrolled passkey as the UI sees it (no slot bytes). */
export interface PasskeyInfo {
  /** base64url credential id. */
  id: string;
  createdAt: number;
  attachment: PasskeyAttachment;
}

export interface PasskeyListData {
  /** The rp id for this account's server, or null when the server cannot have passkeys. */
  rpId: string | null;
  /** False after 14 days without the master password (passkey unlock refused until then). */
  passwordFresh: boolean;
  /** Passkeys enrolled on this device for this account and rp id. */
  passkeys: PasskeyInfo[];
}

/** What the page needs to run `navigator.credentials.create` (no secrets). */
export interface EnrollBeginData {
  ticket: string;
  rpId: string;
  /** base64url, 32 bytes: `extensions.prf.eval.first`. */
  prfSalt: string;
  /** base64url, 32 random bytes: the WebAuthn user handle. */
  userId: string;
  userName: string;
  /** base64url credential ids already enrolled on this device. */
  excludeCredentials: string[];
}

/** What the page needs to run `navigator.credentials.get` (no secrets). */
export interface UnlockBeginData {
  rpId: string;
  credentials: { id: string; prfSalt: string }[];
}
