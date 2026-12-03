// SPDX-License-Identifier: Apache-2.0
import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as h;
import 'package:liso_contracts/liso_contracts.dart';

import '../core/errors.dart';

const String _b32 = 'ABCDEFGHIJKLMNOPQRSTUVWXYZ234567';

/// RFC 4648 base32 decode (case-insensitive, spaces and padding ignored).
Uint8List base32Decode(String input) {
  final s = input.toUpperCase().replaceAll(RegExp(r'[\s=-]'), '');
  final out = BytesBuilder();
  var buffer = 0;
  var bits = 0;
  for (final ch in s.split('')) {
    final v = _b32.indexOf(ch);
    if (v < 0) throw const FormatException('invalid base32');
    buffer = (buffer << 5) | v;
    bits += 5;
    if (bits >= 8) {
      bits -= 8;
      out.addByte((buffer >> bits) & 0xff);
    }
  }
  return out.toBytes();
}

/// RFC 4648 base32 encode without padding.
String base32Encode(List<int> data) {
  final sb = StringBuffer();
  var buffer = 0;
  var bits = 0;
  for (final b in data) {
    buffer = (buffer << 8) | b;
    bits += 8;
    while (bits >= 5) {
      bits -= 5;
      sb.write(_b32[(buffer >> bits) & 31]);
    }
  }
  if (bits > 0) sb.write(_b32[(buffer << (5 - bits)) & 31]);
  return sb.toString();
}

h.Hash _hash(OtpAlgorithm a) => switch (a) {
  OtpAlgorithm.sha1 => h.sha1,
  OtpAlgorithm.sha256 => h.sha256,
  OtpAlgorithm.sha512 => h.sha512,
};

/// One-time codes (RFC 4226 HOTP, RFC 6238 TOTP) and `otpauth://` URIs.
abstract final class Otp {
  /// RFC 4226 HOTP value for [counter].
  static String hotpCode(
    Uint8List secret,
    int counter, {
    int digits = 6,
    OtpAlgorithm algorithm = OtpAlgorithm.sha1,
  }) {
    if (digits < 6 || digits > 10) throw ArgumentError.value(digits, 'digits');
    final msg = Uint8List(8);
    var c = counter;
    for (var i = 7; i >= 0; i--) {
      msg[i] = c & 0xff;
      c = c ~/ 256;
    }
    final mac = h.Hmac(_hash(algorithm), secret).convert(msg).bytes;
    final off = mac.last & 0x0f;
    final bin =
        ((mac[off] & 0x7f) << 24) |
        (mac[off + 1] << 16) |
        (mac[off + 2] << 8) |
        mac[off + 3];
    var mod = 1;
    for (var i = 0; i < digits; i++) {
      mod *= 10;
    }
    return (bin % mod).toString().padLeft(digits, '0');
  }

  /// RFC 6238 TOTP for [atMs] (default now).
  static String totp(TotpValue v, {int? atMs}) {
    final t = (atMs ?? DateTime.now().millisecondsSinceEpoch) ~/ 1000;
    return hotpCode(
      base32Decode(v.secret),
      t ~/ v.period,
      digits: v.digits,
      algorithm: v.algorithm,
    );
  }

  /// The upcoming RFC 6238 TOTP code for the next time step after [atMs].
  static String nextTotp(TotpValue v, {int? atMs}) {
    final base = atMs ?? DateTime.now().millisecondsSinceEpoch;
    return totp(v, atMs: base + v.period * 1000);
  }

  /// Seconds until the current TOTP code changes.
  static int secondsRemaining(TotpValue v, {int? atMs}) {
    final t = (atMs ?? DateTime.now().millisecondsSinceEpoch) ~/ 1000;
    return v.period - (t % v.period);
  }

  static String hotp(HotpValue v) => hotpCode(
    base32Decode(v.secret),
    v.counter,
    digits: v.digits,
    algorithm: v.algorithm,
  );

  /// The HOTP value with its counter advanced (save it after showing a code).
  static HotpValue nextHotp(HotpValue v) => HotpValue(
    secret: v.secret,
    algorithm: v.algorithm,
    digits: v.digits,
    counter: v.counter + 1,
  );

  /// Normalizes a user-entered secret to uppercase base32 without spaces or padding.
  static String normalizeSecret(String s) {
    final n = s.toUpperCase().replaceAll(RegExp(r'[\s=-]'), '');
    base32Decode(n);
    return n;
  }

  /// Parses `otpauth://totp/...` or `otpauth://hotp/...` (Key URI format).
  static OtpAuth parseUri(String uri) {
    final u = Uri.tryParse(uri.trim());
    if (u == null || u.scheme.toLowerCase() != 'otpauth') {
      throw const LisoSdkException('not an otpauth:// URI');
    }
    final kind = u.host.toLowerCase();
    final q = u.queryParameters;
    final secret = q['secret'];
    if (secret == null || secret.isEmpty) {
      throw const LisoSdkException('otpauth URI has no secret');
    }
    final norm = normalizeSecret(secret);
    final alg = switch ((q['algorithm'] ?? 'SHA1').toUpperCase()) {
      'SHA1' => OtpAlgorithm.sha1,
      'SHA256' => OtpAlgorithm.sha256,
      'SHA512' => OtpAlgorithm.sha512,
      final a => throw LisoSdkException('unsupported OTP algorithm $a'),
    };
    final digits = int.tryParse(q['digits'] ?? '6') ?? 6;
    if (digits < 6 || digits > 10) {
      throw const LisoSdkException('OTP digits must be 6-10');
    }
    var path = Uri.decodeComponent(u.path);
    if (path.startsWith('/')) path = path.substring(1);
    String? issuer = q['issuer'];
    String? label = path.isEmpty ? null : path;
    final colon = path.indexOf(':');
    if (colon >= 0) {
      issuer ??= path.substring(0, colon).trim();
      label = path.substring(colon + 1).trim();
    }
    if (issuer != null && issuer.isEmpty) issuer = null;
    if (label != null && label.isEmpty) label = null;
    switch (kind) {
      case 'totp':
        final period = int.tryParse(q['period'] ?? '30') ?? 30;
        if (period <= 0) {
          throw const LisoSdkException('OTP period must be positive');
        }
        return OtpAuth(
          totp: TotpValue(
            secret: norm,
            algorithm: alg,
            digits: digits,
            period: period,
            issuer: issuer,
            label: label,
          ),
          issuer: issuer,
          label: label,
        );
      case 'hotp':
        return OtpAuth(
          hotp: HotpValue(
            secret: norm,
            algorithm: alg,
            digits: digits,
            counter: int.tryParse(q['counter'] ?? '0') ?? 0,
          ),
          issuer: issuer,
          label: label,
        );
      default:
        throw LisoSdkException('unsupported otpauth type $kind');
    }
  }

  static String _alg(OtpAlgorithm a) => a.wire.toUpperCase();

  static String _labelPath(String? issuer, String? label) {
    final parts = [
      if (issuer != null && issuer.isNotEmpty) Uri.encodeComponent(issuer),
      if (label != null && label.isNotEmpty) Uri.encodeComponent(label),
    ];
    return parts.join(':');
  }

  static String formatTotpUri(TotpValue v) {
    final q = <String, String>{
      'secret': v.secret,
      'issuer': ?v.issuer,
      'algorithm': _alg(v.algorithm),
      'digits': '${v.digits}',
      'period': '${v.period}',
    };
    return 'otpauth://totp/${_labelPath(v.issuer, v.label)}?${_query(q)}';
  }

  static String formatHotpUri(HotpValue v, {String? issuer, String? label}) {
    final q = <String, String>{
      'secret': v.secret,
      'issuer': ?issuer,
      'algorithm': _alg(v.algorithm),
      'digits': '${v.digits}',
      'counter': '${v.counter}',
    };
    return 'otpauth://hotp/${_labelPath(issuer, label)}?${_query(q)}';
  }

  static String _query(Map<String, String> q) => [
    for (final e in q.entries) '${e.key}=${Uri.encodeQueryComponent(e.value)}',
  ].join('&');

  /// Parses a Google Authenticator bulk export URI (`otpauth-migration://offline?data=...`).
  /// Decodes the standard protobuf `MigrationPayload` (OtpParameters list) with zero external
  /// dependencies. Throws [LisoSdkException] if malformed or empty.
  static List<OtpAuth> parseMigrationUri(String uri) {
    final u = Uri.tryParse(uri.trim());
    if (u == null || u.scheme.toLowerCase() != 'otpauth-migration') {
      throw const LisoSdkException('not an otpauth-migration:// URI');
    }
    final dataParam = u.queryParameters['data'];
    if (dataParam == null || dataParam.isEmpty) {
      throw const LisoSdkException('otpauth-migration URI has no data');
    }
    final Uint8List bytes;
    try {
      final norm = dataParam
          .replaceAll(' ', '+')
          .replaceAll('-', '+')
          .replaceAll('_', '/');
      final pad = (4 - norm.length % 4) % 4;
      bytes = base64.decode(norm + '=' * pad);
    } on FormatException {
      throw const LisoSdkException('invalid base64 in otpauth-migration data');
    }
    final out = <OtpAuth>[];
    final r = _ProtoReader(bytes);
    while (!r.eof) {
      final tag = r.readVarint();
      final field = tag >> 3;
      final wire = tag & 0x7;
      if (field == 1 && wire == 2) {
        final msg = r.readBytes();
        final auth = _parseMigrationEntry(msg);
        if (auth != null) out.add(auth);
      } else {
        r.skip(wire);
      }
    }
    if (out.isEmpty) {
      throw const LisoSdkException('otpauth-migration payload has no entries');
    }
    return out;
  }

  static OtpAuth? _parseMigrationEntry(Uint8List msg) {
    Uint8List? secret;
    String? name;
    String? issuer;
    var algVal = 1; // SHA1
    var digitsVal = 1; // SIX
    var typeVal = 2; // TOTP
    var counter = 0;

    final r = _ProtoReader(msg);
    while (!r.eof) {
      final tag = r.readVarint();
      final field = tag >> 3;
      final wire = tag & 0x7;
      switch ((field, wire)) {
        case (1, 2):
          secret = r.readBytes();
        case (2, 2):
          name = utf8.decode(r.readBytes(), allowMalformed: true);
        case (3, 2):
          issuer = utf8.decode(r.readBytes(), allowMalformed: true);
        case (4, 0):
          algVal = r.readVarint();
        case (5, 0):
          digitsVal = r.readVarint();
        case (6, 0):
          typeVal = r.readVarint();
        case (7, 0):
          counter = r.readVarint();
        default:
          r.skip(wire);
      }
    }
    if (secret == null || secret.isEmpty) return null;
    final b32 = base32Encode(secret);
    final alg = switch (algVal) {
      2 => OtpAlgorithm.sha256,
      3 => OtpAlgorithm.sha512,
      _ => OtpAlgorithm.sha1,
    };
    final digits = digitsVal == 2 ? 8 : 6;
    var effIssuer = issuer?.trim();
    var effLabel = name?.trim();
    if (effLabel != null && effLabel.contains(':')) {
      final colon = effLabel.indexOf(':');
      final left = effLabel.substring(0, colon).trim();
      final right = effLabel.substring(colon + 1).trim();
      if ((effIssuer == null || effIssuer.isEmpty) && left.isNotEmpty) {
        effIssuer = left;
      }
      effLabel = right;
    }
    if (effIssuer != null && effIssuer.isEmpty) effIssuer = null;
    if (effLabel != null && effLabel.isEmpty) effLabel = null;
    if (typeVal == 1) {
      return OtpAuth(
        hotp: HotpValue(
          secret: b32,
          algorithm: alg,
          digits: digits,
          counter: counter,
        ),
        issuer: effIssuer,
        label: effLabel,
      );
    }
    return OtpAuth(
      totp: TotpValue(
        secret: b32,
        algorithm: alg,
        digits: digits,
        period: 30,
        issuer: effIssuer,
        label: effLabel,
      ),
      issuer: effIssuer,
      label: effLabel,
    );
  }
}

class _ProtoReader {
  _ProtoReader(this._b);
  final Uint8List _b;
  int _i = 0;

  bool get eof => _i >= _b.length;

  int readVarint() {
    var result = 0;
    var shift = 0;
    while (_i < _b.length && shift < 64) {
      final byte = _b[_i++];
      result |= (byte & 0x7f) << shift;
      if ((byte & 0x80) == 0) return result;
      shift += 7;
    }
    throw const LisoSdkException('truncated protobuf varint');
  }

  Uint8List readBytes() {
    final len = readVarint();
    if (len < 0 || _i + len > _b.length) {
      throw const LisoSdkException('truncated protobuf bytes');
    }
    final slice = Uint8List.sublistView(_b, _i, _i + len);
    _i += len;
    return slice;
  }

  void skip(int wire) {
    switch (wire) {
      case 0:
        readVarint();
      case 1:
        _skipN(8);
      case 2:
        readBytes();
      case 5:
        _skipN(4);
      default:
        throw const LisoSdkException('unsupported protobuf wire type');
    }
  }

  void _skipN(int n) {
    if (_i + n > _b.length) {
      throw const LisoSdkException('truncated protobuf field');
    }
    _i += n;
  }
}

/// Result of [Otp.parseUri]: exactly one of [totp] / [hotp].
class OtpAuth {
  const OtpAuth({this.totp, this.hotp, this.issuer, this.label});
  final TotpValue? totp;
  final HotpValue? hotp;
  final String? issuer;
  final String? label;

  bool get isTotp => totp != null;
}
