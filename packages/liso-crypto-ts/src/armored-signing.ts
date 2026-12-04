import { encodeTuple, fromBase64Url, requireLength, toBase64Url, utf8 } from "./encoding.js";
import { fail } from "./errors.js";
import {
  MLDSA65_PUBLIC_KEY_BYTES,
  MLDSA65_SECRET_KEY_BYTES,
  MLDSA65_SIGNATURE_BYTES,
  mldsa65Sign,
  mldsa65Verify,
} from "./pq-sign.js";
import { signDetached, verifyDetached } from "./signing.js";

export const ARMORED_SIGNED_MESSAGE_HEADER = "-----BEGIN LISO SIGNED MESSAGE-----";
export const ARMORED_SIGNATURE_BEGIN = "-----BEGIN LISO SIGNATURE-----";
export const ARMORED_SIGNATURE_END = "-----END LISO SIGNATURE-----";

export interface SignArmoredV2Options {
  signer: string;
  /** 32-byte Ed25519 public key or its unpadded base64url encoding. Defaults to secretKey[32..64]. */
  publicKey?: Uint8Array | string;
  /** 1952-byte ML-DSA-65 public key or its unpadded base64url encoding. */
  pqPublicKey: Uint8Array | string;
  /** Test vectors only: deterministic ML-DSA-65 signing. */
  deterministic?: boolean;
}

export interface VerifyArmoredOptions {
  /** Expected signer Ed25519 public key (32 bytes or unpadded base64url). */
  expectedPublicKey?: string | Uint8Array;
  /** Expected signer ML-DSA-65 public key (1952 bytes or unpadded base64url). */
  expectedPqPublicKey?: string | Uint8Array;
}

export interface VerifiedArmoredMessage {
  message: string;
  signer: string;
  publicKey: string;
  pqPublicKey: string;
  quantumSafe: true;
}

function armoredV2SigningInput(message: string, edPub: Uint8Array, pqPub: Uint8Array): Uint8Array {
  return encodeTuple(["liso/v3/armored-sig", utf8(message), edPub, pqPub]);
}

/**
 * Signs [message] with BOTH Ed25519 (64B) and ML-DSA-65 (4032B) identity secret keys and returns
 * a quantum-safe armored `LISO SIGNED MESSAGE` v2 block (SPEC §17.1).
 */
export function signArmoredTextV2(
  message: string,
  secretKey: Uint8Array,
  pqSecretKey: Uint8Array,
  opts: SignArmoredV2Options,
): string {
  requireLength(secretKey, 64, "secretKey");
  requireLength(pqSecretKey, MLDSA65_SECRET_KEY_BYTES, "pqSecretKey");

  let edPubBytes: Uint8Array;
  let pubB64Url: string;
  if (opts.publicKey === undefined) {
    edPubBytes = secretKey.subarray(32, 64);
    pubB64Url = toBase64Url(edPubBytes);
  } else if (typeof opts.publicKey === "string") {
    edPubBytes = fromBase64Url(opts.publicKey);
    requireLength(edPubBytes, 32, "publicKey");
    pubB64Url = opts.publicKey;
  } else {
    requireLength(opts.publicKey, 32, "publicKey");
    edPubBytes = opts.publicKey;
    pubB64Url = toBase64Url(edPubBytes);
  }

  let pqPubBytes: Uint8Array;
  let pqPubB64Url: string;
  if (typeof opts.pqPublicKey === "string") {
    pqPubBytes = fromBase64Url(opts.pqPublicKey);
    requireLength(pqPubBytes, MLDSA65_PUBLIC_KEY_BYTES, "pqPublicKey");
    pqPubB64Url = opts.pqPublicKey;
  } else {
    requireLength(opts.pqPublicKey, MLDSA65_PUBLIC_KEY_BYTES, "pqPublicKey");
    pqPubBytes = opts.pqPublicKey;
    pqPubB64Url = toBase64Url(pqPubBytes);
  }

  const input = armoredV2SigningInput(message, edPubBytes, pqPubBytes);
  const sig = signDetached(input, secretKey);
  const pqSig = mldsa65Sign(input, pqSecretKey, opts.deterministic ? { deterministic: true } : {});
  if (!verifyDetached(sig, input, edPubBytes) || !mldsa65Verify(pqSig, input, pqPubBytes)) {
    fail("invalid_argument", "publicKey / pqPublicKey do not match the secret keys");
  }

  const meta = JSON.stringify({
    v: 2,
    alg: "ed25519+ml-dsa-65",
    signer: opts.signer,
    pubkey: pubB64Url,
    pq_pubkey: pqPubB64Url,
    sig: toBase64Url(sig),
    pq_sig: toBase64Url(pqSig),
  });
  return `${ARMORED_SIGNED_MESSAGE_HEADER}\n${message}\n${ARMORED_SIGNATURE_BEGIN}\n${meta}\n${ARMORED_SIGNATURE_END}\n`;
}

/**
 * Verifies an armored `LISO SIGNED MESSAGE` v2 block (SPEC §17.1). Rejects v1 as `unsupported`.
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
  const signer = typeof meta.signer === "string" ? meta.signer : "";

  if (meta.v !== 2 || meta.alg !== "ed25519+ml-dsa-65") {
    return fail("unsupported", "unsupported signature algorithm");
  }

  const pubStr = meta.pubkey;
  const pqPubStr = meta.pq_pubkey;
  const sigStr = meta.sig;
  const pqSigStr = meta.pq_sig;
  if (
    typeof pubStr !== "string" ||
    typeof pqPubStr !== "string" ||
    typeof sigStr !== "string" ||
    typeof pqSigStr !== "string"
  ) {
    fail("malformed", "missing hybrid signature fields");
  }
  const pub = fromBase64Url(pubStr);
  const pqPub = fromBase64Url(pqPubStr);
  const sig = fromBase64Url(sigStr);
  const pqSig = fromBase64Url(pqSigStr);
  if (
    pub.length !== 32 ||
    pqPub.length !== MLDSA65_PUBLIC_KEY_BYTES ||
    sig.length !== 64 ||
    pqSig.length !== MLDSA65_SIGNATURE_BYTES
  ) {
    fail("malformed", "malformed hybrid signature encoding");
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
  if (opts.expectedPqPublicKey !== undefined) {
    const expectedPq =
      typeof opts.expectedPqPublicKey === "string"
        ? opts.expectedPqPublicKey.trim()
        : toBase64Url(opts.expectedPqPublicKey);
    if (pqPubStr !== expectedPq) {
      fail("auth_failed", "signer post-quantum public key does not match expected key");
    }
  }
  const input = armoredV2SigningInput(message, pub, pqPub);
  const edOk = verifyDetached(sig, input, pub);
  const pqOk = mldsa65Verify(pqSig, input, pqPub);
  if (!edOk || !pqOk) {
    fail("auth_failed", "invalid hybrid Ed25519+ML-DSA-65 signature");
  }
  return { message, signer, publicKey: pubStr, pqPublicKey: pqPubStr, quantumSafe: true };
}
