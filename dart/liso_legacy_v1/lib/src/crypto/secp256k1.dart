import 'dart:typed_data';

import 'package:pointycastle/api.dart' show PrivateKeyParameter;
import 'package:pointycastle/digests/keccak.dart';
import 'package:pointycastle/digests/sha256.dart';
import 'package:pointycastle/ecc/api.dart';
import 'package:pointycastle/ecc/curves/secp256k1.dart';
import 'package:pointycastle/macs/hmac.dart';
import 'package:pointycastle/signers/ecdsa_signer.dart';

import 'bytes.dart';

final ECDomainParameters secp256k1 = ECCurve_secp256k1();
final BigInt _halfOrder = secp256k1.n >> 1;
final BigInt _fieldPrime = BigInt.parse(
  'fffffffffffffffffffffffffffffffffffffffffffffffffffffffefffffc2f',
  radix: 16,
);

Uint8List keccak256(List<int> input) =>
    KeccakDigest(256).process(Uint8List.fromList(input));

bool isValidPrivateScalar(List<int> key32) {
  if (key32.length != 32) return false;
  final d = bytesToBigInt(key32);
  return d > BigInt.zero && d < secp256k1.n;
}

/// Compressed (33-byte) public key for a 32-byte private key.
Uint8List publicKeyCompressed(List<int> privateKey) =>
    (secp256k1.G * bytesToBigInt(privateKey))!.getEncoded(true);

/// Uncompressed public key without the 0x04 prefix (64 bytes).
Uint8List publicKeyUncompressed64(List<int> privateKey) =>
    Uint8List.fromList(
        (secp256k1.G * bytesToBigInt(privateKey))!.getEncoded(false).sublist(1));

/// A recoverable ECDSA signature (low-s), `v` in {27, 28}.
class EcdsaSignature {
  EcdsaSignature(this.r, this.s, this.v);

  final BigInt r;
  final BigInt s;
  final int v;

  /// `0x` ‖ r(64 hex) ‖ s(64 hex) ‖ v hex, as eth_sig_util 0.0.9 `concatSig`.
  String toRpcHex() =>
      '0x${bytesToHex(bigIntToBytes(r, 32))}'
      '${bytesToHex(bigIntToBytes(s, 32))}${v.toRadixString(16)}';

  static EcdsaSignature fromRpcHex(String hex) {
    final b = hexToBytes(hex);
    if (b.length != 65) throw const FormatException('Invalid signature length');
    var v = b[64];
    if (v < 27) v += 27;
    return EcdsaSignature(
      bytesToBigInt(b.sublist(0, 32)),
      bytesToBigInt(b.sublist(32, 64)),
      v,
    );
  }
}

/// Signs a 32-byte [hash] with RFC 6979 (HMAC-SHA256) deterministic k and
/// low-s normalization, exactly like eth_sig_util 0.0.9 `signToSignature`.
EcdsaSignature signHash(Uint8List hash, Uint8List privateKey) {
  final signer = ECDSASigner(null, HMac(SHA256Digest(), 64))
    ..init(
      true,
      PrivateKeyParameter<ECPrivateKey>(
        ECPrivateKey(bytesToBigInt(privateKey), secp256k1),
      ),
    );
  var sig = signer.generateSignature(hash) as ECSignature;
  if (sig.s.compareTo(_halfOrder) > 0) {
    sig = ECSignature(sig.r, secp256k1.n - sig.s);
  }
  final pub = publicKeyUncompressed64(privateKey);
  for (var recId = 0; recId < 2; recId++) {
    final k = recoverPublicKey(recId, sig.r, sig.s, hash);
    if (k != null && constantTimeEquals(k, pub)) {
      return EcdsaSignature(sig.r, sig.s, recId + 27);
    }
  }
  throw StateError('Could not construct a recoverable signature');
}

/// Recovers the 64-byte uncompressed public key, or null.
Uint8List? recoverPublicKey(int recId, BigInt r, BigInt s, Uint8List hash) {
  final n = secp256k1.n;
  final x = r + BigInt.from(recId ~/ 2) * n;
  if (x.compareTo(_fieldPrime) >= 0) return null;

  final enc = Uint8List(33);
  enc[0] = (recId & 1) == 1 ? 0x03 : 0x02;
  enc.setRange(1, 33, bigIntToBytes(x, 32));
  final rPoint = secp256k1.curve.decodePoint(enc);
  if (rPoint == null) return null;
  final nR = rPoint * n;
  if (nR == null || !nR.isInfinity) return null;

  final e = bytesToBigInt(hash);
  final eInv = (BigInt.zero - e) % n;
  final rInv = r.modInverse(n);
  final srInv = (rInv * s) % n;
  final eInvrInv = (rInv * eInv) % n;
  final q = (secp256k1.G * eInvrInv)! + (rPoint * srInv);
  if (q == null || q.isInfinity) return null;
  return Uint8List.fromList(q.getEncoded(false).sublist(1));
}
