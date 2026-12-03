import 'dart:convert';
import 'dart:typed_data';

import 'errors.dart';

Uint8List utf8Bytes(String text) => Uint8List.fromList(utf8.encode(text));

String fromUtf8(Uint8List bytes) {
  try {
    return utf8.decode(bytes);
  } on FormatException {
    fail(LisoErrorCode.malformed, 'invalid UTF-8');
  }
}

Uint8List concatBytes(List<Uint8List> parts) {
  final b = BytesBuilder(copy: false);
  for (final p in parts) {
    b.add(p);
  }
  return b.toBytes();
}

/// Constant-time equality.
bool bytesEqual(Uint8List a, Uint8List b) {
  if (a.length != b.length) return false;
  var diff = 0;
  for (var i = 0; i < a.length; i++) {
    diff |= a[i] ^ b[i];
  }
  return diff == 0;
}

/// Lexicographic byte comparison.
int compareBytes(Uint8List a, Uint8List b) {
  final n = a.length < b.length ? a.length : b.length;
  for (var i = 0; i < n; i++) {
    final d = a[i] - b[i];
    if (d != 0) return d;
  }
  return a.length - b.length;
}

// ---------------------------------------------------------------- integers (big-endian)

Uint8List u8(int value) {
  if (value < 0 || value > 0xff) {
    fail(LisoErrorCode.invalidArgument, 'u8 range');
  }
  return Uint8List.fromList([value]);
}

Uint8List u16(int value) {
  if (value < 0 || value > 0xffff) {
    fail(LisoErrorCode.invalidArgument, 'u16 range');
  }
  return Uint8List.fromList([value >> 8, value & 0xff]);
}

Uint8List u32(int value) {
  if (value < 0 || value > 0xffffffff) {
    fail(LisoErrorCode.invalidArgument, 'u32 range');
  }
  return Uint8List.fromList([
    (value >> 24) & 0xff,
    (value >> 16) & 0xff,
    (value >> 8) & 0xff,
    value & 0xff,
  ]);
}

/// u64 big-endian from a non-negative int (web-safe up to 2^53).
Uint8List u64(int value) {
  if (value < 0) fail(LisoErrorCode.invalidArgument, 'u64 range');
  final hi = value ~/ 0x100000000;
  final lo = value % 0x100000000;
  return concatBytes([u32(hi), u32(lo)]);
}

/// u64 big-endian from a BigInt in [0, 2^64).
Uint8List u64Big(BigInt value) {
  if (value.isNegative || value.bitLength > 64) {
    fail(LisoErrorCode.invalidArgument, 'u64 range');
  }
  final out = Uint8List(8);
  var v = value;
  for (var i = 7; i >= 0; i--) {
    out[i] = (v & BigInt.from(0xff)).toInt();
    v = v >> 8;
  }
  return out;
}

int readU16(Uint8List b, int offset) => (b[offset] << 8) | b[offset + 1];

int readU32(Uint8List b, int offset) =>
    (b[offset] * 0x1000000) +
    (b[offset + 1] << 16) +
    (b[offset + 2] << 8) +
    b[offset + 3];

// ---------------------------------------------------------------- canonical tuple

/// Canonical length-prefixed tuple (SPEC §0.4). Elements are [String] (UTF-8)
/// or [Uint8List]; encode integers with [u8]/[u32]/[u64] first.
Uint8List encodeTuple(List<Object> parts) {
  final b = BytesBuilder(copy: false);
  for (final p in parts) {
    final Uint8List e;
    if (p is String) {
      e = utf8Bytes(p);
    } else if (p is Uint8List) {
      e = p;
    } else {
      fail(
        LisoErrorCode.invalidArgument,
        'tuple elements must be String or Uint8List',
      );
    }
    b.add(u32(e.length));
    b.add(e);
  }
  return b.toBytes();
}

// ---------------------------------------------------------------- hex

const _hexDigits = '0123456789abcdef';

String toHex(Uint8List bytes) {
  final sb = StringBuffer();
  for (final b in bytes) {
    sb
      ..write(_hexDigits[b >> 4])
      ..write(_hexDigits[b & 15]);
  }
  return sb.toString();
}

Uint8List fromHex(String hex) {
  if (hex.length.isOdd || !RegExp(r'^[0-9a-fA-F]*$').hasMatch(hex)) {
    fail(LisoErrorCode.malformed, 'invalid hex');
  }
  final out = Uint8List(hex.length ~/ 2);
  for (var i = 0; i < out.length; i++) {
    out[i] = int.parse(hex.substring(i * 2, i * 2 + 2), radix: 16);
  }
  return out;
}

// ---------------------------------------------------------------- base64url (no padding)

const _b64url =
    'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_';

String toBase64Url(Uint8List bytes) =>
    base64Url.encode(bytes).replaceAll('=', '');

/// Strict decoder: rejects padding, whitespace, foreign characters and non-zero trailing bits.
Uint8List fromBase64Url(String text) {
  if (text.length % 4 == 1) {
    fail(LisoErrorCode.malformed, 'invalid base64url length');
  }
  final out = Uint8List(text.length * 6 ~/ 8);
  var acc = 0;
  var bits = 0;
  var o = 0;
  for (var i = 0; i < text.length; i++) {
    final v = _b64url.indexOf(text[i]);
    if (v < 0) fail(LisoErrorCode.malformed, 'invalid base64url character');
    acc = ((acc << 6) | v) & 0xffffff;
    bits += 6;
    if (bits >= 8) {
      bits -= 8;
      out[o++] = (acc >> bits) & 0xff;
    }
  }
  if (bits > 0 && (acc & ((1 << bits) - 1)) != 0) {
    fail(LisoErrorCode.malformed, 'non-canonical base64url');
  }
  return out;
}

// ---------------------------------------------------------------- base32 (RFC 4648, no padding)

const _b32 = 'ABCDEFGHIJKLMNOPQRSTUVWXYZ234567';

String toBase32(Uint8List bytes) {
  final sb = StringBuffer();
  var acc = 0;
  var bits = 0;
  for (final b in bytes) {
    acc = ((acc << 8) | b) & 0xffff;
    bits += 8;
    while (bits >= 5) {
      bits -= 5;
      sb.write(_b32[(acc >> bits) & 31]);
    }
  }
  if (bits > 0) sb.write(_b32[(acc << (5 - bits)) & 31]);
  return sb.toString();
}

// ---------------------------------------------------------------- UUID

final _uuidRe = RegExp(
  r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$',
);

/// Parses a canonical UUID string (any case) into 16 bytes.
Uint8List uuidToBytes(String uuid) {
  if (!_uuidRe.hasMatch(uuid)) fail(LisoErrorCode.malformed, 'invalid UUID');
  return fromHex(uuid.replaceAll('-', ''));
}

/// Formats 16 bytes as a lowercase canonical UUID string.
String uuidFromBytes(Uint8List bytes) {
  if (bytes.length != 16) {
    fail(LisoErrorCode.invalidArgument, 'UUID must be 16 bytes');
  }
  final h = toHex(bytes);
  return '${h.substring(0, 8)}-${h.substring(8, 12)}-${h.substring(12, 16)}-${h.substring(16, 20)}-${h.substring(20)}';
}

void requireLength(Uint8List bytes, int length, String name) {
  if (bytes.length != length) {
    fail(LisoErrorCode.invalidArgument, '$name must be $length bytes');
  }
}

bool isAscii(String s) => s.codeUnits.every((c) => c < 0x80);

/// Printable ASCII (0x21..0x7e), length in [min, max].
bool isPrintableAscii(String s, int min, int max) =>
    s.length >= min &&
    s.length <= max &&
    s.codeUnits.every((c) => c >= 0x21 && c <= 0x7e);
