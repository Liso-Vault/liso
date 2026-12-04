import 'dart:typed_data';

import 'encoding.dart';
import 'errors.dart';
import 'pq_kem.dart';
import 'pq_sign.dart';
import 'signing.dart';
import 'sodium_loader.dart';

const keysetVersion = 0x04;
const keysetLength = 97;

/// Account hybrid identity (Ed25519 + ML-DSA-65) and post-quantum sharing (X-Wing) keys (SPEC §5).
class AccountKeyset {
  AccountKeyset({
    required this.identitySeed,
    required this.identityPublicKey,
    required this.identitySecretKey,
    required this.pqSharingSeed,
    required this.pqSharingSecretKey,
    required this.pqSharingPublicKey,
    required this.pqIdentitySeed,
    required this.pqIdentitySecretKey,
    required this.pqIdentityPublicKey,
  });

  final Uint8List identitySeed;
  final Uint8List identityPublicKey;

  /// 64-byte libsodium Ed25519 secret key.
  final Uint8List identitySecretKey;

  /// 32-byte X-Wing seed (= secret key).
  final Uint8List pqSharingSeed;
  final Uint8List pqSharingSecretKey;

  /// 1216-byte X-Wing public key.
  final Uint8List pqSharingPublicKey;

  /// 32-byte ML-DSA-65 seed.
  final Uint8List pqIdentitySeed;

  /// 4032-byte ML-DSA-65 secret key.
  final Uint8List pqIdentitySecretKey;

  /// 1952-byte ML-DSA-65 public key.
  final Uint8List pqIdentityPublicKey;
}

AccountKeyset keysetFromSecrets(
  Uint8List identitySeed,
  Uint8List pqSharingSeed,
  Uint8List pqIdentitySeed,
) {
  final id = signingKeyPairFromSeed(identitySeed);
  final pqSh = xwingKeyPairFromSeed(pqSharingSeed);
  final pqId = mldsa65KeyPairFromSeed(pqIdentitySeed);
  return AccountKeyset(
    identitySeed: id.seed,
    identityPublicKey: id.publicKey,
    identitySecretKey: id.secretKey,
    pqSharingSeed: pqSh.seed,
    pqSharingSecretKey: pqSh.secretKey,
    pqSharingPublicKey: pqSh.publicKey,
    pqIdentitySeed: pqId.seed,
    pqIdentitySecretKey: pqId.secretKey,
    pqIdentityPublicKey: pqId.publicKey,
  );
}

/// Builds a keyset from buffers this library created, then zeroes them ([keysetFromSecrets]
/// copies every input).
AccountKeyset _fromTemporarySecrets(
  Uint8List identitySeed,
  Uint8List pqSharingSeed,
  Uint8List pqIdentitySeed,
) {
  try {
    return keysetFromSecrets(identitySeed, pqSharingSeed, pqIdentitySeed);
  } finally {
    wipe(identitySeed);
    wipe(pqSharingSeed);
    wipe(pqIdentitySeed);
  }
}

/// Generates a v4 post-quantum keyset (Ed25519 + X-Wing + ML-DSA-65).
AccountKeyset generateAccountKeyset() => _fromTemporarySecrets(
  randomBytes(32),
  randomBytes(xwingSeedBytes),
  randomBytes(mldsa65SeedBytes),
);

/// Zeroes every secret of a keyset.
void wipeAccountKeyset(AccountKeyset ks) {
  for (final secret in [
    ks.identitySeed,
    ks.identitySecretKey,
    ks.pqSharingSeed,
    ks.pqSharingSecretKey,
    ks.pqIdentitySeed,
    ks.pqIdentitySecretKey,
  ]) {
    wipe(secret);
  }
}

/// SPEC §5.1: encodes v4 (97 bytes): 0x04 || identity_seed(32) || pq_sharing_seed(32) || pq_id_seed(32).
Uint8List encodeAccountKeyset(AccountKeyset ks) => concatBytes([
  Uint8List.fromList([keysetVersion]),
  ks.identitySeed,
  ks.pqSharingSeed,
  ks.pqIdentitySeed,
]);

AccountKeyset decodeAccountKeyset(Uint8List bytes) {
  if (bytes.isEmpty) {
    fail(LisoErrorCode.malformed, 'keyset length');
  }
  if (bytes[0] != keysetVersion) {
    fail(LisoErrorCode.unsupported, 'keyset version');
  }
  if (bytes.length != keysetLength) {
    fail(LisoErrorCode.malformed, 'keyset length');
  }
  return _fromTemporarySecrets(
    bytes.sublist(1, 33),
    bytes.sublist(33, 65),
    bytes.sublist(65, 97),
  );
}
