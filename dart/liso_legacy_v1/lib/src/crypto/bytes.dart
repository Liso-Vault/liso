import 'dart:typed_data';

/// Lowercase hex without a `0x` prefix.
String bytesToHex(List<int> bytes) {
  final sb = StringBuffer();
  for (final b in bytes) {
    sb.write((b & 0xff).toRadixString(16).padLeft(2, '0'));
  }
  return sb.toString();
}

/// Decodes hex, accepting an optional `0x` prefix and odd length (left pad).
Uint8List hexToBytes(String hex) {
  var h = hex.startsWith('0x') || hex.startsWith('0X') ? hex.substring(2) : hex;
  if (h.length.isOdd) h = '0$h';
  final out = Uint8List(h.length ~/ 2);
  for (var i = 0; i < out.length; i++) {
    final v = int.tryParse(h.substring(i * 2, i * 2 + 2), radix: 16);
    if (v == null) throw FormatException('Invalid hex', hex);
    out[i] = v;
  }
  return out;
}

BigInt bytesToBigInt(List<int> bytes) {
  var result = BigInt.zero;
  for (final b in bytes) {
    result = (result << 8) | BigInt.from(b & 0xff);
  }
  return result;
}

/// Big-endian, left-padded to [length] bytes.
Uint8List bigIntToBytes(BigInt value, int length) {
  final out = Uint8List(length);
  var v = value;
  for (var i = length - 1; i >= 0; i--) {
    out[i] = (v & BigInt.from(0xff)).toInt();
    v = v >> 8;
  }
  if (v != BigInt.zero) {
    throw ArgumentError('Value does not fit in $length bytes');
  }
  return out;
}

/// Constant-time comparison for equal-length byte lists.
bool constantTimeEquals(List<int> a, List<int> b) {
  if (a.length != b.length) return false;
  var diff = 0;
  for (var i = 0; i < a.length; i++) {
    diff |= a[i] ^ b[i];
  }
  return diff == 0;
}

/// Overwrites [bytes] with zeros (best effort; Dart may hold other copies).
void wipe(Uint8List? bytes) => bytes?.fillRange(0, bytes.length, 0);
