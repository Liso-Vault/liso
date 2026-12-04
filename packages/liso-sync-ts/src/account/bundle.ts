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
 *   WrappedKey under the AMK (kid `amk`, scope vault_id); for a **shared** vault or emergency
 *   grant, `0x03 ‖ sealed_pq(1219) ‖ ed25519_sig(64) ‖ mldsa65_sig(3309)` (4593 bytes / 6124 chars):
 *   the SPEC §8.3 v3 sealed Grant to the member's X-Wing sharing key and hybrid Ed25519+ML-DSA-65
 *   signatures by the signer (creator, inviter or rotating admin). See SPEC §15.5, §15.9.
 */
import {
  type AccountBundle,
  type AccountSlot,
  type KdfParams as ContractKdfParams,
  type WrappedKey as ContractWrappedKey,
  type KeyBindingStatement,
  signingBytes,
} from "@liso/contracts";
import {
  type AccountKeyset,
  concatBytes,
  createVaultInviteV3,
  decodeAccountKeyset,
  encodeAccountKeyset,
  encodeKdfParams,
  type KdfParams,
  LisoCryptoError,
  lisoId,
  MLDSA65_SIGNATURE_BYTES,
  mldsa65Sign,
  mldsa65Verify,
  openVaultInviteV3,
  PASSWORD_SLOT_VERSION,
  parseWrappedKeyHeader,
  SEAL_PQ_OVERHEAD,
  SLOT_KEYSET,
  SLOT_VAULT_KEY,
  signDetached,
  unwrapKey,
  utf8,
  verifyDetached,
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

/** Replaces (or adds) the recovery slot, keeping every other slot. */
export function withRecoverySlot(bundle: AccountBundle, recoverySlot: Uint8Array): AccountBundle {
  return {
    ...bundle,
    slots: [recoverySlotToJson(recoverySlot), ...bundle.slots.filter((s) => s.type !== "recovery")],
  };
}

// ---------------------------------------------------------------- account key binding (SPEC §8.4)

export function signAccountKeyBinding(
  accountId: string,
  keyset: AccountKeyset,
): { key_binding_sig: string; pq_key_binding_sig: string } {
  const statement: KeyBindingStatement = {
    v: 2,
    account_id: accountId,
    identity_pubkey: b64(keyset.identityPublicKey),
    pq_sharing_pubkey: b64(keyset.pqSharingPublicKey),
    pq_identity_pubkey: b64(keyset.pqIdentityPublicKey),
  };
  return {
    key_binding_sig: b64(
      signDetached(signingBytes("key_binding", statement), keyset.identitySecretKey),
    ),
    pq_key_binding_sig: b64(
      mldsa65Sign(signingBytes("key_binding_pq", statement), keyset.pqIdentitySecretKey),
    ),
  };
}

export function verifyAccountKeyBinding(info: {
  account_id: string;
  liso_id: string;
  identity_pubkey: string;
  pq_sharing_pubkey: string;
  pq_identity_pubkey: string;
  key_binding_sig: string;
  pq_key_binding_sig: string;
}): void {
  let edPub: Uint8Array;
  let pqPub: Uint8Array;
  let edSig: Uint8Array;
  let pqSig: Uint8Array;
  try {
    edPub = unb64(info.identity_pubkey);
    pqPub = unb64(info.pq_identity_pubkey);
    unb64(info.pq_sharing_pubkey);
    edSig = unb64(info.key_binding_sig);
    pqSig = unb64(info.pq_key_binding_sig);
  } catch {
    throw new LisoCryptoError("auth_failed", "malformed account key binding fields");
  }
  if (lisoId(edPub, pqPub).replaceAll("-", "") !== info.liso_id) {
    throw new LisoCryptoError("auth_failed", "Liso ID does not match the identity keys");
  }
  const statement: KeyBindingStatement = {
    v: 2,
    account_id: info.account_id,
    identity_pubkey: info.identity_pubkey,
    pq_sharing_pubkey: info.pq_sharing_pubkey,
    pq_identity_pubkey: info.pq_identity_pubkey,
  };
  const edOk = verifyDetached(edSig, signingBytes("key_binding", statement), edPub);
  const pqOk = mldsa65Verify(pqSig, signingBytes("key_binding_pq", statement), pqPub);
  if (!edOk || !pqOk) {
    throw new LisoCryptoError("auth_failed", "account key binding signature failed");
  }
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

export const SHARED_ENTRY_V3_VERSION = 0x03;
const SEALED_PQ_GRANT_BYTES = SEAL_PQ_OVERHEAD + 57; // 1162 + 57 = 1219
const ED25519_SIGNATURE_BYTES = 64;
export const SHARED_ENTRY_V3_BYTES =
  1 + SEALED_PQ_GRANT_BYTES + ED25519_SIGNATURE_BYTES + MLDSA65_SIGNATURE_BYTES; // 4593

/** Who signs a shared vault key entry and for which recipient identity (SPEC §15.5). */
export interface SharedEntrySigning {
  /** The signer's keyset (vault creator, inviter or the admin rotating the key). */
  signer: AccountKeyset;
  /** The recipient's Ed25519 identity public key (bound into the signature). */
  recipientIdentityPublicKey: Uint8Array;
}

/** A trusted signer's hybrid identity public keys for opening a v3 shared vault key entry. */
export interface SharedEntrySigner {
  identityPublicKey: Uint8Array;
  pqIdentityPublicKey: Uint8Array;
}

/**
 * A signed, sealed v3 shared vault key entry (SPEC §15.5, §15.9):
 * `b64url(0x03 ‖ sealed_pq(1219) ‖ ed25519_sig(64) ‖ mldsa65_sig(3309))` (4593 bytes / 6124 chars).
 * `signing` is required: entries without hybrid signatures are rejected by every reader.
 */
export function sealSharedVaultKey(
  recipientPqSharingPublicKey: Uint8Array,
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
  const inv = createVaultInviteV3({
    vaultId,
    keyEpoch: epoch,
    inviterIdentityPublicKey: signing.signer.identityPublicKey,
    inviterPqIdentityPublicKey: signing.signer.pqIdentityPublicKey,
    recipientIdentityPublicKey: signing.recipientIdentityPublicKey,
    recipientPqSharingPublicKey,
    vaultKey,
    inviterIdentitySecretKey: signing.signer.identitySecretKey,
    inviterPqIdentitySecretKey: signing.signer.pqIdentitySecretKey,
  });
  return b64(
    concatBytes(Uint8Array.of(SHARED_ENTRY_V3_VERSION), inv.sealed, inv.signature, inv.pqSignature),
  );
}

/**
 * Opens a v3 shared vault key entry (SPEC §15.5, §15.9): checks its length (4593 bytes, else
 * `malformed`) and version byte (`0x03`, else `unsupported`), then tries each hybrid signer
 * (the recipient's own identity keys when `signers` is omitted) and returns the vault key of the
 * first one whose hybrid signatures verify. Throws `auth_failed` when no signer matches or the
 * grant does not match the vault id and epoch.
 */
export function openSharedVaultKey(
  keyset: AccountKeyset,
  vaultId: Uint8Array,
  epoch: number,
  sealed: string,
  signers?: readonly SharedEntrySigner[],
): Uint8Array {
  const raw = unb64(sealed);
  if (raw.length !== SHARED_ENTRY_V3_BYTES) bad("shared vault key entry length");
  if (raw[0] !== SHARED_ENTRY_V3_VERSION) {
    throw new LisoCryptoError("unsupported", "shared vault key entry version");
  }
  const sealedPq = raw.subarray(1, 1 + SEALED_PQ_GRANT_BYTES);
  const edSig = raw.subarray(
    1 + SEALED_PQ_GRANT_BYTES,
    1 + SEALED_PQ_GRANT_BYTES + ED25519_SIGNATURE_BYTES,
  );
  const pqSig = raw.subarray(1 + SEALED_PQ_GRANT_BYTES + ED25519_SIGNATURE_BYTES);
  const candidates: readonly SharedEntrySigner[] = signers?.length
    ? signers
    : [
        {
          identityPublicKey: keyset.identityPublicKey,
          pqIdentityPublicKey: keyset.pqIdentityPublicKey,
        },
      ];
  let last: unknown = new LisoCryptoError("auth_failed", "no trusted signer");
  for (const signer of candidates) {
    try {
      return openVaultInviteV3({
        vaultId,
        keyEpoch: epoch,
        inviterIdentityPublicKey: signer.identityPublicKey,
        inviterPqIdentityPublicKey: signer.pqIdentityPublicKey,
        recipientIdentityPublicKey: keyset.identityPublicKey,
        recipientPqSharingPublicKey: keyset.pqSharingPublicKey,
        sealed: sealedPq,
        signature: edSig,
        pqSignature: pqSig,
        recipientPqSharingSecretKey: keyset.pqSharingSecretKey,
      });
    } catch (err) {
      last = err;
      if (!(err instanceof LisoCryptoError) || err.code !== "auth_failed") throw err;
    }
  }
  throw last;
}
