import { aeadDecrypt, aeadEncrypt, newNonce } from "./aead.js";
import {
  assertClientKdfParams,
  assertWriterKdfParams,
  decodeKdfParams,
  deriveArgon2idKey,
  encodeKdfParams,
  KDF_PARAMS_LENGTH,
  type KdfParams,
} from "./argon2.js";
import { derivePasskeyKek, deriveWindowsHelloKek } from "./derive.js";
import { concatBytes, encodeTuple, fromUtf8, requireLength, utf8 } from "./encoding.js";
import { fail } from "./errors.js";

export const WRAP_VERSION = 0x01;
export const WRAP_ALG_XCHACHA20POLY1305 = 0x01;

/** Registered slot types (SPEC §4.2). */
export const SLOT_RECOVERY = "recovery";
export const SLOT_PASSWORD = "password";
export const SLOT_BIOMETRIC = "biometric";
export const SLOT_PIN = "pin";
export const SLOT_PASSKEY = "passkey";
export const SLOT_KEYSET = "keyset";
export const SLOT_VAULT_KEY = "vault-key";
export const SLOT_FILE_DEK = "file-dek";

const KID_RE = /^[\x21-\x7e]{1,64}$/;
const SLOT_RE = /^[a-z0-9-]{1,32}$/;

export interface WrappedKeyHeader {
  v: number;
  alg: number;
  kid: string;
  /** Length of the header in bytes (3 + kid length). */
  length: number;
}

export interface WrapKeyInput {
  wrappingKey: Uint8Array;
  key: Uint8Array;
  kid: string;
  slotType: string;
  scopeId: Uint8Array;
  /** Test vectors only; omit to use a random nonce. */
  nonce?: Uint8Array;
}

export interface UnwrapKeyInput {
  wrappingKey: Uint8Array;
  wrapped: Uint8Array;
  slotType: string;
  scopeId: Uint8Array;
}

function encodeHeader(kid: string): Uint8Array {
  if (!KID_RE.test(kid)) fail("invalid_argument", "kid must be 1..64 printable ASCII bytes");
  const k = utf8(kid);
  return concatBytes(Uint8Array.of(WRAP_VERSION, WRAP_ALG_XCHACHA20POLY1305, k.length), k);
}

export function parseWrappedKeyHeader(wrapped: Uint8Array): WrappedKeyHeader {
  if (wrapped.length < 3) fail("malformed", "wrapped key too short");
  const v = wrapped[0] as number;
  const alg = wrapped[1] as number;
  const kidLen = wrapped[2] as number;
  if (v !== WRAP_VERSION) fail("unsupported", "wrap version");
  if (alg !== WRAP_ALG_XCHACHA20POLY1305) fail("unsupported", "wrap algorithm");
  if (kidLen < 1 || kidLen > 64 || wrapped.length < 3 + kidLen) fail("malformed", "kid length");
  const kid = fromUtf8(wrapped.subarray(3, 3 + kidLen));
  if (!KID_RE.test(kid)) fail("malformed", "kid characters");
  return { v, alg, kid, length: 3 + kidLen };
}

function wrapAad(header: Uint8Array, slotType: string, scopeId: Uint8Array): Uint8Array {
  if (!SLOT_RE.test(slotType)) fail("invalid_argument", "slotType");
  requireLength(scopeId, 16, "scopeId");
  return encodeTuple(["liso/v2/key-wrap", header, slotType, scopeId]);
}

/** SPEC §4.1: v ‖ alg ‖ kid_len ‖ kid ‖ nonce(24) ‖ ct ‖ tag. */
export function wrapKey(input: WrapKeyInput): Uint8Array {
  if (input.key.length < 1 || input.key.length > 1024) fail("invalid_argument", "key length");
  const header = encodeHeader(input.kid);
  const nonce = input.nonce ?? newNonce();
  const aad = wrapAad(header, input.slotType, input.scopeId);
  return concatBytes(header, nonce, aeadEncrypt(input.wrappingKey, nonce, input.key, aad));
}

export function unwrapKey(input: UnwrapKeyInput): Uint8Array {
  const h = parseWrappedKeyHeader(input.wrapped);
  const body = input.wrapped.subarray(h.length);
  if (body.length < 24 + 16 + 1) fail("malformed", "wrapped key too short");
  const aad = wrapAad(input.wrapped.subarray(0, h.length), input.slotType, input.scopeId);
  return aeadDecrypt(input.wrappingKey, body.subarray(0, 24), body.subarray(24), aad);
}

// ---------------------------------------------------------------- password slot

export const PASSWORD_SLOT_VERSION = 0x01;

/** SPEC §4.3: v ‖ KdfParams(26) ‖ WrappedKey (slot "password", kid "pkek"). */
export function createPasswordSlot(input: {
  password: string | Uint8Array;
  amk: Uint8Array;
  accountId: Uint8Array;
  params: KdfParams;
  nonce?: Uint8Array;
  /** Test/vector-only escape hatch to bypass the SPEC §3.1 writer floor (m >= 64 MiB, t >= 2). */
  allowWeakForTesting?: boolean;
}): Uint8Array {
  requireLength(input.amk, 32, "amk");
  if (!input.allowWeakForTesting) assertWriterKdfParams(input.params);
  const kek = deriveArgon2idKey(input.password, input.params);
  const wrapInput: WrapKeyInput = {
    wrappingKey: kek,
    key: input.amk,
    kid: "pkek",
    slotType: SLOT_PASSWORD,
    scopeId: input.accountId,
  };
  if (input.nonce) wrapInput.nonce = input.nonce;
  try {
    const wrapped = wrapKey(wrapInput);
    return concatBytes(
      Uint8Array.of(PASSWORD_SLOT_VERSION),
      encodeKdfParams(input.params),
      wrapped,
    );
  } finally {
    kek.fill(0);
  }
}

export function parsePasswordSlot(slot: Uint8Array): { params: KdfParams; wrapped: Uint8Array } {
  if (slot.length < 1 + KDF_PARAMS_LENGTH + 3) fail("malformed", "password slot too short");
  if (slot[0] !== PASSWORD_SLOT_VERSION) fail("unsupported", "password slot version");
  const params = decodeKdfParams(slot.subarray(1, 1 + KDF_PARAMS_LENGTH));
  return { params, wrapped: slot.subarray(1 + KDF_PARAMS_LENGTH) };
}

/** Returns the AMK. A wrong password fails with `auth_failed`. */
export function openPasswordSlot(input: {
  password: string | Uint8Array;
  slot: Uint8Array;
  accountId: Uint8Array;
}): Uint8Array {
  const { params, wrapped } = parsePasswordSlot(input.slot);
  assertClientKdfParams(params);
  const kek = deriveArgon2idKey(input.password, params);
  try {
    return unwrapKey({
      wrappingKey: kek,
      wrapped,
      slotType: SLOT_PASSWORD,
      scopeId: input.accountId,
    });
  } finally {
    kek.fill(0);
  }
}

// ---------------------------------------------------------------- PIN slot

export const PIN_SLOT_VERSION = 0x01;
const PIN_RE = /^[0-9]{4,64}$/;

function requirePin(pin: string): void {
  if (typeof pin !== "string" || !PIN_RE.test(pin)) {
    fail("invalid_argument", "pin must be 4..64 ASCII digits");
  }
}

/**
 * SPEC §4.5: v ‖ KdfParams(26) ‖ WrappedKey (slot "pin", kid "pinkek"). Device-local only:
 * never synced, never sent to a server.
 */
export function createPinSlot(input: {
  pin: string;
  amk: Uint8Array;
  accountId: Uint8Array;
  params: KdfParams;
  nonce?: Uint8Array;
}): Uint8Array {
  requirePin(input.pin);
  requireLength(input.amk, 32, "amk");
  const kek = deriveArgon2idKey(input.pin, input.params);
  const wrapInput: WrapKeyInput = {
    wrappingKey: kek,
    key: input.amk,
    kid: "pinkek",
    slotType: SLOT_PIN,
    scopeId: input.accountId,
  };
  if (input.nonce) wrapInput.nonce = input.nonce;
  try {
    const wrapped = wrapKey(wrapInput);
    return concatBytes(Uint8Array.of(PIN_SLOT_VERSION), encodeKdfParams(input.params), wrapped);
  } finally {
    kek.fill(0);
  }
}

export function parsePinSlot(slot: Uint8Array): { params: KdfParams; wrapped: Uint8Array } {
  if (slot.length < 1 + KDF_PARAMS_LENGTH + 3) fail("malformed", "pin slot too short");
  if (slot[0] !== PIN_SLOT_VERSION) fail("unsupported", "pin slot version");
  const params = decodeKdfParams(slot.subarray(1, 1 + KDF_PARAMS_LENGTH));
  return { params, wrapped: slot.subarray(1 + KDF_PARAMS_LENGTH) };
}

/** Returns the AMK. A wrong PIN fails with `auth_failed`. */
export function openPinSlot(input: {
  pin: string;
  slot: Uint8Array;
  accountId: Uint8Array;
}): Uint8Array {
  requirePin(input.pin);
  const { params, wrapped } = parsePinSlot(input.slot);
  const kek = deriveArgon2idKey(input.pin, params);
  try {
    return unwrapKey({ wrappingKey: kek, wrapped, slotType: SLOT_PIN, scopeId: input.accountId });
  } finally {
    kek.fill(0);
  }
}

// ---------------------------------------------------------------- passkey slot

export const PASSKEY_SLOT_VERSION = 0x01;
export const PASSKEY_PRF_SALT_LENGTH = 32;
export const PASSKEY_PRF_OUTPUT_LENGTH = 32;
export const PASSKEY_MAX_CREDENTIAL_ID_LENGTH = 1023;
const RP_ID_RE = /^[a-z0-9.-]{1,253}$/;

export interface ParsedPasskeySlot {
  /** The `prf.eval.first` input (32 bytes). */
  prfSalt: Uint8Array;
  rpId: string;
  credentialId: Uint8Array;
  wrapped: Uint8Array;
}

/**
 * SPEC §4.6: v ‖ prf_salt(32) ‖ u8 rp_id_len ‖ rp_id ‖ u16 cred_id_len ‖ credential_id ‖
 * WrappedKey (slot "passkey", kid "pkkek"). Device-local only: never synced, never sent to a server.
 */
export function createPasskeySlot(input: {
  prfOutput: Uint8Array;
  prfSalt: Uint8Array;
  rpId: string;
  credentialId: Uint8Array;
  amk: Uint8Array;
  accountId: Uint8Array;
  nonce?: Uint8Array;
}): Uint8Array {
  requireLength(input.prfOutput, PASSKEY_PRF_OUTPUT_LENGTH, "prfOutput");
  requireLength(input.prfSalt, PASSKEY_PRF_SALT_LENGTH, "prfSalt");
  requireLength(input.amk, 32, "amk");
  if (typeof input.rpId !== "string" || !RP_ID_RE.test(input.rpId)) {
    fail("invalid_argument", "rpId");
  }
  const cid = input.credentialId;
  if (cid.length < 1 || cid.length > PASSKEY_MAX_CREDENTIAL_ID_LENGTH) {
    fail("invalid_argument", "credentialId length");
  }
  const kek = derivePasskeyKek(input.prfOutput);
  const wrapInput: WrapKeyInput = {
    wrappingKey: kek,
    key: input.amk,
    kid: "pkkek",
    slotType: SLOT_PASSKEY,
    scopeId: input.accountId,
  };
  if (input.nonce) wrapInput.nonce = input.nonce;
  try {
    const wrapped = wrapKey(wrapInput);
    const rp = utf8(input.rpId);
    return concatBytes(
      Uint8Array.of(PASSKEY_SLOT_VERSION),
      input.prfSalt,
      Uint8Array.of(rp.length),
      rp,
      Uint8Array.of(cid.length >> 8, cid.length & 0xff),
      cid,
      wrapped,
    );
  } finally {
    kek.fill(0);
  }
}

export function parsePasskeySlot(slot: Uint8Array): ParsedPasskeySlot {
  if (slot.length < 1 + PASSKEY_PRF_SALT_LENGTH + 1) fail("malformed", "passkey slot too short");
  if (slot[0] !== PASSKEY_SLOT_VERSION) fail("unsupported", "passkey slot version");
  let o = 1;
  const prfSalt = slot.subarray(o, o + PASSKEY_PRF_SALT_LENGTH);
  o += PASSKEY_PRF_SALT_LENGTH;
  const rpLen = slot[o] as number;
  o += 1;
  if (rpLen < 1 || slot.length < o + rpLen) fail("malformed", "rp_id length");
  const rpId = fromUtf8(slot.subarray(o, o + rpLen));
  if (!RP_ID_RE.test(rpId)) fail("malformed", "rp_id characters");
  o += rpLen;
  if (slot.length < o + 2) fail("malformed", "credential id length");
  const cidLen = ((slot[o] as number) << 8) | (slot[o + 1] as number);
  o += 2;
  if (cidLen < 1 || cidLen > PASSKEY_MAX_CREDENTIAL_ID_LENGTH || slot.length < o + cidLen) {
    fail("malformed", "credential id length");
  }
  const credentialId = slot.subarray(o, o + cidLen);
  o += cidLen;
  return { prfSalt, rpId, credentialId, wrapped: slot.subarray(o) };
}

/** Returns the AMK. A PRF output from another credential or salt fails with `auth_failed`. */
export function openPasskeySlot(input: {
  prfOutput: Uint8Array;
  slot: Uint8Array;
  accountId: Uint8Array;
}): Uint8Array {
  requireLength(input.prfOutput, PASSKEY_PRF_OUTPUT_LENGTH, "prfOutput");
  const { wrapped } = parsePasskeySlot(input.slot);
  const kek = derivePasskeyKek(input.prfOutput);
  try {
    return unwrapKey({
      wrappingKey: kek,
      wrapped,
      slotType: SLOT_PASSKEY,
      scopeId: input.accountId,
    });
  } finally {
    kek.fill(0);
  }
}

// ---------------------------------------------------------------- Windows Hello item

export const SLOT_WINDOWS_HELLO = "windows-hello";
export const WINDOWS_HELLO_ITEM_VERSION = 0x01;
export const WINDOWS_HELLO_CHALLENGE_LENGTH = 32;
const WINDOWS_HELLO_SCOPE = new Uint8Array(16);

/** SPEC §4.7: the challenge a Windows Hello item asks its KeyCredential to sign. */
export function parseWindowsHelloItem(item: Uint8Array): {
  challenge: Uint8Array;
  wrapped: Uint8Array;
} {
  if (item.length < 1 + WINDOWS_HELLO_CHALLENGE_LENGTH) {
    fail("malformed", "windows hello item too short");
  }
  if (item[0] !== WINDOWS_HELLO_ITEM_VERSION) fail("unsupported", "windows hello item version");
  return {
    challenge: item.subarray(1, 1 + WINDOWS_HELLO_CHALLENGE_LENGTH),
    wrapped: item.subarray(1 + WINDOWS_HELLO_CHALLENGE_LENGTH),
  };
}

/**
 * SPEC §4.7: v ‖ challenge(32) ‖ WrappedKey (slot "windows-hello", kid "whkek", scope 16 zero
 * bytes) of a device secret under HKDF(signature). Device-local only.
 */
export function createWindowsHelloItem(input: {
  signature: Uint8Array;
  challenge: Uint8Array;
  secret: Uint8Array;
  nonce?: Uint8Array;
}): Uint8Array {
  requireLength(input.challenge, WINDOWS_HELLO_CHALLENGE_LENGTH, "challenge");
  const kek = deriveWindowsHelloKek(input.signature);
  const w: WrapKeyInput = {
    wrappingKey: kek,
    key: input.secret,
    kid: "whkek",
    slotType: SLOT_WINDOWS_HELLO,
    scopeId: WINDOWS_HELLO_SCOPE,
  };
  if (input.nonce) w.nonce = input.nonce;
  try {
    return concatBytes(Uint8Array.of(WINDOWS_HELLO_ITEM_VERSION), input.challenge, wrapKey(w));
  } finally {
    kek.fill(0);
  }
}

/** Returns the secret. A signature from another key or challenge fails with `auth_failed`. */
export function openWindowsHelloItem(input: {
  signature: Uint8Array;
  item: Uint8Array;
}): Uint8Array {
  const kek = deriveWindowsHelloKek(input.signature);
  try {
    const { wrapped } = parseWindowsHelloItem(input.item);
    return unwrapKey({
      wrappingKey: kek,
      wrapped,
      slotType: SLOT_WINDOWS_HELLO,
      scopeId: WINDOWS_HELLO_SCOPE,
    });
  } finally {
    kek.fill(0);
  }
}

// ---------------------------------------------------------------- recovery slot

/** SPEC §4.4: a WrappedKey (slot "recovery", kid "rkek") of the AMK under the recovery KEK. */
export function createRecoverySlot(input: {
  recoveryKek: Uint8Array;
  amk: Uint8Array;
  accountId: Uint8Array;
  nonce?: Uint8Array;
}): Uint8Array {
  requireLength(input.amk, 32, "amk");
  const w: WrapKeyInput = {
    wrappingKey: input.recoveryKek,
    key: input.amk,
    kid: "rkek",
    slotType: SLOT_RECOVERY,
    scopeId: input.accountId,
  };
  if (input.nonce) w.nonce = input.nonce;
  return wrapKey(w);
}

export function openRecoverySlot(input: {
  recoveryKek: Uint8Array;
  slot: Uint8Array;
  accountId: Uint8Array;
}): Uint8Array {
  return unwrapKey({
    wrappingKey: input.recoveryKek,
    wrapped: input.slot,
    slotType: SLOT_RECOVERY,
    scopeId: input.accountId,
  });
}
