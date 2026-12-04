import { bytesEqual, concatBytes, encodeTuple, requireLength, u64 } from "./encoding.js";
import { fail } from "./errors.js";
import {
  openSealedBoxPq,
  type SealBoxPqTestOptions,
  sealBoxPq,
  XWING_PUBLIC_KEY_BYTES,
} from "./pq-kem.js";
import { MLDSA65_PUBLIC_KEY_BYTES, mldsa65Sign, mldsa65Verify } from "./pq-sign.js";
import { signDetached, verifyDetached } from "./signing.js";

export const VAULT_GRANT_VERSION = 0x01;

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

function parseGrantPayload(
  grant: Uint8Array,
  vaultId: Uint8Array,
  keyEpoch: number | bigint,
): Uint8Array {
  if (grant.length !== 57) fail("malformed", "grant length");
  if (grant[0] !== VAULT_GRANT_VERSION) fail("unsupported", "grant version");
  if (
    !bytesEqual(grant.subarray(1, 17), vaultId) ||
    !bytesEqual(grant.subarray(17, 25), u64(keyEpoch))
  ) {
    fail("auth_failed", "grant does not match invite");
  }
  return grant.slice(25, 57);
}

/** SPEC §8.3 context_ad for SealPQ vault grants. */
export function vaultGrantPqContextAd(vaultId: Uint8Array, keyEpoch: number | bigint): Uint8Array {
  requireLength(vaultId, 16, "vaultId");
  return encodeTuple(["liso/v2/vault-grant", vaultId, u64(keyEpoch)]);
}

// ---------------------------------------------------------------- Invite v3 (X-Wing + Ed25519 + ML-DSA-65)

export interface VaultInviteV3Context {
  vaultId: Uint8Array;
  keyEpoch: number | bigint;
  inviterIdentityPublicKey: Uint8Array;
  inviterPqIdentityPublicKey: Uint8Array;
  recipientIdentityPublicKey: Uint8Array;
  recipientPqSharingPublicKey: Uint8Array;
}

/** SPEC §8.3 signed transcript for Invite v3. */
export function vaultInviteV3Message(ctx: VaultInviteV3Context, sealedPq: Uint8Array): Uint8Array {
  requireLength(ctx.vaultId, 16, "vaultId");
  requireLength(ctx.inviterIdentityPublicKey, 32, "inviterIdentityPublicKey");
  requireLength(
    ctx.inviterPqIdentityPublicKey,
    MLDSA65_PUBLIC_KEY_BYTES,
    "inviterPqIdentityPublicKey",
  );
  requireLength(ctx.recipientIdentityPublicKey, 32, "recipientIdentityPublicKey");
  requireLength(
    ctx.recipientPqSharingPublicKey,
    XWING_PUBLIC_KEY_BYTES,
    "recipientPqSharingPublicKey",
  );
  return encodeTuple([
    "liso/v3/vault-invite-pq",
    ctx.vaultId,
    u64(ctx.keyEpoch),
    ctx.inviterIdentityPublicKey,
    ctx.inviterPqIdentityPublicKey,
    ctx.recipientIdentityPublicKey,
    ctx.recipientPqSharingPublicKey,
    sealedPq,
  ]);
}

export function createVaultInviteV3(
  input: VaultInviteV3Context & {
    vaultKey: Uint8Array;
    inviterIdentitySecretKey: Uint8Array;
    inviterPqIdentitySecretKey: Uint8Array;
    testOpts?: SealBoxPqTestOptions & { deterministicSig?: boolean };
  },
): { sealed: Uint8Array; signature: Uint8Array; pqSignature: Uint8Array } {
  const grant = encodeVaultKeyGrant(input.vaultId, input.keyEpoch, input.vaultKey);
  let sealed: Uint8Array;
  try {
    sealed = sealBoxPq(
      grant,
      input.recipientPqSharingPublicKey,
      vaultGrantPqContextAd(input.vaultId, input.keyEpoch),
      input.testOpts,
    );
  } finally {
    grant.fill(0);
  }
  const msg = vaultInviteV3Message(input, sealed);
  return {
    sealed,
    signature: signDetached(msg, input.inviterIdentitySecretKey),
    pqSignature: mldsa65Sign(
      msg,
      input.inviterPqIdentitySecretKey,
      input.testOpts?.deterministicSig ? { deterministic: true } : {},
    ),
  };
}

export function openVaultInviteV3(
  input: VaultInviteV3Context & {
    sealed: Uint8Array;
    signature: Uint8Array;
    pqSignature: Uint8Array;
    recipientPqSharingSecretKey: Uint8Array;
  },
): Uint8Array {
  const msg = vaultInviteV3Message(input, input.sealed);
  const edOk = verifyDetached(input.signature, msg, input.inviterIdentityPublicKey);
  const pqOk = mldsa65Verify(input.pqSignature, msg, input.inviterPqIdentityPublicKey);
  if (!edOk || !pqOk) {
    fail("auth_failed", "invite hybrid signature");
  }
  const grant = openSealedBoxPq(
    input.sealed,
    input.recipientPqSharingPublicKey,
    input.recipientPqSharingSecretKey,
    vaultGrantPqContextAd(input.vaultId, input.keyEpoch),
  );
  try {
    return parseGrantPayload(grant, input.vaultId, input.keyEpoch);
  } finally {
    grant.fill(0);
  }
}
