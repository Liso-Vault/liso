import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;

import 'bytes.dart';
import 'secp256k1.dart';

const _hardened = 0x80000000;

/// Minimal private-key-only BIP-32 matching `bip32 2.0.0` for the paths v1
/// used. Includes bip32 2.0.0's quirk of skipping to `index + 1` when a child
/// key is invalid (probability ~2^-127; kept for exactness).
class LegacyBip32Node {
  LegacyBip32Node._(this.privateKey, this.chainCode);

  factory LegacyBip32Node.fromSeed(Uint8List seed) {
    if (seed.length < 16 || seed.length > 64) {
      throw ArgumentError('Seed must be 128 to 512 bits');
    }
    final i = _hmacSha512(utf8.encode('Bitcoin seed'), seed);
    final il = Uint8List.fromList(i.sublist(0, 32));
    if (!isValidPrivateScalar(il)) throw ArgumentError('Invalid master key');
    return LegacyBip32Node._(il, Uint8List.fromList(i.sublist(32)));
  }

  final Uint8List privateKey;
  final Uint8List chainCode;

  LegacyBip32Node derive(int index) {
    final data = Uint8List(37);
    if (index >= _hardened) {
      data[0] = 0;
      data.setRange(1, 33, privateKey);
    } else {
      data.setRange(0, 33, publicKeyCompressed(privateKey));
    }
    ByteData.sublistView(data).setUint32(33, index);
    final i = _hmacSha512(chainCode, data);
    final il = i.sublist(0, 32);
    final ir = Uint8List.fromList(i.sublist(32));
    if (!isValidPrivateScalar(il)) return derive(index + 1);
    final child = (bytesToBigInt(privateKey) + bytesToBigInt(il)) % secp256k1.n;
    if (child == BigInt.zero) return derive(index + 1);
    return LegacyBip32Node._(bigIntToBytes(child, 32), ir);
  }

  /// Derives a path such as `m/44'/60'/0'/0/0`.
  LegacyBip32Node derivePath(String path) {
    if (!RegExp(r"^(m\/)?(\d+'?\/)*\d+'?$").hasMatch(path)) {
      throw ArgumentError('Expected BIP32 path');
    }
    var node = this;
    for (final part in path.split('/')) {
      if (part == 'm') continue;
      final hardened = part.endsWith("'");
      final idx = int.parse(hardened ? part.substring(0, part.length - 1) : part);
      node = node.derive(hardened ? idx + _hardened : idx);
    }
    return node;
  }

  static List<int> _hmacSha512(List<int> key, List<int> data) =>
      crypto.Hmac(crypto.sha512, key).convert(data).bytes;
}
