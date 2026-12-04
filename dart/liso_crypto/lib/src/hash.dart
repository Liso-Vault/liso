import 'dart:typed_data';

import 'package:crypto/crypto.dart' as c;

import 'encoding.dart';
import 'errors.dart';

Uint8List sha256(Uint8List data) =>
    Uint8List.fromList(c.sha256.convert(data).bytes);

Uint8List hmacSha256(Uint8List key, Uint8List data) =>
    Uint8List.fromList(c.Hmac(c.sha256, key).convert(data).bytes);

Uint8List hmacSha512(Uint8List key, Uint8List data) =>
    Uint8List.fromList(c.Hmac(c.sha512, key).convert(data).bytes);

/// RFC 5869 HKDF-SHA256. An empty salt means 32 zero bytes, per the RFC.
Uint8List hkdfSha256(
  Uint8List ikm,
  Object info, {
  int length = 32,
  Uint8List? salt,
}) {
  if (length < 1 || length > 255 * 32) {
    fail(LisoErrorCode.invalidArgument, 'HKDF length');
  }
  final infoBytes = info is String
      ? utf8Bytes(info)
      : info is Uint8List
      ? info
      : fail(LisoErrorCode.invalidArgument, 'info must be String or Uint8List');
  final s = (salt == null || salt.isEmpty) ? Uint8List(32) : salt;
  final prk = hmacSha256(s, ikm);
  try {
    final out = BytesBuilder(copy: false);
    var t = Uint8List(0);
    for (var i = 1; out.length < length; i++) {
      t = hmacSha256(
        prk,
        concatBytes([
          t,
          infoBytes,
          Uint8List.fromList([i]),
        ]),
      );
      out.add(t);
    }
    return Uint8List.sublistView(out.toBytes(), 0, length);
  } finally {
    prk.fillRange(0, prk.length, 0);
  }
}

/// PBKDF2-HMAC-SHA512 (RFC 8018), used by BIP-39.
Uint8List pbkdf2HmacSha512(
  Uint8List password,
  Uint8List salt,
  int iterations,
  int length,
) {
  final hmac = c.Hmac(c.sha512, password);
  final out = BytesBuilder(copy: false);
  for (var block = 1; out.length < length; block++) {
    var u = Uint8List.fromList(
      hmac.convert(concatBytes([salt, u32(block)])).bytes,
    );
    final t = Uint8List.fromList(u);
    for (var i = 1; i < iterations; i++) {
      u = Uint8List.fromList(hmac.convert(u).bytes);
      for (var j = 0; j < t.length; j++) {
        t[j] ^= u[j];
      }
    }
    out.add(t);
  }
  return Uint8List.sublistView(out.toBytes(), 0, length);
}
