// SPDX-License-Identifier: Apache-2.0
import 'dart:convert';
import 'dart:typed_data';

import 'package:liso_crypto/liso_crypto.dart' as cr;

import '../core/errors.dart';

/// The result of creating a WebAuthn credential for passkey unlock (SPEC §4.6).
class PasskeyCreation {
  const PasskeyCreation({
    required this.credentialId,
    this.prfOutput,
    this.prfEnabled,
  });

  /// The credential's raw id.
  final Uint8List credentialId;

  /// `prf.results.first` when the platform evaluated PRF during create (32 bytes).
  final Uint8List? prfOutput;

  /// `prf.enabled` when the platform reported it; null when unknown.
  final bool? prfEnabled;
}

/// The result of a WebAuthn assertion with the PRF extension.
class PasskeyAssertion {
  const PasskeyAssertion({required this.credentialId, this.prfOutput});

  /// The raw id of the credential the user picked.
  final Uint8List credentialId;

  /// `prf.results.first` for that credential's salt (32 bytes), or null when the authenticator
  /// returned none.
  final Uint8List? prfOutput;
}

/// One credential allowed in an assertion, with its own PRF salt (`evalByCredential`).
class PasskeyCredentialRequest {
  const PasskeyCredentialRequest({
    required this.credentialId,
    required this.prfSalt,
  });

  final Uint8List credentialId;
  final Uint8List prfSalt;
}

/// The platform WebAuthn API that passkey unlock runs on (implemented by the app: the browser's
/// `navigator.credentials`, ASAuthorization, Android Credential Manager, webauthn.dll).
///
/// Implementations create credentials with `userVerification: "required"`,
/// `residentKey: "preferred"` and the PRF extension (`eval.first = prfSalt`), and request
/// assertions with `userVerification: "required"` and PRF. They return null when the user
/// cancels and throw [LisoPasskeyException] for other failures.
abstract interface class PasskeyAuthenticator {
  /// Whether this device can create and use passkeys at all (feature detection, not a promise
  /// that the authenticator supports PRF; that is only known after [create]).
  Future<bool> get isAvailable;

  /// The relying party id new credentials are created for.
  String get rpId;

  Future<PasskeyCreation?> create({
    required String rpId,
    required Uint8List challenge,
    required Uint8List userHandle,
    required String userName,
    required String userDisplayName,
    required Uint8List prfSalt,
    required List<Uint8List> excludeCredentialIds,
  });

  Future<PasskeyAssertion?> assertion({
    required String rpId,
    required Uint8List challenge,
    required List<PasskeyCredentialRequest> allow,
  });
}

/// A passkey operation failed for a reason other than the user cancelling.
class LisoPasskeyException extends LisoSdkException {
  const LisoPasskeyException(super.message);
}

/// The authenticator created a credential (or answered an assertion) without a PRF output, so
/// it cannot unlock Liso. Nothing was stored.
class LisoPasskeyPrfUnsupportedException extends LisoPasskeyException {
  const LisoPasskeyPrfUnsupportedException()
    : super('this passkey does not support the PRF extension');
}

/// A passkey enrolled on this device for unlock.
class PasskeyInfo {
  const PasskeyInfo({
    required this.id,
    required this.label,
    required this.createdAtMs,
    required this.rpId,
  });

  /// The credential id, base64url.
  final String id;
  final String label;
  final int createdAtMs;
  final String rpId;
}

/// The stored list of passkey slots: device-local JSON in the secure store (client policy, not
/// a wire format). Each entry keeps the SPEC §4.6 slot bytes plus a label and creation time.
class PasskeySlotEntry {
  PasskeySlotEntry({
    required this.slot,
    required this.label,
    required this.createdAtMs,
  }) : parsed = cr.parsePasskeySlot(slot);

  final Uint8List slot;
  final String label;
  final int createdAtMs;
  final cr.ParsedPasskeySlot parsed;

  String get id => cr.toBase64Url(parsed.credentialId);

  PasskeyInfo get info => PasskeyInfo(
    id: id,
    label: label,
    createdAtMs: createdAtMs,
    rpId: parsed.rpId,
  );

  Map<String, Object?> toJson() => {
    'label': label,
    'created': createdAtMs,
    'slot': cr.toBase64Url(slot),
  };

  static List<PasskeySlotEntry> decodeList(Uint8List? bytes) {
    if (bytes == null || bytes.isEmpty) return [];
    try {
      final j = jsonDecode(utf8.decode(bytes));
      if (j is! Map || j['v'] != 1 || j['items'] is! List) return [];
      final out = <PasskeySlotEntry>[];
      for (final e in j['items'] as List) {
        if (e is! Map) continue;
        try {
          out.add(
            PasskeySlotEntry(
              slot: cr.fromBase64Url(e['slot'] as String),
              label: (e['label'] as String?) ?? '',
              createdAtMs: (e['created'] as num?)?.toInt() ?? 0,
            ),
          );
        } on Object {
          // skip a damaged entry
        }
      }
      return out;
    } on Object {
      return [];
    }
  }

  static Uint8List encodeList(List<PasskeySlotEntry> entries) =>
      Uint8List.fromList(
        utf8.encode(
          jsonEncode({
            'v': 1,
            'items': [for (final e in entries) e.toJson()],
          }),
        ),
      );
}
