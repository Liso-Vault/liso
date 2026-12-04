import 'dart:typed_data';

import 'encoding.dart';
import 'errors.dart';
import 'pq_kem.dart';
import 'pq_sign.dart';
import 'signing.dart';
import 'sodium_loader.dart' show wipe;

const vaultGrantVersion = 0x01;

/// SPEC §8.2 grant payload: v ‖ vault_id(16) ‖ u64 key_epoch ‖ vault_key(32).
Uint8List encodeVaultKeyGrant(
  Uint8List vaultId,
  int keyEpoch,
  Uint8List vaultKey,
) {
  requireLength(vaultId, 16, 'vaultId');
  requireLength(vaultKey, 32, 'vaultKey');
  return concatBytes([
    Uint8List.fromList([vaultGrantVersion]),
    vaultId,
    u64(keyEpoch),
    vaultKey,
  ]);
}

Uint8List _parseGrantPayload(Uint8List grant, Uint8List vaultId, int keyEpoch) {
  if (grant.length != 57) fail(LisoErrorCode.malformed, 'grant length');
  if (grant[0] != vaultGrantVersion) {
    fail(LisoErrorCode.unsupported, 'grant version');
  }
  if (!bytesEqual(Uint8List.sublistView(grant, 1, 17), vaultId) ||
      !bytesEqual(Uint8List.sublistView(grant, 17, 25), u64(keyEpoch))) {
    fail(LisoErrorCode.authFailed, 'grant does not match invite');
  }
  return grant.sublist(25, 57);
}

/// SPEC §8.3 context_ad for SealPQ vault grants.
Uint8List vaultGrantPqContextAd(Uint8List vaultId, int keyEpoch) {
  requireLength(vaultId, 16, 'vaultId');
  return encodeTuple(['liso/v2/vault-grant', vaultId, u64(keyEpoch)]);
}

// ---------------------------------------------------------------- Invite v3 (X-Wing + Ed25519 + ML-DSA-65)

class VaultInviteV3Context {
  VaultInviteV3Context({
    required this.vaultId,
    required this.keyEpoch,
    required this.inviterIdentityPublicKey,
    required this.inviterPqIdentityPublicKey,
    required this.recipientIdentityPublicKey,
    required this.recipientPqSharingPublicKey,
  });

  final Uint8List vaultId;
  final int keyEpoch;
  final Uint8List inviterIdentityPublicKey;
  final Uint8List inviterPqIdentityPublicKey;
  final Uint8List recipientIdentityPublicKey;
  final Uint8List recipientPqSharingPublicKey;
}

class VaultInviteV3 {
  VaultInviteV3({
    required this.sealed,
    required this.signature,
    required this.pqSignature,
  });

  final Uint8List sealed;
  final Uint8List signature;
  final Uint8List pqSignature;
}

/// SPEC §8.3 signed transcript for Invite v3.
Uint8List vaultInviteV3Message(VaultInviteV3Context ctx, Uint8List sealedPq) {
  requireLength(ctx.vaultId, 16, 'vaultId');
  requireLength(ctx.inviterIdentityPublicKey, 32, 'inviterIdentityPublicKey');
  requireLength(
    ctx.inviterPqIdentityPublicKey,
    mldsa65PublicKeyBytes,
    'inviterPqIdentityPublicKey',
  );
  requireLength(
    ctx.recipientIdentityPublicKey,
    32,
    'recipientIdentityPublicKey',
  );
  requireLength(
    ctx.recipientPqSharingPublicKey,
    xwingPublicKeyBytes,
    'recipientPqSharingPublicKey',
  );
  return encodeTuple([
    'liso/v3/vault-invite-pq',
    ctx.vaultId,
    u64(ctx.keyEpoch),
    ctx.inviterIdentityPublicKey,
    ctx.inviterPqIdentityPublicKey,
    ctx.recipientIdentityPublicKey,
    ctx.recipientPqSharingPublicKey,
    sealedPq,
  ]);
}

VaultInviteV3 createVaultInviteV3({
  required VaultInviteV3Context context,
  required Uint8List vaultKey,
  required Uint8List inviterIdentitySecretKey,
  required Uint8List inviterPqIdentitySecretKey,
  bool deterministicSig = false,
}) {
  final grant = encodeVaultKeyGrant(
    context.vaultId,
    context.keyEpoch,
    vaultKey,
  );
  final Uint8List sealed;
  try {
    sealed = sealBoxPq(
      grant,
      context.recipientPqSharingPublicKey,
      contextAd: vaultGrantPqContextAd(context.vaultId, context.keyEpoch),
    );
  } finally {
    wipe(grant);
  }
  final msg = vaultInviteV3Message(context, sealed);
  return VaultInviteV3(
    sealed: sealed,
    signature: signDetached(msg, inviterIdentitySecretKey),
    pqSignature: mldsa65Sign(
      msg,
      inviterPqIdentitySecretKey,
      deterministic: deterministicSig,
      publicKey: context.inviterPqIdentityPublicKey,
    ),
  );
}

Uint8List openVaultInviteV3({
  required VaultInviteV3Context context,
  required Uint8List sealed,
  required Uint8List signature,
  required Uint8List pqSignature,
  required Uint8List recipientPqSharingSecretKey,
}) {
  final msg = vaultInviteV3Message(context, sealed);
  final edOk = verifyDetached(signature, msg, context.inviterIdentityPublicKey);
  final pqOk = mldsa65Verify(
    pqSignature,
    msg,
    context.inviterPqIdentityPublicKey,
  );
  if (!edOk || !pqOk) {
    fail(LisoErrorCode.authFailed, 'invite hybrid signature');
  }
  final grant = openSealedBoxPq(
    sealed,
    context.recipientPqSharingPublicKey,
    recipientPqSharingSecretKey,
    contextAd: vaultGrantPqContextAd(context.vaultId, context.keyEpoch),
  );
  try {
    return _parseGrantPayload(grant, context.vaultId, context.keyEpoch);
  } finally {
    wipe(grant);
  }
}
