import 'dart:typed_data';

import 'encoding.dart';
import 'errors.dart';
import 'signing.dart';
import 'sodium_loader.dart';

const keysetVersion = 0x01;
const keysetLength = 65;

/// Random account identity (Ed25519) and sharing (X25519) keys (SPEC §5).
class AccountKeyset {
  AccountKeyset({
    required this.identitySeed,
    required this.identityPublicKey,
    required this.identitySecretKey,
    required this.sharingSecretKey,
    required this.sharingPublicKey,
  });

  final Uint8List identitySeed;
  final Uint8List identityPublicKey;

  /// 64-byte libsodium Ed25519 secret key.
  final Uint8List identitySecretKey;

  /// 32-byte X25519 secret key.
  final Uint8List sharingSecretKey;
  final Uint8List sharingPublicKey;
}

Uint8List sharingPublicKeyFromSecret(Uint8List sharingSecretKey) {
  requireLength(sharingSecretKey, 32, 'sharingSecretKey');
  return withSecureKey(
    sharingSecretKey,
    (sk) => sodium.crypto.scalarmult.base(n: sk),
  );
}

AccountKeyset keysetFromSecrets(
  Uint8List identitySeed,
  Uint8List sharingSecretKey,
) {
  final id = signingKeyPairFromSeed(identitySeed);
  return AccountKeyset(
    identitySeed: id.seed,
    identityPublicKey: id.publicKey,
    identitySecretKey: id.secretKey,
    sharingSecretKey: Uint8List.fromList(sharingSecretKey),
    sharingPublicKey: sharingPublicKeyFromSecret(sharingSecretKey),
  );
}

AccountKeyset generateAccountKeyset() =>
    keysetFromSecrets(randomBytes(32), randomBytes(32));

/// SPEC §5: v ‖ identity_seed(32) ‖ sharing_sk(32). Wrap it with slot "keyset".
Uint8List encodeAccountKeyset(AccountKeyset ks) => concatBytes([
  Uint8List.fromList([keysetVersion]),
  ks.identitySeed,
  ks.sharingSecretKey,
]);

AccountKeyset decodeAccountKeyset(Uint8List bytes) {
  if (bytes.length != keysetLength) {
    fail(LisoErrorCode.malformed, 'keyset length');
  }
  if (bytes[0] != keysetVersion) {
    fail(LisoErrorCode.unsupported, 'keyset version');
  }
  return keysetFromSecrets(
    Uint8List.fromList(bytes.sublist(1, 33)),
    Uint8List.fromList(bytes.sublist(33, 65)),
  );
}
