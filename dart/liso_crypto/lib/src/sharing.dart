import 'dart:typed_data';

import 'package:sodium/sodium_sumo.dart' show SodiumException;

import 'encoding.dart';
import 'errors.dart';
import 'signing.dart';
import 'sodium_loader.dart';

const sealOverhead = 48;
const vaultGrantVersion = 0x01;

/// crypto_box_seal to an X25519 public key.
Uint8List sealBox(Uint8List message, Uint8List recipientPublicKey) {
  requireLength(recipientPublicKey, 32, 'recipientPublicKey');
  return sodium.crypto.box.seal(
    message: message,
    publicKey: recipientPublicKey,
  );
}

/// crypto_box_seal_open; throws `auth_failed`.
Uint8List openSealedBox(
  Uint8List sealed,
  Uint8List recipientPublicKey,
  Uint8List recipientSecretKey,
) {
  requireLength(recipientPublicKey, 32, 'recipientPublicKey');
  requireLength(recipientSecretKey, 32, 'recipientSecretKey');
  if (sealed.length < sealOverhead) {
    fail(LisoErrorCode.malformed, 'sealed box too short');
  }
  try {
    return withSecureKey(
      recipientSecretKey,
      (sk) => sodium.crypto.box.sealOpen(
        cipherText: sealed,
        publicKey: recipientPublicKey,
        secretKey: sk,
      ),
    );
  } on SodiumException {
    fail(LisoErrorCode.authFailed);
  }
}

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

class VaultInviteContext {
  VaultInviteContext({
    required this.vaultId,
    required this.keyEpoch,
    required this.inviterIdentityPublicKey,
    required this.recipientIdentityPublicKey,
    required this.recipientSharingPublicKey,
  });

  final Uint8List vaultId;
  final int keyEpoch;
  final Uint8List inviterIdentityPublicKey;
  final Uint8List recipientIdentityPublicKey;
  final Uint8List recipientSharingPublicKey;
}

class VaultInvite {
  VaultInvite({required this.sealed, required this.signature});

  final Uint8List sealed;
  final Uint8List signature;
}

/// Bytes the inviter signs (SPEC §8.3).
Uint8List vaultInviteMessage(VaultInviteContext ctx, Uint8List sealed) {
  requireLength(ctx.vaultId, 16, 'vaultId');
  requireLength(ctx.inviterIdentityPublicKey, 32, 'inviterIdentityPublicKey');
  requireLength(
    ctx.recipientIdentityPublicKey,
    32,
    'recipientIdentityPublicKey',
  );
  requireLength(ctx.recipientSharingPublicKey, 32, 'recipientSharingPublicKey');
  return encodeTuple([
    'liso/v2/vault-invite',
    ctx.vaultId,
    u64(ctx.keyEpoch),
    ctx.inviterIdentityPublicKey,
    ctx.recipientIdentityPublicKey,
    ctx.recipientSharingPublicKey,
    sealed,
  ]);
}

VaultInvite createVaultInvite({
  required VaultInviteContext context,
  required Uint8List vaultKey,
  required Uint8List inviterIdentitySecretKey,
}) {
  final grant = encodeVaultKeyGrant(
    context.vaultId,
    context.keyEpoch,
    vaultKey,
  );
  final sealed = sealBox(grant, context.recipientSharingPublicKey);
  wipe(grant);
  return VaultInvite(
    sealed: sealed,
    signature: signDetached(
      vaultInviteMessage(context, sealed),
      inviterIdentitySecretKey,
    ),
  );
}

/// Verifies the inviter signature (`auth_failed` if invalid), opens the seal and
/// checks the grant matches the invite. Returns the vault key.
Uint8List openVaultInvite({
  required VaultInviteContext context,
  required Uint8List sealed,
  required Uint8List signature,
  required Uint8List recipientSharingSecretKey,
}) {
  if (!verifyDetached(
    signature,
    vaultInviteMessage(context, sealed),
    context.inviterIdentityPublicKey,
  )) {
    fail(LisoErrorCode.authFailed, 'invite signature');
  }
  final grant = openSealedBox(
    sealed,
    context.recipientSharingPublicKey,
    recipientSharingSecretKey,
  );
  if (grant.length != 57) fail(LisoErrorCode.malformed, 'grant length');
  if (grant[0] != vaultGrantVersion) {
    fail(LisoErrorCode.unsupported, 'grant version');
  }
  if (!bytesEqual(Uint8List.sublistView(grant, 1, 17), context.vaultId) ||
      !bytesEqual(
        Uint8List.sublistView(grant, 17, 25),
        u64(context.keyEpoch),
      )) {
    fail(LisoErrorCode.authFailed, 'grant does not match invite');
  }
  return Uint8List.fromList(grant.sublist(25, 57));
}
