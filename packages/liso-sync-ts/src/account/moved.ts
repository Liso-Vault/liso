// SPDX-License-Identifier: Apache-2.0
/**
 * "Move to Liso Cloud" on the following side (crypto-spec §15.10): how this device learns that
 * its account moved to another server. Two sources:
 *
 * - the encrypted settings-record pref `account.moved` in the personal vault (only the
 *   account's own devices can write or read it), and
 * - the old server's signed notice (`GET /v1/account/moved`, or `details.notice` of an
 *   `account_moved` error), trusted only after both identity signatures verify.
 */
import { type AccountMovedNotice, signingBytes } from "@liso/contracts";
import { mldsa65Verify, verifyDetached } from "@liso/crypto-ts";
import { LisoApiError } from "../errors.js";
import { normalizeServerUrl, unb64 } from "../util.js";

/** Settings-record pref (personal vault) that names the account's new server. */
export const MOVED_PREF_KEY = "account.moved";

/** Meta key where this device remembers a notice it accepted (no secrets). */
export const MOVED_NOTICE_META = "move.notice";

/** Where the account moved, from the settings pref or a verified server notice. */
export interface MovedNotice {
  /** Base URL of the server the account moved to. */
  to_server: string;
  moved_at: number;
  /** Name of the device that moved the account, when known. */
  from_device?: string;
  /** Vaults that got a new id on the new server (old id → new id). */
  vault_map?: Record<string, string>;
  /** Vaults that stayed on the old server. */
  dropped?: string[];
}

/** The identity keys a server notice must be signed by. */
export interface MovedNoticeSigner {
  account_id: string;
  identity_pubkey: string;
  pq_identity_pubkey: string;
}

function isHttpUrl(s: string): boolean {
  try {
    const u = new URL(s);
    return (u.protocol === "https:" || u.protocol === "http:") && u.host !== "";
  } catch {
    return false;
  }
}

/** Parses a settings-pref value (or a stored notice); null when it is not a valid notice. */
export function parseMovedNotice(v: unknown): MovedNotice | null {
  if (!v || typeof v !== "object" || Array.isArray(v)) return null;
  const o = v as Record<string, unknown>;
  if (typeof o.to_server !== "string" || o.to_server.length > 2048 || !isHttpUrl(o.to_server))
    return null;
  if (typeof o.moved_at !== "number" || !Number.isFinite(o.moved_at)) return null;
  const n: MovedNotice = { to_server: o.to_server, moved_at: Math.trunc(o.moved_at) };
  if (typeof o.from_device === "string") n.from_device = o.from_device.slice(0, 200);
  if (o.vault_map && typeof o.vault_map === "object" && !Array.isArray(o.vault_map)) {
    const map: Record<string, string> = {};
    for (const [k, val] of Object.entries(o.vault_map as Record<string, unknown>)) {
      if (typeof val === "string") map[k] = val;
    }
    if (Object.keys(map).length) n.vault_map = map;
  }
  if (Array.isArray(o.dropped)) {
    const d = o.dropped.filter((x): x is string => typeof x === "string");
    if (d.length) n.dropped = d;
  }
  return n;
}

/** True when both URLs name the same server (scheme, host and port). */
export function sameServer(a: string, b: string): boolean {
  try {
    return normalizeServerUrl(a) === normalizeServerUrl(b);
  } catch {
    return a.replace(/\/+$/, "") === b.replace(/\/+$/, "");
  }
}

/**
 * Checks the hybrid signature (Ed25519 + ML-DSA-65, purpose `account_moved`) of a server's
 * notice against the account's identity keys. A server cannot forge one.
 */
export function verifyServerMovedNotice(
  n: AccountMovedNotice,
  account: MovedNoticeSigner,
): boolean {
  if (n.account_id !== account.account_id) return false;
  try {
    const msg = signingBytes("account_moved", {
      challenge: n.challenge,
      account_id: n.account_id,
      to_server: n.to_server,
      moved_at: n.moved_at,
    });
    return (
      verifyDetached(unb64(n.signature), msg, unb64(account.identity_pubkey)) &&
      mldsa65Verify(unb64(n.pq_signature), msg, unb64(account.pq_identity_pubkey))
    );
  } catch {
    return false;
  }
}

/** The raw server notice in an `account_moved` error (not yet verified), or null. */
export function serverNoticeFromError(err: unknown): AccountMovedNotice | null {
  if (!(err instanceof LisoApiError) || (err.code as string) !== "account_moved") return null;
  const d = err.details;
  const raw = d && typeof d === "object" ? (d as { notice?: unknown }).notice : undefined;
  return asServerNotice(raw);
}

/** Structural check of a server notice (the signature is checked by `verifyServerMovedNotice`). */
export function asServerNotice(raw: unknown): AccountMovedNotice | null {
  if (!raw || typeof raw !== "object") return null;
  const o = raw as Record<string, unknown>;
  if (
    typeof o.challenge !== "string" ||
    typeof o.account_id !== "string" ||
    typeof o.to_server !== "string" ||
    !isHttpUrl(o.to_server) ||
    typeof o.moved_at !== "number" ||
    typeof o.signature !== "string" ||
    typeof o.pq_signature !== "string"
  )
    return null;
  return o as unknown as AccountMovedNotice;
}
