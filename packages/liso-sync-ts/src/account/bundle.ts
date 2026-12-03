// SPDX-License-Identifier: Apache-2.0
/**
 * Mapping between the binary crypto-spec formats (`@liso/crypto-ts`) and the JSON account bundle
 * of `@liso/contracts`, plus the sealed vault key formats. Both are lossless:
 *
 * - Contract `WrappedKey {v, alg, kid, nonce, ct}` ⇔ SPEC §4.1 `WrappedKey`
 *   `u8 v ‖ u8 alg ‖ u8 kid_len ‖ kid ‖ nonce(24) ‖ ct‖tag`, with `alg` `"xchacha20poly1305-ietf"`
 *   ⇔ `0x01`. The AAD is rebuilt from the binary header, so a JSON edit fails authentication.
 * - Contract password slot `{type: "password", wrapped_amk, kdf}` ⇔ SPEC §4.3
 *   `0x01 ‖ KdfParams(26) ‖ WrappedKey` with `kdf {alg: "argon2id", m_kib, t, p, salt}`.
 * - Contract recovery slot ⇔ SPEC §4.4; `wrapped_keyset` ⇔ SPEC §5 under slot `keyset`.
 * - `sealed_vault_keys[epoch]` (base64url) is, for a **personal** vault, a SPEC §4.2 `vault-key`
 *   WrappedKey under the AMK (kid `amk`, scope vault_id); for a **shared** vault,
 *   `sealed(105) ‖ signature(64)`: the SPEC §8.2 sealed Grant to the member's sharing key and the
 *   SPEC §8.3 signature by the signer (creator, inviter or rotating admin). See SPEC §15.
 */
import type {
  AccountBundle,
  AccountSlot,
  KdfParams as ContractKdfParams,
  WrappedKey as ContractWrappedKey,
} from "@liso/contracts";
import {
  type AccountKeyset,
  concatBytes,
  createVaultInvite,
  decodeAccountKeyset,
  encodeAccountKeyset,
  encodeKdfParams,
  type KdfParams,
  LisoCryptoError,
  openVaultInvite,
  PASSWORD_SLOT_VERSION,
  parseWrappedKeyHeader,
  SLOT_KEYSET,
  SLOT_VAULT_KEY,
  unwrapKey,
  utf8,
  wrapKey,
} from "@liso/crypto-ts";
import { b64, unb64 } from "../util.js";

export const WRAP_ALG_NAME = "xchacha20poly1305-ietf";

function bad(msg: string): never {
  throw new LisoCryptoError("malformed", msg);
}

/** Binary SPEC §4.1 WrappedKey → contract JSON. */
export function wrappedKeyToJson(bin: Uint8Array): ContractWrappedKey {
  const h = parseWrappedKeyHeader(bin);
  const body = bin.subarray(h.length);
  if (body.length < 24 + 16 + 1) bad("wrapped key too short");
  return {
    v: h.v,
    alg: WRAP_ALG_NAME,
    kid: h.kid,
    nonce: b64(body.subarray(0, 24)),
    ct: b64(body.subarray(24)),
  };
}

/** Contract JSON → binary SPEC §4.1 WrappedKey. */
export function wrappedKeyFromJson(j: ContractWrappedKey): Uint8Array {
  if (j.alg !== WRAP_ALG_NAME) throw new LisoCryptoError("unsupported", `wrap alg ${j.alg}`);
  if (j.v !== 1) throw new LisoCryptoError("unsupported", `wrap version ${j.v}`);
  const kid = utf8(j.kid);
  if (kid.length < 1 || kid.length > 64) bad("kid length");
  const nonce = unb64(j.nonce);
  if (nonce.length !== 24) bad("nonce length");
  return concatBytes(Uint8Array.of(j.v, 0x01, kid.length), kid, nonce, unb64(j.ct));
}

export function kdfToJson(p: KdfParams): ContractKdfParams {
  return { alg: "argon2id", m_kib: p.memKib, t: p.iterations, p: p.parallelism, salt: b64(p.salt) };
}

export function kdfFromJson(j: ContractKdfParams): KdfParams {
  return {
    alg: "argon2id13",
    memKib: j.m_kib,
    iterations: j.t,
    parallelism: j.p,
    salt: unb64(j.salt),
  };
}

/** Binary SPEC §4.3 PasswordSlot → contract slot. */
export function passwordSlotToJson(slot: Uint8Array): AccountSlot {
  if (slot.length < 1 + 26 + 3) bad("password slot too short");
  if (slot[0] !== PASSWORD_SLOT_VERSION) throw new LisoCryptoError("unsupported", "slot version");
  const kdf = slot.subarray(1, 27);
  const view = new DataView(kdf.buffer, kdf.byteOffset, kdf.byteLength);
  return {
    type: "password",
    wrapped_amk: wrappedKeyToJson(slot.subarray(27)),
    kdf: {
      alg: "argon2id",
      m_kib: view.getUint32(1),
      t: view.getUint32(5),
      p: kdf[9] as number,
      salt: b64(kdf.subarray(10, 26)),
    },
  };
}

/** Contract password slot → binary SPEC §4.3 PasswordSlot. */
export function passwordSlotFromJson(slot: AccountSlot): Uint8Array {
  if (slot.type !== "password" || !slot.kdf) bad("not a password slot");
  return concatBytes(
    Uint8Array.of(PASSWORD_SLOT_VERSION),
    encodeKdfParams(kdfFromJson(slot.kdf)),
    wrappedKeyFromJson(slot.wrapped_amk),
  );
}

export function recoverySlotToJson(slot: Uint8Array): AccountSlot {
  return { type: "recovery", wrapped_amk: wrappedKeyToJson(slot) };
}

export function findSlot(bundle: AccountBundle, type: "password" | "recovery"): AccountSlot | null {
  return bundle.slots.find((s) => s.type === type) ?? null;
}

export function buildBundle(input: {
  recoverySlot: Uint8Array;
  passwordSlot?: Uint8Array | null;
  wrappedKeyset: Uint8Array;
}): AccountBundle {
  const slots: AccountSlot[] = [recoverySlotToJson(input.recoverySlot)];
  if (input.passwordSlot) slots.push(passwordSlotToJson(input.passwordSlot));
  return { format: 1, slots, wrapped_keyset: wrappedKeyToJson(input.wrappedKeyset) };
}

/** Replaces (or adds) the password slot, keeping every other slot. */
export function withPasswordSlot(bundle: AccountBundle, passwordSlot: Uint8Array): AccountBundle {
  return {
    ...bundle,
    slots: [...bundle.slots.filter((s) => s.type !== "password"), passwordSlotToJson(passwordSlot)],
  };
}

export function wrapKeyset(amk: Uint8Array, keyset: AccountKeyset, accountId: Uint8Array) {
  const encoded = encodeAccountKeyset(keyset);
  try {
    return wrapKey({
      wrappingKey: amk,
      key: encoded,
      kid: "amk",
      slotType: SLOT_KEYSET,
      scopeId: accountId,
    });
  } finally {
    encoded.fill(0);
  }
}

export function unwrapKeyset(
  amk: Uint8Array,
  bundle: AccountBundle,
  accountId: Uint8Array,
): AccountKeyset {
  const raw = unwrapKey({
    wrappingKey: amk,
    wrapped: wrappedKeyFromJson(bundle.wrapped_keyset),
    slotType: SLOT_KEYSET,
    scopeId: accountId,
  });
  try {
    return decodeAccountKeyset(raw);
  } finally {
    raw.fill(0);
  }
}

// ---------------------------------------------------------------- sealed vault keys

export function sealPersonalVaultKey(amk: Uint8Array, vaultId: Uint8Array, vaultKey: Uint8Array) {
  return b64(
    wrapKey({
      wrappingKey: amk,
      key: vaultKey,
      kid: "amk",
      slotType: SLOT_VAULT_KEY,
      scopeId: vaultId,
    }),
  );
}

export function openPersonalVaultKey(amk: Uint8Array, vaultId: Uint8Array, sealed: string) {
  return unwrapKey({
    wrappingKey: amk,
    wrapped: unb64(sealed),
    slotType: SLOT_VAULT_KEY,
    scopeId: vaultId,
  });
}

const SEALED_GRANT_BYTES = 105;
const SIGNATURE_BYTES = 64;

/** Who signs a shared vault key entry and for which recipient identity (SPEC §15.5). */
export interface SharedEntrySigning {
  /** The signer's keyset (vault creator, inviter or the admin rotating the key). */
  signer: AccountKeyset;
  /** The recipient's identity public key (bound into the signature). */
  recipientIdentityPublicKey: Uint8Array;
}

/**
 * A signed, sealed shared vault key entry: `b64url(sealed(105) ‖ signature(64))` (SPEC §15.5).
 * `signing` is required: entries without a signature are rejected by every reader.
 */
export function sealSharedVaultKey(
  recipientSharingPublicKey: Uint8Array,
  vaultId: Uint8Array,
  epoch: number,
  vaultKey: Uint8Array,
  signing?: SharedEntrySigning,
): string {
  if (!signing)
    throw new LisoCryptoError(
      "invalid_argument",
      "shared vault key entries are signed: pass the signer keyset and recipient identity key",
    );
  const inv = createVaultInvite({
    vaultId,
    keyEpoch: epoch,
    inviterIdentityPublicKey: signing.signer.identityPublicKey,
    recipientIdentityPublicKey: signing.recipientIdentityPublicKey,
    recipientSharingPublicKey,
    vaultKey,
    inviterIdentitySecretKey: signing.signer.identitySecretKey,
  });
  return b64(concatBytes(inv.sealed, inv.signature));
}

/**
 * Opens a shared vault key entry (SPEC §15.5): checks its length, then tries each signer key
 * (the recipient's own identity key when `signers` is omitted) and returns the vault key of the
 * first one whose signature verifies. Throws `malformed` for a bad length and `auth_failed` when
 * no signer matches or the grant does not match the vault id and epoch.
 */
export function openSharedVaultKey(
  keyset: AccountKeyset,
  vaultId: Uint8Array,
  epoch: number,
  sealed: string,
  signers?: readonly Uint8Array[],
): Uint8Array {
  const raw = unb64(sealed);
  if (raw.length !== SEALED_GRANT_BYTES + SIGNATURE_BYTES) bad("shared vault key entry length");
  const candidates = signers?.length ? signers : [keyset.identityPublicKey];
  let last: unknown = new LisoCryptoError("auth_failed", "no trusted signer");
  for (const signer of candidates) {
    try {
      return openVaultInvite({
        vaultId,
        keyEpoch: epoch,
        inviterIdentityPublicKey: signer,
        recipientIdentityPublicKey: keyset.identityPublicKey,
        recipientSharingPublicKey: keyset.sharingPublicKey,
        sealed: raw.subarray(0, SEALED_GRANT_BYTES),
        signature: raw.subarray(SEALED_GRANT_BYTES),
        recipientSharingSecretKey: keyset.sharingSecretKey,
      });
    } catch (err) {
      last = err;
      if (!(err instanceof LisoCryptoError) || err.code !== "auth_failed") throw err;
    }
  }
  throw last;
}
