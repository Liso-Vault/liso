/**
 * Canonical signing bytes shared by every client and the server.
 *
 * Signed statements (device enrollment, auth challenges, invites, account deletion, recovery
 * key rotation) are signed over:
 *
 *     utf8("liso/v2/sig/" + purpose + "\n" + canonicalJson(statement))
 *
 * `canonicalJson` is a strict subset of RFC 8785 (JCS) for the values our statements use:
 * objects with keys sorted by UTF-16 code units, arrays, strings, booleans, null and safe
 * integers. No floats, no whitespace. Keys whose value is `undefined` are dropped.
 */

export const SIGNATURE_PURPOSES = [
  "auth",
  "recovery_auth",
  "register",
  "device_enroll",
  "device_possession",
  "vault_invite",
  "account_delete",
  "recovery_rotate",
  "pairing_code",
  "pairing_join",
  "key_binding",
  "key_binding_pq",
  "account_moved",
  "agent_approval",
] as const;
export type SignaturePurpose = (typeof SIGNATURE_PURPOSES)[number];

export type CanonicalValue =
  | string
  | number
  | boolean
  | null
  | CanonicalValue[]
  | { [key: string]: CanonicalValue | undefined };

export function canonicalJson(value: CanonicalValue | undefined): string {
  if (value === null) return "null";
  switch (typeof value) {
    case "string":
      return JSON.stringify(value);
    case "boolean":
      return value ? "true" : "false";
    case "number":
      if (!Number.isSafeInteger(value))
        throw new Error("canonicalJson: only safe integers allowed");
      return String(value);
    case "object": {
      if (Array.isArray(value)) return `[${value.map((v) => canonicalJson(v)).join(",")}]`;
      const keys = Object.keys(value)
        .filter((k) => value[k] !== undefined)
        .sort();
      return `{${keys.map((k) => `${JSON.stringify(k)}:${canonicalJson(value[k])}`).join(",")}}`;
    }
    default:
      throw new Error(`canonicalJson: unsupported value type ${typeof value}`);
  }
}

export function signingString(purpose: SignaturePurpose, statement: CanonicalValue): string {
  return `liso/v2/sig/${purpose}\n${canonicalJson(statement)}`;
}

export function signingBytes(purpose: SignaturePurpose, statement: CanonicalValue): Uint8Array {
  return new TextEncoder().encode(signingString(purpose, statement));
}

/** base64url without padding. */
export function toB64Url(bytes: Uint8Array): string {
  let bin = "";
  for (const b of bytes) bin += String.fromCharCode(b);
  return btoa(bin).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
}

const B64URL_ALPHABET = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_";

/** Strict unpadded base64url (RFC 4648 §5): rejects padding, bad length, and non-zero trailing bits. */
export function fromB64Url(s: string): Uint8Array {
  if (!/^[A-Za-z0-9_-]*$/.test(s)) throw new Error("invalid base64url");
  const rem = s.length % 4;
  if (rem === 1) throw new Error("invalid base64url");
  if (rem === 2 || rem === 3) {
    const last = B64URL_ALPHABET.indexOf(s[s.length - 1] as string);
    const mask = rem === 2 ? 0x0f : 0x03;
    if ((last & mask) !== 0) throw new Error("non-canonical base64url trailing bits");
  }
  const pad = rem === 0 ? "" : "=".repeat(4 - rem);
  const bin = atob(s.replace(/-/g, "+").replace(/_/g, "/") + pad);
  const out = new Uint8Array(bin.length);
  for (let i = 0; i < bin.length; i++) out[i] = bin.charCodeAt(i);
  return out;
}
