// SPDX-License-Identifier: AGPL-3.0-only
/**
 * The WebAuthn ceremonies for "Unlock with Passkey" (SPEC §4.6). Runs only in an extension page
 * opened in a tab (options, passkey.html): the popup closes when the OS prompt takes focus, and
 * the background worker has no `navigator.credentials`. Challenges are random and verified by
 * nobody: this is local key derivation through the PRF extension, not server authentication.
 * The page gets the PRF output, sends it to the background once and wipes its copy; the AMK never
 * reaches a page.
 */
import type { EnrollBeginData, PasskeyAttachment, UnlockBeginData } from "../lib/passkeys.ts";

/** The parts of `navigator.credentials` used here (injectable for tests). */
export interface CredentialsLike {
  create(options: unknown): Promise<unknown>;
  get(options: unknown): Promise<unknown>;
}

interface PrfValues {
  first?: BufferSource;
}
interface PrfOutputs {
  enabled?: boolean;
  results?: PrfValues;
}
interface PublicKeyCredentialLike {
  rawId: ArrayBuffer;
  authenticatorAttachment?: string | null;
  response?: { getTransports?: () => string[] };
  getClientExtensionResults(): { prf?: PrfOutputs };
}

/** Error codes shown as `error_<code>` in the UI. */
export class PasskeyError extends Error {
  constructor(readonly code: string) {
    super(code);
    this.name = "PasskeyError";
  }
}

const TIMEOUT_MS = 120_000;

/** base64url without padding (kept local so pages do not pull in the sync library). */
export function b64(bytes: Uint8Array): string {
  let bin = "";
  for (const b of bytes) bin += String.fromCharCode(b);
  return btoa(bin).replaceAll("+", "-").replaceAll("/", "_").replace(/=+$/, "");
}

export function unb64(text: string): Uint8Array {
  if (!/^[A-Za-z0-9_-]*$/.test(text)) throw new PasskeyError("bad_request");
  const bin = atob(text.replaceAll("-", "+").replaceAll("_", "/"));
  const out = new Uint8Array(bin.length);
  for (let i = 0; i < bin.length; i++) out[i] = bin.charCodeAt(i);
  return out;
}

/** A fresh copy on its own ArrayBuffer (what WebAuthn accepts as a BufferSource). */
function buf(bytes: Uint8Array): Uint8Array<ArrayBuffer> {
  const out = new Uint8Array(new ArrayBuffer(bytes.length));
  out.set(bytes);
  return out;
}

function random32(): Uint8Array<ArrayBuffer> {
  return crypto.getRandomValues(new Uint8Array(new ArrayBuffer(32)));
}

function toBytes(src: BufferSource | undefined): Uint8Array | null {
  if (!src) return null;
  if (src instanceof ArrayBuffer) return new Uint8Array(src.slice(0));
  if (ArrayBuffer.isView(src))
    return new Uint8Array(src.buffer.slice(src.byteOffset, src.byteOffset + src.byteLength));
  return null;
}

function asCredential(c: unknown): PublicKeyCredentialLike {
  const cred = c as PublicKeyCredentialLike | null;
  if (!cred || !(cred.rawId instanceof ArrayBuffer) || !cred.getClientExtensionResults)
    throw new PasskeyError("passkey_cancelled");
  return cred;
}

/** Maps a DOMException from WebAuthn to a UI error code. */
export function mapWebAuthnError(err: unknown): PasskeyError {
  if (err instanceof PasskeyError) return err;
  const name = (err as { name?: string })?.name;
  switch (name) {
    case "InvalidStateError":
      return new PasskeyError("passkey_exists");
    // The browser refused the rp id for this extension (Chrome < 122, Firefox < 150), or no
    // authenticator can do what was asked.
    case "SecurityError":
    case "NotSupportedError":
      return new PasskeyError("passkey_unsupported");
    default:
      // NotAllowedError: cancelled, timed out, or the page lost focus.
      return new PasskeyError("passkey_cancelled");
  }
}

/** A 32-byte PRF output from a credential, or null. Wipes nothing it does not own. */
function prfFirst(cred: PublicKeyCredentialLike): Uint8Array | null {
  const out = toBytes(cred.getClientExtensionResults().prf?.results?.first);
  if (out && out.length !== 32) {
    out.fill(0);
    return null;
  }
  return out;
}

/**
 * Feature detection (never the browser name): WebAuthn present, and the PRF extension either
 * reported by `getClientCapabilities()` (Chrome 133+, Firefox 135+) or, where that call is
 * missing, a user-verifying platform authenticator. Whether the browser lets an extension use the
 * server host as rp id cannot be detected up front; `create` then fails with `SecurityError`,
 * shown as `passkey_unsupported`.
 */
export async function passkeySupported(
  g: { PublicKeyCredential?: unknown; navigator?: { credentials?: unknown } } = globalThis as never,
): Promise<boolean> {
  const pkc = g.PublicKeyCredential as
    | {
        getClientCapabilities?: () => Promise<Record<string, boolean | undefined>>;
        isUserVerifyingPlatformAuthenticatorAvailable?: () => Promise<boolean>;
      }
    | undefined;
  if (!pkc || !g.navigator?.credentials) return false;
  try {
    if (typeof pkc.getClientCapabilities === "function") {
      const caps = await pkc.getClientCapabilities();
      const prf = caps["extension:prf"];
      if (prf !== undefined) return prf === true;
    }
    if (typeof pkc.isUserVerifyingPlatformAuthenticatorAvailable === "function")
      return await pkc.isUserVerifyingPlatformAuthenticatorAvailable();
  } catch {
    return false;
  }
  return false;
}

export interface CreatedPasskey {
  credentialId: Uint8Array;
  /** Caller sends it to the background once, then wipes it. */
  prfOutput: Uint8Array;
  attachment: PasskeyAttachment;
}

/**
 * Creates a credential with PRF. Uses `prf.results.first` from `create()` when the platform
 * returns it; otherwise, if `prf.enabled`, runs one `get()` for that credential with the same
 * salt. No 32-byte output → `passkey_no_prf` (nothing is stored).
 */
export async function createPasskey(
  creds: CredentialsLike,
  begin: EnrollBeginData,
): Promise<CreatedPasskey> {
  const salt = buf(unb64(begin.prfSalt));
  let cred: PublicKeyCredentialLike;
  try {
    cred = asCredential(
      await creds.create({
        publicKey: {
          rp: { id: begin.rpId, name: "Liso" },
          user: { id: buf(unb64(begin.userId)), name: begin.userName, displayName: "Liso" },
          challenge: random32(),
          pubKeyCredParams: [
            { type: "public-key", alg: -7 },
            { type: "public-key", alg: -257 },
          ],
          authenticatorSelection: { userVerification: "required", residentKey: "preferred" },
          attestation: "none",
          timeout: TIMEOUT_MS,
          excludeCredentials: begin.excludeCredentials.map((id) => ({
            type: "public-key",
            id: buf(unb64(id)),
          })),
          extensions: { prf: { eval: { first: salt } } },
        },
      }),
    );
  } catch (err) {
    throw mapWebAuthnError(err);
  }
  const credentialId = new Uint8Array(cred.rawId.slice(0));
  const att = cred.authenticatorAttachment;
  const attachment: PasskeyAttachment = att === "platform" || att === "cross-platform" ? att : null;
  let prf = prfFirst(cred);
  if (!prf && cred.getClientExtensionResults().prf?.enabled === true) {
    const transports = cred.response?.getTransports?.() ?? [];
    let got: PublicKeyCredentialLike;
    try {
      got = asCredential(
        await creds.get({
          publicKey: {
            rpId: begin.rpId,
            challenge: random32(),
            userVerification: "required",
            timeout: TIMEOUT_MS,
            allowCredentials: [
              {
                type: "public-key",
                id: buf(credentialId),
                ...(transports.length ? { transports } : {}),
              },
            ],
            extensions: { prf: { eval: { first: salt } } },
          },
        }),
      );
    } catch (err) {
      throw mapWebAuthnError(err);
    }
    if (b64(new Uint8Array(got.rawId)) === b64(credentialId)) prf = prfFirst(got);
  }
  if (!prf) throw new PasskeyError("passkey_no_prf");
  return { credentialId, prfOutput: prf, attachment };
}

export interface AssertedPasskey {
  /** base64url raw id of the credential the user picked. */
  credentialId: string;
  /** Caller sends it to the background once, then wipes it. */
  prfOutput: Uint8Array;
}

/**
 * One `get()` over every enrolled credential, each with its own salt (`evalByCredential`, keyed
 * by base64url credential id; a single credential uses `eval`).
 */
export async function assertPasskey(
  creds: CredentialsLike,
  begin: UnlockBeginData,
): Promise<AssertedPasskey> {
  if (begin.credentials.length === 0) throw new PasskeyError("passkey_none");
  const prf =
    begin.credentials.length === 1
      ? { eval: { first: buf(unb64((begin.credentials[0] as { prfSalt: string }).prfSalt)) } }
      : {
          evalByCredential: Object.fromEntries(
            begin.credentials.map((c) => [c.id, { first: buf(unb64(c.prfSalt)) }]),
          ),
        };
  let cred: PublicKeyCredentialLike;
  try {
    cred = asCredential(
      await creds.get({
        publicKey: {
          rpId: begin.rpId,
          challenge: random32(),
          userVerification: "required",
          timeout: TIMEOUT_MS,
          allowCredentials: begin.credentials.map((c) => ({
            type: "public-key",
            id: buf(unb64(c.id)),
          })),
          extensions: { prf },
        },
      }),
    );
  } catch (err) {
    throw mapWebAuthnError(err);
  }
  const credentialId = b64(new Uint8Array(cred.rawId));
  if (!begin.credentials.some((c) => c.id === credentialId))
    throw new PasskeyError("passkey_failed");
  const out = prfFirst(cred);
  if (!out) throw new PasskeyError("passkey_no_prf");
  return { credentialId, prfOutput: out };
}
