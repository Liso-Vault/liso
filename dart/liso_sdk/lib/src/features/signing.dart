// SPDX-License-Identifier: Apache-2.0
import 'dart:convert';
import 'dart:typed_data';

import 'package:liso_crypto/liso_crypto.dart' as cr;

import '../core/errors.dart';
import '../liso.dart';

/// Detached hybrid (`ed25519+ml-dsa-65`) message signing and verification using the account's
/// Ed25519 + ML-DSA-65 identity signing keys (SPEC §17).
class SigningService {
  SigningService(this.liso);

  final Liso liso;

  static const String _beginHeader = '-----BEGIN LISO SIGNED MESSAGE-----';
  static const String _beginSig = '-----BEGIN LISO SIGNATURE-----';
  static const String _endSig = '-----END LISO SIGNATURE-----';

  /// Base64url-encoded Ed25519 public identity key for this account.
  String get publicKeyB64Url =>
      cr.toBase64Url(liso.keys.keyset.identityPublicKey);

  /// Base64url-encoded ML-DSA-65 public identity key for this account.
  String get pqPublicKeyB64Url =>
      cr.toBase64Url(liso.keys.keyset.pqIdentityPublicKey);

  /// Signs [message] with BOTH the Ed25519 and ML-DSA-65 identity keys and returns a
  /// quantum-safe armored v2 `LISO SIGNED MESSAGE` block (SPEC §17.1).
  String signText(String message) {
    final ks = liso.keys.keyset;
    final input = _v2SigningInput(
      message,
      ks.identityPublicKey,
      ks.pqIdentityPublicKey,
    );
    final sig = cr.signDetached(input, ks.identitySecretKey);
    final pqSig = cr.mldsa65Sign(
      input,
      ks.pqIdentitySecretKey,
      publicKey: ks.pqIdentityPublicKey,
    );
    final meta = jsonEncode({
      'v': 2,
      'alg': 'ed25519+ml-dsa-65',
      'signer': liso.lisoId,
      'pubkey': publicKeyB64Url,
      'pq_pubkey': pqPublicKeyB64Url,
      'sig': cr.toBase64Url(sig),
      'pq_sig': cr.toBase64Url(pqSig),
    });
    return '$_beginHeader\n$message\n$_beginSig\n$meta\n$_endSig\n';
  }

  static Uint8List _v2SigningInput(
    String message,
    Uint8List edPub,
    Uint8List pqPub,
  ) => cr.encodeTuple([
    'liso/v3/armored-sig',
    Uint8List.fromList(utf8.encode(message)),
    edPub,
    pqPub,
  ]);

  /// Verifies an armored v2 (`ed25519+ml-dsa-65`) `LISO SIGNED MESSAGE` block (SPEC §17.1).
  /// Legacy v1 blocks and any other version/algorithm are rejected as unsupported.
  static ({
    String message,
    String signer,
    String publicKey,
    String pqPublicKey,
    String alg,
    bool quantumSafe,
  })
  verifyText(
    String armored, {
    String? expectedPublicKey,
    String? expectedPqPublicKey,
  }) {
    final normalized = armored.replaceAll('\r\n', '\n');
    final hIdx = normalized.indexOf('$_beginHeader\n');
    final sIdx = normalized.lastIndexOf('\n$_beginSig\n');
    final eIdx = sIdx >= 0 ? normalized.indexOf('\n$_endSig', sIdx + 1) : -1;
    if (hIdx < 0 || sIdx < 0 || eIdx < 0 || sIdx <= hIdx || eIdx <= sIdx) {
      throw const LisoSdkException('malformed Liso signed message');
    }
    final message = normalized.substring(hIdx + _beginHeader.length + 1, sIdx);
    final metaRaw = normalized
        .substring(sIdx + _beginSig.length + 2, eIdx)
        .trim();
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
    final signer = meta['signer'] is String ? meta['signer']! as String : '';
    if (meta['v'] != 2 || meta['alg'] != 'ed25519+ml-dsa-65') {
      throw const LisoUnsupportedException('unsupported signature algorithm');
    }
    final pubStr = meta['pubkey'];
    final pqPubStr = meta['pq_pubkey'];
    final sigStr = meta['sig'];
    final pqSigStr = meta['pq_sig'];
    if (pubStr is! String ||
        pqPubStr is! String ||
        sigStr is! String ||
        pqSigStr is! String) {
      throw const LisoSdkException('missing hybrid signature fields');
    }
    final pub = _decode(pubStr, 32);
    final pqPub = _decode(pqPubStr, cr.mldsa65PublicKeyBytes);
    final sig = _decode(sigStr, 64);
    final pqSig = _decode(pqSigStr, cr.mldsa65SignatureBytes);
    if (expectedPublicKey != null && pubStr != expectedPublicKey.trim()) {
      throw const LisoSdkException(
        'signer public key does not match expected key',
      );
    }
    if (expectedPqPublicKey != null &&
        pqPubStr != expectedPqPublicKey.trim()) {
      throw const LisoSdkException(
        'signer post-quantum public key does not match expected key',
      );
    }
    final input = _v2SigningInput(message, pub, pqPub);
    final edOk = cr.verifyDetached(sig, input, pub);
    final pqOk = cr.mldsa65Verify(pqSig, input, pqPub);
    if (!edOk || !pqOk) {
      throw const LisoSdkException(
        'invalid hybrid Ed25519+ML-DSA-65 signature',
      );
    }
    return (
      message: message,
      signer: signer,
      publicKey: pubStr,
      pqPublicKey: pqPubStr,
      alg: 'ed25519+ml-dsa-65',
      quantumSafe: true,
    );
  }

  static Uint8List _decode(String b64, int length) {
    final Uint8List bytes;
    try {
      bytes = cr.fromBase64Url(b64);
    } on Object {
      throw const LisoSdkException('malformed signature encoding');
    }
    if (bytes.length != length) {
      throw const LisoSdkException('malformed signature encoding');
    }
    return bytes;
  }
}
