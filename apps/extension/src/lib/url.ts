// SPDX-License-Identifier: AGPL-3.0-only
import { registrableDomain } from "@liso/sync-ts";

export interface PageInfo {
  /** Normalized href (WHATWG URL). */
  url: string;
  origin: string;
  scheme: "https" | "http";
  /** ASCII (punycode) host without port; IPv6 keeps its brackets. */
  host: string;
  /** Explicit port or "" for the scheme default. */
  port: string;
  /** eTLD+1, or null for IPs, single-label and local hosts. */
  site: string | null;
  isIp: boolean;
  /** localhost, *.localhost and private-network names: never fuzzy-matched. */
  isLocal: boolean;
}

const LOCAL_SUFFIXES = [".localhost", ".local", ".internal", ".home.arpa", ".lan"];

export function isIpHost(host: string): boolean {
  const h = host.toLowerCase();
  return /^\d{1,3}(\.\d{1,3}){3}$/.test(h) || h.startsWith("[") || h.includes(":");
}

export function isLocalHost(host: string): boolean {
  const h = host.toLowerCase().replace(/\.$/, "");
  return h === "localhost" || !h.includes(".") || LOCAL_SUFFIXES.some((s) => h.endsWith(s));
}

/**
 * Parses an http(s) URL with the WHATWG parser (which also canonicalizes tricky hosts such as
 * `0x7f.1` → `127.0.0.1` and Unicode → punycode). Returns null for any other scheme.
 */
export function parsePage(raw: string | undefined | null): PageInfo | null {
  if (!raw) return null;
  let u: URL;
  try {
    u = new URL(raw);
  } catch {
    return null;
  }
  if (u.protocol !== "https:" && u.protocol !== "http:") return null;
  const host = u.hostname.toLowerCase();
  if (!host) return null;
  const isIp = isIpHost(host);
  const isLocal = !isIp && isLocalHost(host);
  return {
    url: u.href,
    origin: u.origin,
    scheme: u.protocol === "https:" ? "https" : "http",
    host,
    port: u.port,
    site: isIp || isLocal ? null : registrableDomain(host),
    isIp,
    isLocal,
  };
}

/** Parses an item URL; bare hosts (`github.com/login`) are read as https. */
export function parseItemUrl(raw: string): PageInfo | null {
  const t = raw.trim();
  if (!t) return null;
  return parsePage(/^[a-z][a-z0-9+.-]*:\/\//i.test(t) ? t : `https://${t}`);
}

/** True when two frames are on the same host (scheme and port may differ). */
export function sameHost(a: string | undefined, b: string | undefined): boolean {
  const pa = parsePage(a);
  const pb = parsePage(b);
  return !!pa && !!pb && pa.host === pb.host;
}
