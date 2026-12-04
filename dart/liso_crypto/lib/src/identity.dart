import 'dart:typed_data';

import 'encoding.dart';
import 'hash.dart';
import 'pq_sign.dart';

String _formatSafetyNumber(Uint8List h) => [
  for (var i = 0; i < 8; i++)
    (readU32(h, i * 4) % 100000).toString().padLeft(5, '0'),
].join(' ');

/// SPEC §9.1: 32-byte hybrid identity fingerprint binding Ed25519 + ML-DSA-65 public keys.
Uint8List identityFingerprint(
  Uint8List identityPublicKey,
  Uint8List pqIdentityPublicKey,
) {
  requireLength(identityPublicKey, 32, 'identityPublicKey');
  requireLength(
    pqIdentityPublicKey,
    mldsa65PublicKeyBytes,
    'pqIdentityPublicKey',
  );
  return sha256(
    encodeTuple([
      'liso/v3/identity-fingerprint',
      identityPublicKey,
      pqIdentityPublicKey,
    ]),
  );
}

/// SPEC §9.1: 8 groups of 5 digits over sorted hybrid identity fingerprints (order-independent).
String safetyNumberV2(
  Uint8List identityKeyA,
  Uint8List pqIdentityKeyA,
  Uint8List identityKeyB,
  Uint8List pqIdentityKeyB,
) {
  final fpA = identityFingerprint(identityKeyA, pqIdentityKeyA);
  final fpB = identityFingerprint(identityKeyB, pqIdentityKeyB);
  final aFirst = compareBytes(fpA, fpB) <= 0;
  final lo = aFirst ? fpA : fpB;
  final hi = aFirst ? fpB : fpA;
  return _formatSafetyNumber(
    sha256(encodeTuple(['liso/v3/safety-number', lo, hi])),
  );
}

/// SPEC §9.2: short Liso ID "XXXX-XXXX-XXXX-XXXX" bound to both Ed25519 and ML-DSA-65 identity keys.
String lisoId(Uint8List identityPublicKey, Uint8List pqIdentityPublicKey) {
  requireLength(identityPublicKey, 32, 'identityPublicKey');
  requireLength(
    pqIdentityPublicKey,
    mldsa65PublicKeyBytes,
    'pqIdentityPublicKey',
  );
  final h = sha256(
    encodeTuple(['liso/v3/liso-id', identityPublicKey, pqIdentityPublicKey]),
  );
  final b = toBase32(Uint8List.sublistView(h, 0, 10));
  return '${b.substring(0, 4)}-${b.substring(4, 8)}-${b.substring(8, 12)}-${b.substring(12, 16)}';
}
