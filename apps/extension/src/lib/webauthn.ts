// SPDX-License-Identifier: AGPL-3.0-only
/**
 * WebAuthn Passkey Provider (ES256 / ECDSA P-256) using WebCrypto.
 *
 * Implements minimal deterministic CBOR encoding for COSE EC2 P-256 keys and WebAuthn
 * attestation objects, IEEE P1363 <-> ASN.1 DER ECDSA signature conversion, credential
 * creation (`createPasskeyCredential`), and assertion signing (`signPasskeyAssertion`).
 */
import type { PasskeyValue } from "@liso/contracts";

/** Liso Software Authenticator AAGUID (16 bytes). */
export const LISO_AAGUID = new Uint8Array([
  0x6c, 0x69, 0x73, 0x6f, 0x2d, 0x70, 0x61, 0x73, 0x73, 0x6b, 0x65, 0x79, 0x2d, 0x76, 0x32, 0x00,
]);

/** COSE algorithm identifier for ECDSA w/ SHA-256 (P-256). */
export const COSE_ALG_ES256 = -7;

/** AuthData flags: UP (0x01) | UV (0x04) | BE (0x08) | BS (0x10) | AT (0x40). */
const FLAGS_CREATE = 0x5d;

/** AuthData flags: UP (0x01) | UV (0x04) | BE (0x08) | BS (0x10). */
const FLAGS_GET = 0x1d;

// --------------------------------------------------------------------------- base64url helpers

export function toBase64Url(bytes: Uint8Array): string {
  let bin = "";
  for (let i = 0; i < bytes.length; i++) {
    bin += String.fromCharCode(bytes[i] as number);
  }
  return btoa(bin).replaceAll("+", "-").replaceAll("/", "_").replace(/=+$/, "");
}

export function fromBase64Url(text: string): Uint8Array<ArrayBuffer> {
  if (!/^[A-Za-z0-9_-]*$/.test(text)) {
    throw new Error("invalid_base64url");
  }
  const padded = text + "=".repeat((4 - (text.length % 4)) % 4);
  const bin = atob(padded.replaceAll("-", "+").replaceAll("_", "/"));
  const out = new Uint8Array(new ArrayBuffer(bin.length));
  for (let i = 0; i < bin.length; i++) {
    out[i] = bin.charCodeAt(i);
  }
  return out;
}

function concatBytes(...parts: Uint8Array[]): Uint8Array<ArrayBuffer> {
  let total = 0;
  for (const p of parts) total += p.length;
  const out = new Uint8Array(new ArrayBuffer(total));
  let offset = 0;
  for (const p of parts) {
    out.set(p, offset);
    offset += p.length;
  }
  return out;
}

async function sha256(data: Uint8Array): Promise<Uint8Array<ArrayBuffer>> {
  const copy = new Uint8Array(new ArrayBuffer(data.length));
  copy.set(data);
  const digest = await crypto.subtle.digest("SHA-256", copy);
  return new Uint8Array(digest);
}

// --------------------------------------------------------------------------- deterministic CBOR

function encodeCborHead(majorType: number, value: number): Uint8Array {
  const mt = (majorType & 0x07) << 5;
  if (value < 24) {
    return new Uint8Array([mt | value]);
  }
  if (value <= 0xff) {
    return new Uint8Array([mt | 24, value]);
  }
  if (value <= 0xffff) {
    return new Uint8Array([mt | 25, (value >>> 8) & 0xff, value & 0xff]);
  }
  if (value <= 0xffffffff) {
    return new Uint8Array([
      mt | 26,
      (value >>> 24) & 0xff,
      (value >>> 16) & 0xff,
      (value >>> 8) & 0xff,
      value & 0xff,
    ]);
  }
  throw new Error("cbor_int_overflow");
}

function compareBytes(a: Uint8Array, b: Uint8Array): number {
  if (a.length !== b.length) return a.length - b.length;
  for (let i = 0; i < a.length; i++) {
    const diff = (a[i] as number) - (b[i] as number);
    if (diff !== 0) return diff;
  }
  return 0;
}

export type CborValue =
  | number
  | string
  | Uint8Array
  | CborValue[]
  | Map<number | string, CborValue>
  | { [key: string]: CborValue };

/** Minimal deterministic CBOR encoder (CTAP2 / RFC 8949 canonical key ordering). */
export function cborEncode(value: CborValue): Uint8Array<ArrayBuffer> {
  if (typeof value === "number") {
    if (!Number.isInteger(value)) throw new Error("cbor_non_integer");
    if (value >= 0) return concatBytes(encodeCborHead(0, value));
    return concatBytes(encodeCborHead(1, -1 - value));
  }
  if (value instanceof Uint8Array) {
    return concatBytes(encodeCborHead(2, value.length), value);
  }
  if (typeof value === "string") {
    const utf8 = new TextEncoder().encode(value);
    return concatBytes(encodeCborHead(3, utf8.length), utf8);
  }
  if (Array.isArray(value)) {
    const parts: Uint8Array[] = [encodeCborHead(4, value.length)];
    for (const item of value) parts.push(cborEncode(item));
    return concatBytes(...parts);
  }
  const entries: [Uint8Array, Uint8Array][] = [];
  if (value instanceof Map) {
    for (const [k, v] of value.entries()) {
      entries.push([cborEncode(k), cborEncode(v)]);
    }
  } else if (value && typeof value === "object") {
    for (const [k, v] of Object.entries(value)) {
      entries.push([cborEncode(k), cborEncode(v)]);
    }
  } else {
    throw new Error("cbor_unsupported_type");
  }
  entries.sort((a, b) => compareBytes(a[0], b[0]));
  const parts: Uint8Array[] = [encodeCborHead(5, entries.length)];
  for (const [ek, ev] of entries) {
    parts.push(ek, ev);
  }
  return concatBytes(...parts);
}

/** Encodes a COSE EC2 P-256 public key (`kty=2, alg=-7, crv=1, x, y`). */
export function encodeCoseEc2PublicKey(x: Uint8Array, y: Uint8Array): Uint8Array<ArrayBuffer> {
  if (x.length !== 32 || y.length !== 32) {
    throw new Error("invalid_p256_coordinates");
  }
  const coseKey = new Map<number, CborValue>([
    [1, 2], // kty: EC2
    [3, COSE_ALG_ES256], // alg: ES256 (-7)
    [-1, 1], // crv: P-256
    [-2, x], // x coordinate (32 bytes)
    [-3, y], // y coordinate (32 bytes)
  ]);
  return cborEncode(coseKey);
}

/** Encodes a WebAuthn `none` attestationObject: `{ fmt: "none", attStmt: {}, authData }`. */
export function encodeAttestationObject(authData: Uint8Array): Uint8Array<ArrayBuffer> {
  return cborEncode({
    fmt: "none",
    attStmt: {},
    authData,
  });
}

// --------------------------------------------------------------------------- ECDSA DER conversion

function encodeDerInteger(raw: Uint8Array): Uint8Array {
  let start = 0;
  while (start < raw.length - 1 && raw[start] === 0) {
    start++;
  }
  const trimmed = raw.subarray(start);
  const needsZero = ((trimmed[0] as number) & 0x80) !== 0;
  const len = trimmed.length + (needsZero ? 1 : 0);
  const out = new Uint8Array(2 + len);
  out[0] = 0x02;
  out[1] = len;
  if (needsZero) {
    out[2] = 0x00;
    out.set(trimmed, 3);
  } else {
    out.set(trimmed, 2);
  }
  return out;
}

/** Converts a 64-byte IEEE P1363 ECDSA P-256 signature (`r || s`) to ASN.1 DER. */
export function p1363ToDer(sig: Uint8Array): Uint8Array<ArrayBuffer> {
  if (sig.length !== 64) {
    throw new Error("invalid_p1363_signature");
  }
  const r = encodeDerInteger(sig.subarray(0, 32));
  const s = encodeDerInteger(sig.subarray(32, 64));
  const seqLen = r.length + s.length;
  const out = new Uint8Array(new ArrayBuffer(2 + seqLen));
  out[0] = 0x30;
  out[1] = seqLen;
  out.set(r, 2);
  out.set(s, 2 + r.length);
  return out;
}

/** Converts an ASN.1 DER ECDSA P-256 signature back to 64-byte IEEE P1363 (`r || s`). */
export function derToP1363(der: Uint8Array): Uint8Array<ArrayBuffer> {
  if (der.length < 8 || der[0] !== 0x30) {
    throw new Error("invalid_der_signature");
  }
  const seqLen = der[1] as number;
  if (seqLen + 2 !== der.length) {
    throw new Error("invalid_der_length");
  }
  let offset = 2;
  const readInt = (): Uint8Array => {
    if (der[offset] !== 0x02) throw new Error("invalid_der_integer");
    const len = der[offset + 1] as number;
    offset += 2;
    if (offset + len > der.length) throw new Error("invalid_der_bounds");
    let slice = der.subarray(offset, offset + len);
    offset += len;
    if (slice.length > 32 && slice[0] === 0x00) {
      slice = slice.subarray(slice.length - 32);
    }
    if (slice.length > 32) throw new Error("invalid_der_int_size");
    const padded = new Uint8Array(32);
    padded.set(slice, 32 - slice.length);
    return padded;
  };
  const r = readInt();
  const s = readInt();
  if (offset !== der.length) throw new Error("invalid_der_trailing");
  return concatBytes(r, s);
}

// --------------------------------------------------------------------------- rpId validation

export function normalizeRpId(rpId: string): string {
  return rpId.trim().toLowerCase().replace(/\.+$/, "");
}

/**
 * Exact RP ID equality check per WebAuthn §6.3.3.
 * A credential bound to `passkeyRpId` may ONLY be used when `rpId` matches it exactly.
 */
export function rpIdMatches(rpId: string, passkeyRpId: string): boolean {
  const req = normalizeRpId(rpId);
  const stored = normalizeRpId(passkeyRpId);
  if (!req || !stored) return false;
  return req === stored;
}

/**
 * Validates that a page origin is allowed to claim `rpId` using the Public Suffix List (PSL).
 *
 * - Rejects IP hosts (`127.0.0.1`, `[::1]`, etc.) so `127.0.0.1` can never claim `rpId: "1"`.
 * - Requires `https` (or `http` only for exact `localhost`).
 * - Allows `rpId` ONLY if `rpId === page.host` OR (`page.site !== null` and `rpId` is `page.site`
 *   or a subdomain of `page.site` that is a suffix of `page.host`). Public suffixes like `com`,
 *   `co.uk`, and `github.io` are rejected.
 */
export function isRpIdValidForPage(
  page: { host: string; site: string | null; isIp: boolean; scheme: "https" | "http" },
  rpId: string,
): boolean {
  if (page.isIp) return false;
  const host = normalizeRpId(page.host);
  const rp = normalizeRpId(rpId);
  if (!host || !rp) return false;
  if (page.scheme !== "https" && !(page.scheme === "http" && host === "localhost")) return false;
  if (rp === host) return true;
  if (!page.site) return false;
  const site = normalizeRpId(page.site);
  if (!site) return false;
  return rp === site || (host.endsWith(`.${rp}`) && rp.endsWith(`.${site}`));
}

// --------------------------------------------------------------------------- Create & Sign

export interface CreatePasskeyInput {
  rpId: string;
  rpName?: string;
  /** base64url encoded user handle. */
  userId: string;
  userName: string;
  userDisplayName?: string;
  /** base64url encoded challenge. */
  challenge: string;
  origin: string;
  discoverable?: boolean;
  now?: number;
}

export interface RegistrationCredentialJSON {
  id: string;
  rawId: string;
  type: "public-key";
  authenticatorAttachment: "platform";
  response: {
    clientDataJSON: string;
    attestationObject: string;
    authenticatorData: string;
    publicKey: string;
    publicKeyAlgorithm: -7;
    transports: string[];
  };
  clientExtensionResults: Record<string, unknown>;
}

export interface CreatePasskeyResult {
  credential: RegistrationCredentialJSON;
  passkey: PasskeyValue;
}

export async function createPasskeyCredential(
  input: CreatePasskeyInput,
): Promise<CreatePasskeyResult> {
  const rpId = normalizeRpId(input.rpId);
  if (!rpId) throw new Error("invalid_rp_id");

  const keyPair = await crypto.subtle.generateKey({ name: "ECDSA", namedCurve: "P-256" }, true, [
    "sign",
    "verify",
  ]);

  const [pkcs8Buf, spkiBuf, jwkPub] = await Promise.all([
    crypto.subtle.exportKey("pkcs8", keyPair.privateKey),
    crypto.subtle.exportKey("spki", keyPair.publicKey),
    crypto.subtle.exportKey("jwk", keyPair.publicKey),
  ]);

  if (!jwkPub.x || !jwkPub.y) {
    throw new Error("invalid_jwk_public_key");
  }
  const x = fromBase64Url(jwkPub.x);
  const y = fromBase64Url(jwkPub.y);
  const cosePubKey = encodeCoseEc2PublicKey(x, y);

  const credIdBytes = crypto.getRandomValues(new Uint8Array(new ArrayBuffer(32)));
  const credIdB64 = toBase64Url(credIdBytes);

  const rpIdHash = await sha256(new TextEncoder().encode(rpId));
  const flagsAndCount = new Uint8Array([FLAGS_CREATE, 0, 0, 0, 0]);
  const credIdLen = new Uint8Array([(credIdBytes.length >>> 8) & 0xff, credIdBytes.length & 0xff]);

  const authData = concatBytes(
    rpIdHash,
    flagsAndCount,
    LISO_AAGUID,
    credIdLen,
    credIdBytes,
    cosePubKey,
  );
  const attestationObject = encodeAttestationObject(authData);

  const clientDataObj = {
    type: "webauthn.create",
    challenge: input.challenge,
    origin: input.origin,
    crossOrigin: false,
  };
  const clientDataBytes = new TextEncoder().encode(JSON.stringify(clientDataObj));

  const passkey: PasskeyValue = {
    credential_id: credIdB64,
    rp_id: rpId,
    ...(input.rpName ? { rp_name: input.rpName } : {}),
    user_handle: input.userId,
    user_name: input.userName,
    ...(input.userDisplayName ? { user_display_name: input.userDisplayName } : {}),
    private_key: toBase64Url(new Uint8Array(pkcs8Buf)),
    algorithm: COSE_ALG_ES256,
    sign_count: 0,
    discoverable: input.discoverable ?? true,
    created_at: input.now ?? Date.now(),
  };

  const credential: RegistrationCredentialJSON = {
    id: credIdB64,
    rawId: credIdB64,
    type: "public-key",
    authenticatorAttachment: "platform",
    response: {
      clientDataJSON: toBase64Url(clientDataBytes),
      attestationObject: toBase64Url(attestationObject),
      authenticatorData: toBase64Url(authData),
      publicKey: toBase64Url(new Uint8Array(spkiBuf)),
      publicKeyAlgorithm: COSE_ALG_ES256,
      transports: ["internal", "hybrid"],
    },
    clientExtensionResults: {},
  };

  return { credential, passkey };
}

export interface SignAssertionInput {
  passkey: PasskeyValue;
  /** base64url encoded challenge. */
  challenge: string;
  origin: string;
  rpId: string;
}

export interface AssertionCredentialJSON {
  id: string;
  rawId: string;
  type: "public-key";
  authenticatorAttachment: "platform";
  response: {
    clientDataJSON: string;
    authenticatorData: string;
    signature: string;
    userHandle: string | null;
  };
  clientExtensionResults: Record<string, unknown>;
}

export interface SignAssertionResult {
  credential: AssertionCredentialJSON;
  nextSignCount: number;
}

export async function signPasskeyAssertion(
  input: SignAssertionInput,
): Promise<SignAssertionResult> {
  const rpId = normalizeRpId(input.rpId);
  if (!rpIdMatches(rpId, input.passkey.rp_id)) {
    throw new Error("rp_id_mismatch");
  }
  if (input.passkey.algorithm !== COSE_ALG_ES256) {
    throw new Error("unsupported_algorithm");
  }

  // Synced passkeys (BE=1, BS=1) keep signCount = 0 per FIDO/WebAuthn guidance to avoid
  // cross-platform clone-detection lockouts and allow sign-in from read-only shared vaults.
  const nextSignCount = 0;
  const rpIdHash = await sha256(new TextEncoder().encode(rpId));
  const flagsAndCount = new Uint8Array([FLAGS_GET, 0, 0, 0, 0]);
  const authData = concatBytes(rpIdHash, flagsAndCount);

  const clientDataObj = {
    type: "webauthn.get",
    challenge: input.challenge,
    origin: input.origin,
    crossOrigin: false,
  };
  const clientDataBytes = new TextEncoder().encode(JSON.stringify(clientDataObj));
  const clientDataHash = await sha256(clientDataBytes);
  const signedPayload = concatBytes(authData, clientDataHash);

  const pkcs8Bytes = fromBase64Url(input.passkey.private_key);
  let privateKey: CryptoKey;
  try {
    privateKey = await crypto.subtle.importKey(
      "pkcs8",
      pkcs8Bytes,
      { name: "ECDSA", namedCurve: "P-256" },
      false,
      ["sign"],
    );
  } finally {
    pkcs8Bytes.fill(0);
  }

  const rawSigBuf = await crypto.subtle.sign(
    { name: "ECDSA", hash: "SHA-256" },
    privateKey,
    signedPayload,
  );
  const derSig = p1363ToDer(new Uint8Array(rawSigBuf));

  const credential: AssertionCredentialJSON = {
    id: input.passkey.credential_id,
    rawId: input.passkey.credential_id,
    type: "public-key",
    authenticatorAttachment: "platform",
    response: {
      clientDataJSON: toBase64Url(clientDataBytes),
      authenticatorData: toBase64Url(authData),
      signature: toBase64Url(derSig),
      userHandle: input.passkey.user_handle || null,
    },
    clientExtensionResults: {},
  };

  return { credential, nextSignCount };
}
