// SPDX-License-Identifier: Apache-2.0
/** RFC 4226 HOTP / RFC 6238 TOTP for the record `totp` / `hotp` field values. */
import type { HotpValue, OtpAlgorithm, TotpValue } from "@liso/contracts";
import { hmac } from "@noble/hashes/hmac.js";
import { sha1 } from "@noble/hashes/legacy.js";
import { sha256, sha512 } from "@noble/hashes/sha2.js";

const B32 = "ABCDEFGHIJKLMNOPQRSTUVWXYZ234567";

/** Lenient RFC 4648 base32 decode for OTP secrets (case, spaces, dashes and `=` ignored). */
export function base32Decode(text: string): Uint8Array {
  const clean = text.toUpperCase().replace(/[\s=-]/g, "");
  const out: number[] = [];
  let acc = 0;
  let bits = 0;
  for (const c of clean) {
    const v = B32.indexOf(c);
    if (v < 0) throw new Error("invalid base32 secret");
    acc = (acc << 5) | v;
    bits += 5;
    if (bits >= 8) {
      bits -= 8;
      out.push((acc >>> bits) & 0xff);
    }
  }
  return Uint8Array.from(out);
}

function hash(alg: OtpAlgorithm) {
  return alg === "sha256" ? sha256 : alg === "sha512" ? sha512 : sha1;
}

/** RFC 4226 HOTP code. */
export function hotp(
  secret: Uint8Array,
  counter: number,
  opts: { algorithm?: OtpAlgorithm; digits?: number } = {},
): string {
  const digits = opts.digits ?? 6;
  const msg = new Uint8Array(8);
  new DataView(msg.buffer).setBigUint64(0, BigInt(counter));
  const mac = hmac(hash(opts.algorithm ?? "sha1"), secret, msg);
  const off = (mac[mac.length - 1] as number) & 0x0f;
  const bin =
    (((mac[off] as number) & 0x7f) << 24) |
    ((mac[off + 1] as number) << 16) |
    ((mac[off + 2] as number) << 8) |
    (mac[off + 3] as number);
  return String(bin % 10 ** digits).padStart(digits, "0");
}

export interface TotpCode {
  code: string;
  /** Seconds until the code changes. */
  remaining: number;
  period: number;
}

/** RFC 6238 TOTP code for a record `totp` value at `nowMs`. */
export function totp(value: TotpValue, nowMs: number = Date.now()): TotpCode {
  const period = value.period > 0 ? value.period : 30;
  const t = Math.floor(nowMs / 1000);
  return {
    code: hotp(base32Decode(value.secret), Math.floor(t / period), {
      algorithm: value.algorithm,
      digits: value.digits,
    }),
    remaining: period - (t % period),
    period,
  };
}

/** Code for a record `hotp` value (the caller increments `counter` after use). */
export function hotpCode(value: HotpValue): string {
  return hotp(base32Decode(value.secret), value.counter, {
    algorithm: value.algorithm,
    digits: value.digits,
  });
}

/**
 * Parses `otpauth://totp/Issuer:label?secret=...&issuer=...&algorithm=SHA1&digits=6&period=30`
 * (Key Uri Format) or a bare base32 secret into a record `totp` value.
 */
export function parseOtpauth(input: string): TotpValue {
  const s = input.replace(/[\uFEFF\u200B-\u200D\u2060]/g, "").trim();
  if (!/^otpauth:\/\//i.test(s)) {
    const secret = s.toUpperCase().replace(/[\s=-]/g, "");
    if (!secret || base32Decode(secret).length === 0) throw new Error("empty base32 secret");
    return { secret, algorithm: "sha1", digits: 6, period: 30 };
  }
  const qIdx = s.indexOf("?");
  const hashIdx = s.indexOf("#");
  const safeUri =
    hashIdx >= 0 && (qIdx < 0 || hashIdx < qIdx)
      ? s.slice(0, qIdx >= 0 ? qIdx : s.length).replace(/#/g, "%23") +
        (qIdx >= 0 ? s.slice(qIdx) : "")
      : s;
  const u = new URL(safeUri);
  if (u.host.toLowerCase() !== "totp") throw new Error("only otpauth://totp is supported here");
  const p = new Map<string, string>();
  for (const [k, v] of u.searchParams) p.set(k.toLowerCase(), v);
  const secret = (p.get("secret") ?? "").toUpperCase().replace(/[\s=-]/g, "");
  if (!secret || base32Decode(secret).length === 0) throw new Error("otpauth URI has no secret");
  const rawAlg = (p.get("algorithm") ?? "")
    .trim()
    .toLowerCase()
    .replace(/[\s_-]/g, "")
    .replace(/^hmac/, "");
  const algorithm: OtpAlgorithm = rawAlg === "sha256" || rawAlg === "sha512" ? rawAlg : "sha1";
  const digits = Number(p.get("digits") || 6);
  const period = Number(p.get("period") || 30);
  const rawPath = u.pathname.replace(/^\//, "");
  let label = rawPath;
  try {
    label = decodeURIComponent(rawPath);
  } catch {
    label = rawPath;
  }
  const issuer = p.get("issuer")?.trim() || (label.includes(":") ? label.split(":")[0] : undefined);
  const name = label.includes(":") ? label.slice(label.indexOf(":") + 1) : label;
  return {
    secret,
    algorithm,
    digits: Number.isInteger(digits) && digits >= 6 && digits <= 10 ? digits : 6,
    period: Number.isInteger(period) && period > 0 ? period : 30,
    ...(issuer?.trim() ? { issuer: issuer.trim() } : {}),
    ...(name.trim() ? { label: name.trim() } : {}),
  };
}
