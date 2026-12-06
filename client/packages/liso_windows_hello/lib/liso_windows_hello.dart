// SPDX-License-Identifier: AGPL-3.0-only
import 'package:flutter/services.dart';

/// Windows Hello KeyCredentials (`Windows.Security.Credentials.KeyCredentialManager`): an
/// RSA-2048 key pair in the TPM that signs only after Windows Hello verifies the user (face,
/// fingerprint or Windows Hello PIN). Liso turns the signature over a stored challenge into the
/// key that opens its biometric KEK (SPEC §4.7). Windows only; elsewhere every call reports
/// "not available".
class LisoWindowsHello {
  const LisoWindowsHello._();

  static const MethodChannel _channel = MethodChannel('liso/windows_hello');

  /// Windows Hello is set up and a TPM holds the keys.
  static Future<bool> isAvailable() async {
    try {
      return await _channel.invokeMethod<bool>('isAvailable') ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  /// Creates (or replaces) the KeyCredential [name]; shows the Windows Hello prompt.
  /// Throws [WindowsHelloException] when the user cancels or Windows refuses.
  static Future<void> create(String name) async {
    try {
      await _channel.invokeMethod<void>('create', {'name': name});
    } on PlatformException catch (e) {
      throw WindowsHelloException(_status(e.code), e.message);
    }
  }

  /// Signs [data] with the KeyCredential [name] after a Windows Hello prompt.
  /// Throws [WindowsHelloException] (`cancelled`, `not_found`, `locked`, `error`).
  static Future<Uint8List> sign(String name, Uint8List data) async {
    try {
      final sig = await _channel.invokeMethod<Uint8List>('sign', {
        'name': name,
        'data': data,
      });
      if (sig == null) {
        throw const WindowsHelloException(WindowsHelloStatus.error);
      }
      return sig;
    } on PlatformException catch (e) {
      throw WindowsHelloException(_status(e.code), e.message);
    }
  }

  /// Deletes the KeyCredential [name]; no prompt, and no error when it is missing.
  static Future<void> delete(String name) async {
    try {
      await _channel.invokeMethod<void>('delete', {'name': name});
    } on PlatformException {
      // already gone
    } on MissingPluginException {
      // not Windows
    }
  }

  static WindowsHelloStatus _status(String code) => switch (code) {
    'cancelled' => WindowsHelloStatus.cancelled,
    'not_found' => WindowsHelloStatus.notFound,
    'locked' => WindowsHelloStatus.locked,
    _ => WindowsHelloStatus.error,
  };
}

enum WindowsHelloStatus { cancelled, notFound, locked, error }

class WindowsHelloException implements Exception {
  const WindowsHelloException(this.status, [this.message]);

  final WindowsHelloStatus status;
  final String? message;

  @override
  String toString() =>
      'WindowsHelloException(${status.name}${message == null ? '' : ': $message'})';
}
