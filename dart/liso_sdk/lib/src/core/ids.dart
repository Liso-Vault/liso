// SPDX-License-Identifier: Apache-2.0
import 'dart:typed_data';

import 'package:liso_crypto/liso_crypto.dart' as cr;

/// Time source; tests pass a fake.
abstract interface class Clock {
  int nowMs();
}

class SystemClock implements Clock {
  const SystemClock();

  @override
  int nowMs() => DateTime.now().millisecondsSinceEpoch;
}

/// A clock tests can move.
class FakeClock implements Clock {
  FakeClock([int? startMs]) : _now = startMs ?? 1767225600000; // 2026-01-01

  int _now;

  @override
  int nowMs() => _now;

  void advance(Duration d) => _now += d.inMilliseconds;

  set now(int ms) => _now = ms;
}

/// RFC 9562 UUIDv7: 48-bit Unix ms timestamp, version 7, 74 random bits.
String newUuidV7({Clock clock = const SystemClock()}) {
  final ms = clock.nowMs();
  final b = cr.randomBytes(16);
  b[0] = (ms ~/ 0x10000000000) & 0xff;
  b[1] = (ms ~/ 0x100000000) & 0xff;
  b[2] = (ms ~/ 0x1000000) & 0xff;
  b[3] = (ms ~/ 0x10000) & 0xff;
  b[4] = (ms ~/ 0x100) & 0xff;
  b[5] = ms & 0xff;
  b[6] = 0x70 | (b[6] & 0x0f);
  b[8] = 0x80 | (b[8] & 0x3f);
  return cr.uuidFromBytes(b);
}

final _uuidRe = RegExp(
  r'^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$',
);

bool isUuid(String s) => _uuidRe.hasMatch(s);

Uint8List uuidBytes(String uuid) => cr.uuidToBytes(uuid);

/// base64url without padding (crypto-spec §0.2), the encoding of every binary wire field.
String b64(Uint8List bytes) => cr.toBase64Url(bytes);

/// Strict base64url decode (crypto-spec §0.2).
Uint8List unb64(String text) => cr.fromBase64Url(text);
