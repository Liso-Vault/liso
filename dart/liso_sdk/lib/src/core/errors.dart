// SPDX-License-Identifier: Apache-2.0
import 'package:liso_contracts/liso_contracts.dart' show ErrorCode;

/// Base class of every error the SDK throws on purpose. Messages never contain secrets.
class LisoSdkException implements Exception {
  const LisoSdkException(this.message);

  final String message;

  @override
  String toString() => '$runtimeType: $message';
}

/// The server answered with a typed error (`{error: {code, message}}`).
class LisoApiException extends LisoSdkException {
  const LisoApiException({
    required this.status,
    required this.code,
    required this.wireCode,
    required String message,
    this.details,
  }) : super(message);

  /// HTTP status.
  final int status;

  /// Parsed code, or null when the server sent a code this build does not know.
  final ErrorCode? code;

  /// The code string as sent.
  final String wireCode;

  /// Code-specific details (validation issues, blocked vault ids, ...).
  final Object? details;

  @override
  String toString() => 'LisoApiException($status $wireCode): $message';
}

/// The server requires a newer client (HTTP 426 `client_outdated`).
class LisoClientOutdatedException extends LisoApiException {
  const LisoClientOutdatedException({
    required super.message,
    required this.minClientVersion,
  }) : super(
         status: 426,
         code: ErrorCode.clientOutdated,
         wireCode: 'client_outdated',
       );

  final String? minClientVersion;
}

/// This device was revoked: local data has been (or must be) wiped.
class LisoDeviceRevokedException extends LisoSdkException {
  const LisoDeviceRevokedException([super.message = 'this device was revoked']);
}

/// The network request failed before a server answer arrived (offline, DNS, TLS, timeout).
class LisoNetworkException extends LisoSdkException {
  const LisoNetworkException(super.message, [this.cause]);

  final Object? cause;
}

/// The vault is locked (no keys in memory) or no account exists yet.
class LisoLockedException extends LisoSdkException {
  const LisoLockedException([super.message = 'vault is locked']);
}

/// The call does not fit the current state (for example creating a second account).
class LisoStateException extends LisoSdkException {
  const LisoStateException(super.message);
}

/// A record, vault, file or template was not found locally.
class LisoNotFoundException extends LisoSdkException {
  const LisoNotFoundException(super.message);
}

/// A signature, grant or identity check failed: data may have been tampered with.
class LisoSecurityException extends LisoSdkException {
  const LisoSecurityException(super.message);
}

/// The server returned data older than data this device already saw (PLAN §5.4 rollback).
class LisoRollbackException extends LisoSdkException {
  const LisoRollbackException(super.message);
}

/// The feature needs a server (files, sharing, devices) but the client runs in local-only mode,
/// or the server reports the capability as off.
class LisoUnsupportedException extends LisoSdkException {
  const LisoUnsupportedException(super.message);
}

/// Wrong master password, wrong recovery phrase, wrong export passphrase.
class LisoAuthException extends LisoSdkException {
  const LisoAuthException(super.message);
}

/// Plaintext export was requested without acknowledging that it is unencrypted.
class LisoPlaintextExportException extends LisoSdkException {
  const LisoPlaintextExportException()
    : super(
        'plaintext exports are unencrypted; pass acknowledgeUnencrypted: true '
        'after warning the user',
      );
}

/// Leftover Liso 2.0 (pre-post-quantum) account or device data was found on this device and
/// has been cleared. The user should sign in or create a new account to continue.
class LisoLegacyDataClearedException extends LisoSdkException {
  const LisoLegacyDataClearedException([
    super.message =
        'Leftover Liso 2.0 data was cleared because this version requires post-quantum keys. '
        'Sign in or create a new account to continue.',
  ]);

  String get code => 'legacyDataCleared';
}
