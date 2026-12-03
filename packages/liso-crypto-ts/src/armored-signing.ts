import { fromBase64Url, requireLength, toBase64Url, utf8 } from "./encoding.js";
import { fail } from "./errors.js";
import { signDetached, verifyDetached } from "./signing.js";

export const ARMORED_SIGNED_MESSAGE_HEADER = "-----BEGIN LISO SIGNED MESSAGE-----";
export const ARMORED_SIGNATURE_BEGIN = "-----BEGIN LISO SIGNATURE-----";
export const ARMORED_SIGNATURE_END = "-----END LISO SIGNATURE-----";

export interface SignArmoredOptions {
  signer: string;
  /** 32-byte Ed25519 public key or its unpadded base64url encoding. Defaults to secretKey[32..64]. */
  publicKey?: Uint8Array | string;
}

export interface VerifyArmoredOptions {
  /** Expected signer Ed25519 public key (32 bytes or unpadded base64url). */
  expectedPublicKey?: string | Uint8Array;
}

export interface VerifiedArmoredMessage {
  message: string;
  signer: string;
  publicKey: string;
}

/**
 * Signs [message] with an Ed25519 identity secret key (64 bytes) and returns a portable
 * armored `LISO SIGNED MESSAGE` block (SPEC §17).
 */
export function signArmoredText(
  message: string,
  secretKey: Uint8Array,
  opts: SignArmoredOptions,
): string {
  requireLength(secretKey, 64, "secretKey");

  let pubB64Url: string;
  if (opts.publicKey === undefined) {
    pubB64Url = toBase64Url(secretKey.subarray(32, 64));
  } else if (typeof opts.publicKey === "string") {
    const decoded = fromBase64Url(opts.publicKey);
    requireLength(decoded, 32, "publicKey");
    pubB64Url = opts.publicKey;
  } else {
    requireLength(opts.publicKey, 32, "publicKey");
    pubB64Url = toBase64Url(opts.publicKey);
  }

  const msgBytes = utf8(message);
  const sig = signDetached(msgBytes, secretKey);
  const meta = JSON.stringify({
    v: 1,
    alg: "ed25519",
    signer: opts.signer,
    pubkey: pubB64Url,
    sig: toBase64Url(sig),
  });
  return `${ARMORED_SIGNED_MESSAGE_HEADER}\n${message}\n${ARMORED_SIGNATURE_BEGIN}\n${meta}\n${ARMORED_SIGNATURE_END}\n`;
}

/**
 * Verifies an armored `LISO SIGNED MESSAGE` block (SPEC §17).
 * Normalizes CRLF to LF before parsing and uses the last `-----BEGIN LISO SIGNATURE-----` marker
 * so messages containing quoted markers verify cleanly.
 */
export function verifyArmoredText(
  armored: string,
  opts: VerifyArmoredOptions = {},
): VerifiedArmoredMessage {
  const normalized = armored.replaceAll("\r\n", "\n");
  const hIdx = normalized.indexOf(`${ARMORED_SIGNED_MESSAGE_HEADER}\n`);
  const sIdx = normalized.lastIndexOf(`\n${ARMORED_SIGNATURE_BEGIN}\n`);
  const eIdx = sIdx >= 0 ? normalized.indexOf(`\n${ARMORED_SIGNATURE_END}`, sIdx + 1) : -1;
  if (hIdx < 0 || sIdx < 0 || eIdx < 0 || sIdx <= hIdx || eIdx <= sIdx) {
    fail("malformed", "malformed Liso signed message");
  }

  const message = normalized.slice(hIdx + ARMORED_SIGNED_MESSAGE_HEADER.length + 1, sIdx);
  const metaRaw = normalized.slice(sIdx + ARMORED_SIGNATURE_BEGIN.length + 2, eIdx).trim();

  let parsedMeta: unknown;
  try {
    parsedMeta = JSON.parse(metaRaw);
  } catch {
    fail("malformed", "malformed signature metadata");
  }
  if (typeof parsedMeta !== "object" || parsedMeta === null || Array.isArray(parsedMeta)) {
    fail("malformed", "malformed signature metadata");
  }
  const meta = parsedMeta as Record<string, unknown>;

  if (meta.v !== 1 || meta.alg !== "ed25519") {
    fail("unsupported", "unsupported signature algorithm");
  }

  const pubStr = meta.pubkey;
  const sigStr = meta.sig;
  const signer = typeof meta.signer === "string" ? meta.signer : "";
  if (typeof pubStr !== "string" || typeof sigStr !== "string") {
    fail("malformed", "missing signature fields");
  }

  if (opts.expectedPublicKey !== undefined) {
    const expected =
      typeof opts.expectedPublicKey === "string"
        ? opts.expectedPublicKey.trim()
        : toBase64Url(opts.expectedPublicKey);
    if (pubStr !== expected) {
      fail("auth_failed", "signer public key does not match expected key");
    }
  }

  const pub = fromBase64Url(pubStr);
  const sig = fromBase64Url(sigStr);
  if (pub.length !== 32 || sig.length !== 64) {
    fail("malformed", "malformed signature encoding");
  }

  const ok = verifyDetached(sig, utf8(message), pub);
  if (!ok) {
    fail("auth_failed", "invalid Ed25519 signature");
  }

  return { message, signer, publicKey: pubStr };
}
