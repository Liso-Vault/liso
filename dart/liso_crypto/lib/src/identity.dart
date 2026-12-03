import 'dart:typed_data';

import 'encoding.dart';
import 'hash.dart';

/// SPEC §9.1: 8 groups of 5 digits from SHA-256 over both identity keys (order-independent).
String safetyNumber(Uint8List identityKeyA, Uint8List identityKeyB) {
  requireLength(identityKeyA, 32, 'identityKeyA');
  requireLength(identityKeyB, 32, 'identityKeyB');
  final aFirst = compareBytes(identityKeyA, identityKeyB) <= 0;
  final lo = aFirst ? identityKeyA : identityKeyB;
  final hi = aFirst ? identityKeyB : identityKeyA;
  final h = sha256(encodeTuple(['liso/v2/safety-number', lo, hi]));
  return [
    for (var i = 0; i < 8; i++)
      (readU32(h, i * 4) % 100000).toString().padLeft(5, '0'),
  ].join(' ');
}

/// SPEC §9.2: short Liso ID "XXXX-XXXX-XXXX-XXXX".
String lisoId(Uint8List identityPublicKey) {
  requireLength(identityPublicKey, 32, 'identityPublicKey');
  final h = sha256(encodeTuple(['liso/v2/liso-id', identityPublicKey]));
  final b = toBase32(Uint8List.sublistView(h, 0, 10));
  return '${b.substring(0, 4)}-${b.substring(4, 8)}-${b.substring(8, 12)}-${b.substring(12, 16)}';
}
