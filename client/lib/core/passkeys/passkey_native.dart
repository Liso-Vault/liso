// SPDX-License-Identifier: AGPL-3.0-only
import 'dart:io' show Platform;

import 'package:flutter/services.dart';
import 'package:liso_crypto/liso_crypto.dart' as cr;
import 'package:liso_sdk/liso_sdk.dart';
import 'package:passkeys_platform_interface/passkeys_platform_interface.dart';
import 'package:passkeys_platform_interface/types/credential.dart';
import 'package:passkeys_platform_interface/types/pubkeycred_param.dart';
import 'package:passkeys_platform_interface/types/types.dart';

import '../secure_platform.dart';
import 'passkey_darwin.dart';
import 'passkey_errors.dart';

/// Passkey unlock on iOS/macOS ([DarwinPasskeyAuthenticator]: ASAuthorization, PRF from iOS 18 /
/// macOS 15), Android (Credential Manager with the PRF JSON extension) and Windows (webauthn.dll
/// hmac-secret/PRF) through the federated `passkeys_android` / `passkeys_windows` plugins
/// (BSD-3-Clause). Linux has no platform authenticator: no instance is created there.
PasskeyAuthenticator? createPlatformPasskeyAuthenticator({
  required String nativeRpId,
}) {
  if (Platform.isIOS || Platform.isMacOS) {
    return DarwinPasskeyAuthenticator(rpId: nativeRpId);
  }
  if (Platform.isAndroid || Platform.isWindows) {
    return NativePasskeyAuthenticator(rpId: nativeRpId);
  }
  return null;
}

/// Android and Windows, through `passkeys_platform_interface`.
class NativePasskeyAuthenticator implements PasskeyAuthenticator {
  NativePasskeyAuthenticator({required this.rpId});

  @override
  final String rpId;

  PasskeysPlatform get _p => PasskeysPlatform.instance;

  @override
  Future<bool> get isAvailable async {
    try {
      final a = await _p.getAvailability();
      return a.hasPasskeySupport;
    } on Object {
      return false;
    }
  }

  static String _b64(Uint8List b) => cr.toBase64Url(b);

  static Uint8List? _bytes(Object? v) {
    if (v is! String || v.isEmpty) return null;
    try {
      return cr.fromBase64Url(v.replaceAll('=', ''));
    } on Object {
      return null;
    }
  }

  static Map<Object?, Object?>? _prf(Map<String?, Object?>? ext) {
    final p = ext?['prf'];
    return p is Map ? p.cast<Object?, Object?>() : null;
  }

  static Uint8List? _prfFirst(Map<String?, Object?>? ext) {
    final r = _prf(ext)?['results'];
    return r is Map ? _bytes(r['first']) : null;
  }

  /// Plugin codes that mean no provider on the device can save a passkey.
  static const _noProviderCodes = {
    'android-no-create-option',
    'android-passkey-unsupported',
    'android-missing-google-sign-in',
    'android-sync-account-not-available',
  };

  Never _fail(PlatformException e, {bool creating = false}) {
    final code = e.code;
    if (code == 'domain-not-associated') {
      throw PasskeyPlatformException(PasskeyFailure.domainNotAssociated, code);
    }
    if (creating && _noProviderCodes.contains(code)) {
      throw PasskeyPlatformException(PasskeyFailure.noProvider, code);
    }
    if (creating) {
      throw PasskeyPlatformException(PasskeyFailure.createFailed, code);
    }
    throw LisoPasskeyException('passkey error: $code');
  }

  static bool _cancelled(PlatformException e) {
    if (e.code == 'cancelled' ||
        e.code == 'android-no-credential' ||
        e.code == 'no-credentials-available') {
      return true;
    }
    final detail = '${e.code} ${e.message ?? ''}';
    return detail.contains('TYPE_NOT_ALLOWED_ERROR') ||
        detail.contains('TYPE_ABORT_ERROR') ||
        detail.contains('USER_CANCELED');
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
    final RegisterResponseType r;
    try {
      r = await BackgroundLockSuppressor.run(
        () => _p.register(
          RegisterRequestType(
            challenge: _b64(challenge),
            relyingParty: RelyingPartyType(name: 'Liso', id: rpId),
            user: UserType(
              displayName: userDisplayName,
              name: userName,
              id: _b64(userHandle),
            ),
            excludeCredentials: [
              for (final id in excludeCredentialIds)
                CredentialType(
                  type: 'public-key',
                  id: _b64(id),
                  transports: [],
                ),
            ],
            authSelectionType: AuthenticatorSelectionType(
              requireResidentKey: true,
              residentKey: 'required',
              userVerification: 'required',
            ),
            pubKeyCredParams: [
              PubKeyCredParamType(type: 'public-key', alg: -7),
              PubKeyCredParamType(type: 'public-key', alg: -257),
            ],
            timeout: 120000,
            attestation: 'none',
            prf: _b64(prfSalt),
          ),
        ),
      );
    } on PlatformException catch (e) {
      if (_cancelled(e)) return null;
      _fail(e, creating: true);
    }
    final id = _bytes(r.rawId) ?? _bytes(r.id);
    if (id == null) throw const LisoPasskeyException('no credential id');
    final enabled = _prf(r.clientExtensionResults)?['enabled'];
    return PasskeyCreation(
      credentialId: id,
      prfOutput: _prfFirst(r.clientExtensionResults),
      prfEnabled: enabled is bool ? enabled : null,
    );
  }

  @override
  Future<PasskeyAssertion?> assertion({
    required String rpId,
    required Uint8List challenge,
    required List<PasskeyCredentialRequest> allow,
  }) async {
    if (allow.isEmpty) return null;
    // The platform APIs take one PRF input (`eval.first`) per request, not one per credential.
    // The SDK gives every slot on a device the same salt; any other credential is left out.
    final salt = allow.first.prfSalt;
    final same = [
      for (final a in allow)
        if (cr.bytesEqual(a.prfSalt, salt)) a,
    ];
    final AuthenticateResponseType r;
    try {
      r = await BackgroundLockSuppressor.run(
        () => _p.authenticate(
          AuthenticateRequestType(
            relyingPartyId: rpId,
            challenge: _b64(challenge),
            mediation: MediationType.Optional,
            preferImmediatelyAvailableCredentials: false,
            userVerification: 'required',
            timeout: 120000,
            allowCredentials: [
              for (final a in same)
                CredentialType(
                  type: 'public-key',
                  id: _b64(a.credentialId),
                  transports: [],
                ),
            ],
            prf: _b64(salt),
          ),
        ),
      );
    } on PlatformException catch (e) {
      if (_cancelled(e)) return null;
      _fail(e);
    }
    final id = _bytes(r.rawId) ?? _bytes(r.id);
    if (id == null) throw const LisoPasskeyException('no credential id');
    return PasskeyAssertion(
      credentialId: id,
      prfOutput: _prfFirst(r.clientExtensionResults),
    );
  }
}
