// SPDX-License-Identifier: Apache-2.0
import 'dart:convert';
import 'dart:typed_data';

import 'package:liso_crypto/liso_crypto.dart' as cr;

import '../core/errors.dart';
import '../liso.dart';

/// Detached Ed25519 message signing and verification using the account's libsodium identity
/// signing key (`SPEC.md` Ed25519).
class SigningService {
  SigningService(this.liso);

  final Liso liso;

  static const String _beginHeader = '-----BEGIN LISO SIGNED MESSAGE-----';
  static const String _beginSig = '-----BEGIN LISO SIGNATURE-----';
  static const String _endSig = '-----END LISO SIGNATURE-----';

  /// Base64url-encoded Ed25519 public identity key for this account.
  String get publicKeyB64Url => cr.toBase64Url(liso.keys.keyset.identityPublicKey);

  /// Signs [message] with this account's Ed25519 identity signing key and returns a portable
  /// armored `LISO SIGNED MESSAGE` block.
  String signText(String message) {
    final msgBytes = Uint8List.fromList(utf8.encode(message));
    final sig = cr.signDetached(msgBytes, liso.keys.keyset.identitySecretKey);
    final meta = jsonEncode({
      'v': 1,
      'alg': 'ed25519',
      'signer': liso.lisoId,
      'pubkey': publicKeyB64Url,
      'sig': cr.toBase64Url(sig),
    });
    return '$_beginHeader\n$message\n$_beginSig\n$meta\n$_endSig\n';
  }

  /// Verifies an armored `LISO SIGNED MESSAGE` block. Returns the verified signer metadata and
  /// original message text, or throws [LisoSdkException] if invalid or tampered.
  static ({String message, String signer, String publicKey}) verifyText(
    String armored, {
    String? expectedPublicKey,
  }) {
    final normalized = armored.replaceAll('\r\n', '\n');
    final hIdx = normalized.indexOf('$_beginHeader\n');
    final sIdx = normalized.lastIndexOf('\n$_beginSig\n');
    final eIdx = sIdx >= 0 ? normalized.indexOf('\n$_endSig', sIdx + 1) : -1;
    if (hIdx < 0 || sIdx < 0 || eIdx < 0 || sIdx <= hIdx || eIdx <= sIdx) {
      throw const LisoSdkException('malformed Liso signed message');
    }
    final message = normalized.substring(hIdx + _beginHeader.length + 1, sIdx);
    final metaRaw = normalized.substring(sIdx + _beginSig.length + 2, eIdx).trim();
    final Map<String, Object?> meta;
    try {
      final decoded = jsonDecode(metaRaw);
      if (decoded is! Map<String, Object?>) {
        throw const LisoSdkException('malformed signature metadata');
      }
      meta = decoded;
    } on LisoSdkException {
      rethrow;
    } on Object {
      throw const LisoSdkException('malformed signature metadata');
    }
    if (meta['v'] != 1 || meta['alg'] != 'ed25519') {
      throw const LisoSdkException('unsupported signature algorithm');
    }
    final pubStr = meta['pubkey'] as String?;
    final sigStr = meta['sig'] as String?;
    final signer = (meta['signer'] as String?) ?? '';
    if (pubStr == null || sigStr == null) {
      throw const LisoSdkException('missing signature fields');
    }
    if (expectedPublicKey != null && pubStr != expectedPublicKey.trim()) {
      throw const LisoSdkException('signer public key does not match expected key');
    }
    final Uint8List pub;
    final Uint8List sig;
    try {
      pub = cr.fromBase64Url(pubStr);
      sig = cr.fromBase64Url(sigStr);
    } on Object {
      throw const LisoSdkException('malformed signature encoding');
    }
    final ok = cr.verifyDetached(sig, Uint8List.fromList(utf8.encode(message)), pub);
    if (!ok) {
      throw const LisoSdkException('invalid Ed25519 signature');
    }
    return (message: message, signer: signer, publicKey: pubStr);
  }
}
