import type { DeviceNetwork } from "@liso/contracts";

/**
 * Header the Worker sets (overwriting anything the client sent) when it forwards an account
 * socket upgrade to the AccountDO, so the DO can record where the device connected from.
 */
export const NETWORK_HEADER = "X-Liso-Device-Network";

/** Network fields as the Worker sees them, before the time is stamped. */
export type ObservedNetwork = Omit<DeviceNetwork, "at">;

type CfProps = {
  city?: unknown;
  region?: unknown;
  country?: unknown;
  asOrganization?: unknown;
};

function text(v: unknown, max: number): string | null {
  if (typeof v !== "string") return null;
  const t = v.trim();
  return t ? t.slice(0, max) : null;
}

/**
 * Shortens an IP so it names a network, not a household: IPv4 keeps the first three octets
 * (`203.0.113.x`), IPv6 the first 48 bits (`2001:db8:1234::/48`). Anything else gives null.
 */
export function maskIp(raw: string | null | undefined): string | null {
  const ip = raw?.trim();
  if (!ip) return null;
  const v4 = /^(\d{1,3})\.(\d{1,3})\.(\d{1,3})\.(\d{1,3})$/.exec(ip);
  if (v4) {
    const parts = v4.slice(1, 4).map(Number);
    if (parts.some((n) => n > 255) || Number(v4[4]) > 255) return null;
    return `${parts.join(".")}.x`;
  }
  if (!ip.includes(":") || !/^[0-9a-fA-F:.]+$/.test(ip)) return null;
  const halves = ip.split("::");
  if (halves.length > 2) return null;
  const head = halves[0] ? halves[0].split(":") : [];
  const tail = halves.length === 2 && halves[1] ? halves[1].split(":") : [];
  // An embedded IPv4 tail (::ffff:1.2.3.4) counts as two groups.
  const groupsOf = (xs: string[]) => xs.reduce((n, g) => n + (g.includes(".") ? 2 : 1), 0);
  const missing = 8 - groupsOf(head) - groupsOf(tail);
  if (halves.length === 1 ? missing !== 0 : missing < 1) return null;
  const groups = [...head, ...Array<string>(halves.length === 2 ? missing : 0).fill("0"), ...tail];
  // IPv4-mapped addresses are IPv4 clients.
  if (
    groups.slice(0, 5).every((g) => /^0+$/.test(g)) &&
    groups[5]?.toLowerCase() === "ffff" &&
    groups[6]?.includes(".")
  ) {
    return maskIp(groups[6]);
  }
  const first = groups.slice(0, 3);
  if (first.some((g) => !/^[0-9a-fA-F]{1,4}$/.test(g))) return null;
  return `${first.map((g) => Number.parseInt(g, 16).toString(16)).join(":")}::/48`;
}

/**
 * What Cloudflare tells the Worker about the caller's network, or null when it tells nothing
 * (local development, tests).
 */
export function observeNetwork(req: Request): ObservedNetwork | null {
  const cf = (req as unknown as { cf?: CfProps }).cf;
  const n: ObservedNetwork = {
    ip: maskIp(req.headers.get("CF-Connecting-IP")),
    city: text(cf?.city, 128),
    region: text(cf?.region, 128),
    country: text(cf?.country, 8),
    network: text(cf?.asOrganization, 128),
  };
  return Object.values(n).some((v) => v !== null) ? n : null;
}

/** Serializes for {@link NETWORK_HEADER} (base64 so non-ASCII city names survive). */
export function encodeNetworkHeader(n: ObservedNetwork): string {
  const bytes = new TextEncoder().encode(JSON.stringify(n));
  let bin = "";
  for (const b of bytes) bin += String.fromCharCode(b);
  return btoa(bin);
}

/** Reads {@link NETWORK_HEADER}; a missing or malformed header gives null. */
export function decodeNetworkHeader(raw: string | null): ObservedNetwork | null {
  if (!raw) return null;
  try {
    const bin = atob(raw);
    const bytes = Uint8Array.from(bin, (ch) => ch.charCodeAt(0));
    const j = JSON.parse(new TextDecoder().decode(bytes)) as Record<string, unknown>;
    if (!j || typeof j !== "object") return null;
    return {
      ip: text(j.ip, 64),
      city: text(j.city, 128),
      region: text(j.region, 128),
      country: text(j.country, 8),
      network: text(j.network, 128),
    };
  } catch {
    return null;
  }
}
