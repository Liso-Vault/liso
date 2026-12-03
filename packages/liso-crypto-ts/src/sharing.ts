import { bytesEqual, concatBytes, encodeTuple, requireLength, u64 } from "./encoding.js";
import { fail } from "./errors.js";
import { signDetached, verifyDetached } from "./signing.js";
import { sodium } from "./sodium.js";

export const SEAL_OVERHEAD = 48;
export const VAULT_GRANT_VERSION = 0x01;

/** crypto_box_seal to an X25519 public key. */
export function sealBox(message: Uint8Array, recipientPublicKey: Uint8Array): Uint8Array {
  requireLength(recipientPublicKey, 32, "recipientPublicKey");
  return sodium().crypto_box_seal(message, recipientPublicKey);
}

/** crypto_box_seal_open; throws `auth_failed`. */
export function openSealedBox(
  sealed: Uint8Array,
  recipientPublicKey: Uint8Array,
  recipientSecretKey: Uint8Array,
): Uint8Array {
  requireLength(recipientPublicKey, 32, "recipientPublicKey");
  requireLength(recipientSecretKey, 32, "recipientSecretKey");
  if (sealed.length < SEAL_OVERHEAD) fail("malformed", "sealed box too short");
  try {
    return sodium().crypto_box_seal_open(sealed, recipientPublicKey, recipientSecretKey);
  } catch {
    return fail("auth_failed");
  }
}

/** SPEC §8.2 grant payload: v ‖ vault_id(16) ‖ u64 key_epoch ‖ vault_key(32). */
export function encodeVaultKeyGrant(
  vaultId: Uint8Array,
  keyEpoch: number | bigint,
  vaultKey: Uint8Array,
): Uint8Array {
  requireLength(vaultId, 16, "vaultId");
  requireLength(vaultKey, 32, "vaultKey");
  return concatBytes(Uint8Array.of(VAULT_GRANT_VERSION), vaultId, u64(keyEpoch), vaultKey);
}

export interface VaultInviteContext {
  vaultId: Uint8Array;
  keyEpoch: number | bigint;
  inviterIdentityPublicKey: Uint8Array;
  recipientIdentityPublicKey: Uint8Array;
  recipientSharingPublicKey: Uint8Array;
}

/** Bytes the inviter signs: T("liso/v2/vault-invite", vault_id, u64 epoch, inviter_pk, recipient_id_pk, recipient_sharing_pk, sealed). */
export function vaultInviteMessage(ctx: VaultInviteContext, sealed: Uint8Array): Uint8Array {
  requireLength(ctx.vaultId, 16, "vaultId");
  requireLength(ctx.inviterIdentityPublicKey, 32, "inviterIdentityPublicKey");
  requireLength(ctx.recipientIdentityPublicKey, 32, "recipientIdentityPublicKey");
  requireLength(ctx.recipientSharingPublicKey, 32, "recipientSharingPublicKey");
  return encodeTuple([
    "liso/v2/vault-invite",
    ctx.vaultId,
    u64(ctx.keyEpoch),
    ctx.inviterIdentityPublicKey,
    ctx.recipientIdentityPublicKey,
    ctx.recipientSharingPublicKey,
    sealed,
  ]);
}

export function createVaultInvite(
  input: VaultInviteContext & { vaultKey: Uint8Array; inviterIdentitySecretKey: Uint8Array },
): { sealed: Uint8Array; signature: Uint8Array } {
  const grant = encodeVaultKeyGrant(input.vaultId, input.keyEpoch, input.vaultKey);
  const sealed = sealBox(grant, input.recipientSharingPublicKey);
  grant.fill(0);
  return {
    sealed,
    signature: signDetached(vaultInviteMessage(input, sealed), input.inviterIdentitySecretKey),
  };
}

/** Verifies the inviter signature (`auth_failed` if invalid), opens the seal and checks the grant. Returns the vault key. */
export function openVaultInvite(
  input: VaultInviteContext & {
    sealed: Uint8Array;
    signature: Uint8Array;
    recipientSharingSecretKey: Uint8Array;
  },
): Uint8Array {
  if (
    !verifyDetached(
      input.signature,
      vaultInviteMessage(input, input.sealed),
      input.inviterIdentityPublicKey,
    )
  ) {
    fail("auth_failed", "invite signature");
  }
  const grant = openSealedBox(
    input.sealed,
    input.recipientSharingPublicKey,
    input.recipientSharingSecretKey,
  );
  if (grant.length !== 57) fail("malformed", "grant length");
  if (grant[0] !== VAULT_GRANT_VERSION) fail("unsupported", "grant version");
  if (
    !bytesEqual(grant.subarray(1, 17), input.vaultId) ||
    !bytesEqual(grant.subarray(17, 25), u64(input.keyEpoch))
  ) {
    fail("auth_failed", "grant does not match invite");
  }
  return grant.slice(25, 57);
}
