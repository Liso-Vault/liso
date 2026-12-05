// SPDX-License-Identifier: Apache-2.0
import 'dart:convert';
import 'dart:typed_data';

/// Purposes for signed statements; see `packages/contracts/src/canonical.ts`.
abstract final class SignaturePurpose {
  static const String auth = 'auth';
  static const String recoveryAuth = 'recovery_auth';
  static const String register = 'register';
  static const String deviceEnroll = 'device_enroll';
  static const String devicePossession = 'device_possession';
  static const String vaultInvite = 'vault_invite';
  static const String accountDelete = 'account_delete';
  static const String recoveryRotate = 'recovery_rotate';
  static const String pairingCode = 'pairing_code';
  static const String pairingJoin = 'pairing_join';
  static const String keyBinding = 'key_binding';
  static const String keyBindingPq = 'key_binding_pq';
  static const String accountMoved = 'account_moved';
  static const String agentApproval = 'agent_approval';

  static const List<String> all = [
    auth,
    recoveryAuth,
    register,
    deviceEnroll,
    devicePossession,
    vaultInvite,
    accountDelete,
    recoveryRotate,
    pairingCode,
    pairingJoin,
    keyBinding,
    keyBindingPq,
    accountMoved,
    agentApproval,
  ];
}

/// Canonical JSON (RFC 8785 subset): sorted keys, no whitespace, safe integers only.
/// Map entries whose value is `null` are kept; drop optional fields before calling.
String canonicalJson(Object? value) {
  if (value == null) return 'null';
  if (value is String) return jsonEncode(value);
  if (value is bool) return value ? 'true' : 'false';
  if (value is int) {
    if (value.abs() > 9007199254740991) {
      throw ArgumentError('canonicalJson: integer outside the safe range');
    }
    return value.toString();
  }
  if (value is double) {
    if (value == value.truncateToDouble() && value.abs() <= 9007199254740991) {
      return value.toInt().toString();
    }
    throw ArgumentError('canonicalJson: only safe integers allowed');
  }
  if (value is List<Object?>) return '[${value.map(canonicalJson).join(',')}]';
  if (value is Map<String, Object?>) {
    final keys = value.keys.toList()..sort();
    return '{${keys.map((k) => '${jsonEncode(k)}:${canonicalJson(value[k])}').join(',')}}';
  }
  throw ArgumentError('canonicalJson: unsupported type ${value.runtimeType}');
}

/// `"liso/v2/sig/<purpose>\n" + canonicalJson(statement)`.
String signingString(String purpose, Object? statement) {
  if (!SignaturePurpose.all.contains(purpose)) {
    throw ArgumentError('unknown signature purpose: $purpose');
  }
  return 'liso/v2/sig/$purpose\n${canonicalJson(statement)}';
}

/// UTF-8 bytes that are signed (Ed25519) or MACed (pairing code).
Uint8List signingBytes(String purpose, Object? statement) =>
    Uint8List.fromList(utf8.encode(signingString(purpose, statement)));

/// base64url without padding.
String toB64Url(List<int> bytes) => base64Url.encode(bytes).replaceAll('=', '');

/// Decodes base64url with or without padding.
Uint8List fromB64Url(String s) {
  if (!RegExp(r'^[A-Za-z0-9_-]*$').hasMatch(s)) {
    throw const FormatException('invalid base64url');
  }
  return base64Url.decode(base64Url.normalize(s));
}
