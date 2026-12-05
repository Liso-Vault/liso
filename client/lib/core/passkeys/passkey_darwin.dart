// SPDX-License-Identifier: AGPL-3.0-only
import 'package:flutter/services.dart';
import 'package:liso_sdk/liso_sdk.dart';

import '../secure_platform.dart';

/// iOS 18+ / macOS 15+: platform passkeys with PRF through the in-repo plugin
/// `packages/liso_passkeys_darwin` (ASAuthorization). The plugin answers `isAvailable` false on
/// older systems, where ASAuthorization has no PRF API.
class DarwinPasskeyAuthenticator implements PasskeyAuthenticator {
  DarwinPasskeyAuthenticator({required this.rpId, MethodChannel? channel})
    : _ch = channel ?? const MethodChannel('liso/passkeys');

  @override
  final String rpId;

  final MethodChannel _ch;

  @override
  Future<bool> get isAvailable async {
    try {
      return await _ch.invokeMethod<bool>('isAvailable') ?? false;
    } on Object {
      return false;
    }
  }

  static Uint8List? _bytes(Object? v) =>
      v is Uint8List && v.isNotEmpty ? Uint8List.fromList(v) : null;

  Future<Map<Object?, Object?>?> _call(
    String method,
    Map<String, Object?> args,
  ) async {
    try {
      return await BackgroundLockSuppressor.run(
        () => _ch.invokeMapMethod<Object?, Object?>(method, args),
      );
    } on PlatformException catch (e) {
      if (e.code == 'cancelled') return null;
      final extra = [
        if (e.message != null && e.message!.isNotEmpty) e.message!,
        if (e.details is String && (e.details as String).isNotEmpty)
          e.details as String,
      ].join(' — ');
      throw LisoPasskeyException(
        extra.isEmpty ? 'passkey error: ${e.code}' : 'passkey error: ${e.code} ($extra)',
      );
    } on MissingPluginException {
      throw const LisoPasskeyException('passkey error: no plugin');
    }
  }

  @override
  Future<PasskeyCreation?> create({
    required String rpId,
    required Uint8List challenge,
    required Uint8List userHandle,
    required String userName,
    required String userDisplayName,
    required Uint8List prfSalt,
    required List<Uint8List> excludeCredentialIds,
  }) async {
    final r = await _call('create', {
      'rpId': rpId,
      'challenge': challenge,
      'userId': userHandle,
      'userName': userName,
      'prfSalt': prfSalt,
      'exclude': excludeCredentialIds,
    });
    if (r == null) return null;
    final id = _bytes(r['credentialId']);
    if (id == null) throw const LisoPasskeyException('no credential id');
    final supported = r['prfSupported'];
    return PasskeyCreation(
      credentialId: id,
      prfOutput: _bytes(r['prfFirst']),
      prfEnabled: supported is bool ? supported : null,
    );
  }

  @override
  Future<PasskeyAssertion?> assertion({
    required String rpId,
    required Uint8List challenge,
    required List<PasskeyCredentialRequest> allow,
  }) async {
    if (allow.isEmpty) return null;
    final r = await _call('assert', {
      'rpId': rpId,
      'challenge': challenge,
      'allow': [
        for (final a in allow) {'id': a.credentialId, 'salt': a.prfSalt},
      ],
    });
    if (r == null) return null;
    final id = _bytes(r['credentialId']);
    if (id == null) throw const LisoPasskeyException('no credential id');
    return PasskeyAssertion(credentialId: id, prfOutput: _bytes(r['prfFirst']));
  }
}
