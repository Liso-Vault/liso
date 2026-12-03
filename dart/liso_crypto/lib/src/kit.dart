import 'dart:typed_data';

import 'bip39.dart';
import 'encoding.dart';
import 'errors.dart';
import 'hash.dart';

const kitPrefix = 'LISO2K:';
const kitVersion = 0x01;
const kitMaxServerUrl = 1024;

class EmergencyKit {
  EmergencyKit({
    required this.accountId,
    required this.entropy,
    required this.serverUrl,
  });

  final Uint8List accountId;

  /// BIP-39 entropy of the recovery phrase (16 or 32 bytes).
  final Uint8List entropy;

  /// Sync server URL; "" means the default Liso Cloud.
  final String serverUrl;

  /// The recovery phrase for [entropy].
  String get mnemonic => entropyToMnemonic(entropy);
}

/// SPEC §13: "LISO2K:" ‖ base64url(v ‖ account_id ‖ u8 len ‖ entropy ‖ u16 len ‖ url ‖ checksum4).
String encodeEmergencyKit(EmergencyKit kit) {
  requireLength(kit.accountId, 16, 'accountId');
  if (kit.entropy.length != 16 && kit.entropy.length != 32) {
    fail(LisoErrorCode.invalidArgument, 'entropy must be 16 or 32 bytes');
  }
  final url = utf8Bytes(kit.serverUrl);
  if (url.length > kitMaxServerUrl) {
    fail(LisoErrorCode.invalidArgument, 'server URL too long');
  }
  final body = concatBytes([
    Uint8List.fromList([kitVersion]),
    kit.accountId,
    Uint8List.fromList([kit.entropy.length]),
    kit.entropy,
    u16(url.length),
    url,
  ]);
  return kitPrefix +
      toBase64Url(
        concatBytes([body, Uint8List.sublistView(sha256(body), 0, 4)]),
      );
}

EmergencyKit decodeEmergencyKit(String text) {
  final t = text.trim();
  if (!t.startsWith(kitPrefix)) {
    fail(LisoErrorCode.malformed, 'missing LISO2K: prefix');
  }
  final b = fromBase64Url(t.substring(kitPrefix.length));
  if (b.length < 1 + 16 + 1 + 16 + 2 + 4) {
    fail(LisoErrorCode.malformed, 'kit too short');
  }
  final body = Uint8List.sublistView(b, 0, b.length - 4);
  if (!bytesEqual(
    Uint8List.sublistView(sha256(body), 0, 4),
    Uint8List.sublistView(b, b.length - 4),
  )) {
    fail(LisoErrorCode.invalidChecksum, 'kit checksum');
  }
  if (body[0] != kitVersion) fail(LisoErrorCode.unsupported, 'kit version');
  final entLen = body[17];
  if (entLen != 16 && entLen != 32) {
    fail(LisoErrorCode.malformed, 'entropy length');
  }
  final urlOff = 18 + entLen;
  if (body.length < urlOff + 2) fail(LisoErrorCode.malformed, 'kit too short');
  final urlLen = readU16(body, urlOff);
  if (urlLen > kitMaxServerUrl || body.length != urlOff + 2 + urlLen) {
    fail(LisoErrorCode.malformed, 'server URL length');
  }
  return EmergencyKit(
    accountId: Uint8List.fromList(body.sublist(1, 17)),
    entropy: Uint8List.fromList(body.sublist(18, urlOff)),
    serverUrl: fromUtf8(Uint8List.sublistView(body, urlOff + 2)),
  );
}
