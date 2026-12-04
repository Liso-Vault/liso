import 'dart:typed_data';

import 'package:sodium/sodium_sumo.dart' show KemEncResult, SodiumException;

import 'aead.dart';
import 'encoding.dart';
import 'errors.dart';
import 'hash.dart';
import 'sodium_loader.dart';

const xwingSeedBytes = 32;
const xwingPublicKeyBytes = 1216;
const xwingSecretKeyBytes = 32;
const xwingCiphertextBytes = 1120;
const xwingSharedSecretBytes = 32;

const sealPqVersion = 0x02;
const sealPqAlgXwing = 0x01;
const sealPqOverhead = 2 + xwingCiphertextBytes + 24 + 16; // 1162 bytes
const _sealPqHkdfInfo = 'liso/v2/seal-pq/aead-key';
final _emptyAd = Uint8List(0);

class XWingKeyPair {
  XWingKeyPair({
    required this.seed,
    required this.publicKey,
    required this.secretKey,
  });

  final Uint8List seed;
  final Uint8List publicKey;
  final Uint8List secretKey;
}

void _assertXwingPrimitive() {
  if (sodium.crypto.kem.primitive != 'xwing') {
    fail(
      LisoErrorCode.unsupported,
      'libsodium KEM primitive is ${sodium.crypto.kem.primitive}, expected xwing',
    );
  }
}

/// Derives an X-Wing (X25519 + ML-KEM-768) keypair from a 32-byte seed.
XWingKeyPair xwingKeyPairFromSeed(Uint8List seed) {
  requireLength(seed, xwingSeedBytes, 'seed');
  _assertXwingPrimitive();
  return withSecureKey(seed, (s) {
    final kp = sodium.crypto.kem.seedKeyPair(s);
    try {
      return XWingKeyPair(
        seed: Uint8List.fromList(seed),
        publicKey: Uint8List.fromList(kp.publicKey),
        secretKey: kp.secretKey.extractBytes(),
      );
    } finally {
      kp.dispose();
    }
  });
}

/// Generates a fresh random X-Wing keypair.
XWingKeyPair generateXWingKeyPair() =>
    xwingKeyPairFromSeed(randomBytes(xwingSeedBytes));

Uint8List _sealPqAad(
  Uint8List header,
  Uint8List recipientPublicKey,
  Uint8List kemCiphertext,
  Uint8List contextAd,
) => encodeTuple([
  'liso/v2/seal-pq',
  header,
  recipientPublicKey,
  kemCiphertext,
  contextAd,
]);

/// Hybrid post-quantum anonymous sealed box (SPEC §8.1.2).
Uint8List sealBoxPq(
  Uint8List message,
  Uint8List recipientPublicKey, {
  Uint8List? contextAd,
}) {
  requireLength(recipientPublicKey, xwingPublicKeyBytes, 'recipientPublicKey');
  _assertXwingPrimitive();
  final header = Uint8List.fromList([sealPqVersion, sealPqAlgXwing]);
  final KemEncResult enc;
  try {
    enc = sodium.crypto.kem.enc(publicKey: recipientPublicKey);
  } on Object {
    // libsodium rejects a 1216-byte key whose ML-KEM half isn't a valid encapsulation key
    // (SodiumException on FFI; the JS binding can surface a different type).
    fail(
      LisoErrorCode.invalidArgument,
      'recipientPublicKey is not a valid X-Wing key',
    );
  }
  Uint8List? ssBytes;
  Uint8List? aeadKey;
  try {
    ssBytes = enc.sharedSecret.extractBytes();
    aeadKey = hkdfSha256(ssBytes, _sealPqHkdfInfo);
    final nonce = newNonce();
    final aad = _sealPqAad(
      header,
      recipientPublicKey,
      enc.ciphertext,
      contextAd ?? _emptyAd,
    );
    final ctTag = aeadEncrypt(aeadKey, nonce, message, aad);
    return concatBytes([header, enc.ciphertext, nonce, ctTag]);
  } finally {
    enc.sharedSecret.dispose();
    if (ssBytes != null) wipe(ssBytes);
    if (aeadKey != null) wipe(aeadKey);
  }
}

/// Opens a SPEC §8.1.2 `SealPQ` box; throws `malformed`, `unsupported`, or `auth_failed`.
Uint8List openSealedBoxPq(
  Uint8List sealed,
  Uint8List recipientPublicKey,
  Uint8List recipientSecretKey, {
  Uint8List? contextAd,
}) {
  requireLength(recipientPublicKey, xwingPublicKeyBytes, 'recipientPublicKey');
  requireLength(recipientSecretKey, xwingSecretKeyBytes, 'recipientSecretKey');
  if (sealed.length < 2) {
    fail(LisoErrorCode.malformed, 'sealed PQ box too short');
  }
  if (sealed[0] != sealPqVersion || sealed[1] != sealPqAlgXwing) {
    fail(LisoErrorCode.unsupported, 'sealed PQ version or algorithm');
  }
  if (sealed.length < sealPqOverhead) {
    fail(LisoErrorCode.malformed, 'sealed PQ box truncated');
  }
  _assertXwingPrimitive();

  final header = Uint8List.sublistView(sealed, 0, 2);
  final kemCt = Uint8List.sublistView(sealed, 2, 2 + xwingCiphertextBytes);
  final nonce = Uint8List.sublistView(
    sealed,
    2 + xwingCiphertextBytes,
    2 + xwingCiphertextBytes + 24,
  );
  final ctTag = Uint8List.sublistView(sealed, 2 + xwingCiphertextBytes + 24);

  Uint8List? ssBytes;
  Uint8List? aeadKey;
  try {
    final ss = withSecureKey(recipientSecretKey, (sk) {
      final decSs = sodium.crypto.kem.dec(ciphertext: kemCt, secretKey: sk);
      try {
        return decSs.extractBytes();
      } finally {
        decSs.dispose();
      }
    });
    ssBytes = ss;
    final key = hkdfSha256(ss, _sealPqHkdfInfo);
    aeadKey = key;
    final aad = _sealPqAad(
      header,
      recipientPublicKey,
      kemCt,
      contextAd ?? _emptyAd,
    );
    return aeadDecrypt(key, nonce, ctTag, aad);
  } on SodiumException {
    fail(LisoErrorCode.authFailed, 'KEM decapsulation failed');
  } finally {
    if (ssBytes != null) wipe(ssBytes);
    if (aeadKey != null) wipe(aeadKey);
  }
}
