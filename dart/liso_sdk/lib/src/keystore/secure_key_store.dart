// SPDX-License-Identifier: Apache-2.0
import 'dart:typed_data';

/// Device-local secret storage that the app or CLI implements (PLAN §5.7).
///
/// - [write]/[read]: the device key seed and other small secrets. Flutter: Keychain / Keystore
///   (`flutter_secure_storage` or a first-party plugin). CLI: the OS keychain or
///   [FileSecureKeyStore].
/// - [writeBiometric]/[readBiometric]: a secret bound to hardware crypto and user presence
///   (Keychain `kSecAccessControlBiometryCurrentSet`, Android Keystore + BiometricPrompt
///   CryptoObject). The SDK stores only the biometric KEK there; the AMK wrapped by that KEK
///   (slot `biometric`) lives in the [LocalStore]. Implementations without hardware support
///   return false from [supportsBiometric].
/// - `allowDeviceCredential: true` (opt-in "screen lock"): the hardware-bound item also opens
///   with the device passcode / PIN / pattern (Keychain `.userPresence`, Android Keystore key
///   with `AUTH_DEVICE_CREDENTIAL | AUTH_BIOMETRIC_STRONG`). It is a separate item from the
///   biometric-only one, so callers pass the same flag to read and delete it.
/// - The PIN slot (SPEC §4.5), its failure counter and the last master-password time go through
///   [write]/[read] under `liso.quick.*` keys. Implementations should keep those this-device-only
///   and out of backups.
abstract interface class SecureKeyStore {
  Future<void> write(String key, Uint8List value);
  Future<Uint8List?> read(String key);
  Future<void> delete(String key);

  Future<bool> get supportsBiometric;

  /// Whether a hardware-bound item can also be opened with the device passcode.
  Future<bool> get supportsDeviceCredential;

  /// Stores [value] so that reading it needs a biometric check (or, with
  /// [allowDeviceCredential], a biometric or device passcode check).
  Future<void> writeBiometric(
    String key,
    Uint8List value, {
    bool allowDeviceCredential = false,
  });

  /// Shows the system prompt with [reason]; returns null if the user cancels or the
  /// biometric set changed (the key is then invalid).
  Future<Uint8List?> readBiometric(
    String key, {
    String? reason,
    bool allowDeviceCredential = false,
  });

  Future<void> deleteBiometric(
    String key, {
    bool allowDeviceCredential = false,
  });
}

/// Keeps secrets in memory only (tests, ephemeral sessions).
class InMemorySecureKeyStore implements SecureKeyStore {
  InMemorySecureKeyStore({
    this.biometricAvailable = true,
    this.deviceCredentialAvailable = true,
  });

  final bool biometricAvailable;
  final bool deviceCredentialAvailable;
  final Map<String, Uint8List> _plain = {};
  final Map<String, Uint8List> _bio = {};

  /// Keys currently held (tests).
  Iterable<String> get plainKeys => _plain.keys;
  Iterable<String> get biometricKeys => _bio.keys;

  static String _bioKey(String key, bool dc) => dc ? '$key#dc' : key;

  /// Set to false to simulate a cancelled biometric prompt.
  bool biometricApproves = true;

  @override
  Future<void> write(String key, Uint8List value) async =>
      _plain[key] = Uint8List.fromList(value);

  @override
  Future<Uint8List?> read(String key) async {
    final v = _plain[key];
    return v == null ? null : Uint8List.fromList(v);
  }

  @override
  Future<void> delete(String key) async => _plain.remove(key)?.fillRange(0, 0);

  @override
  Future<bool> get supportsBiometric async => biometricAvailable;

  @override
  Future<bool> get supportsDeviceCredential async => deviceCredentialAvailable;

  @override
  Future<void> writeBiometric(
    String key,
    Uint8List value, {
    bool allowDeviceCredential = false,
  }) async =>
      _bio[_bioKey(key, allowDeviceCredential)] = Uint8List.fromList(value);

  @override
  Future<Uint8List?> readBiometric(
    String key, {
    String? reason,
    bool allowDeviceCredential = false,
  }) async {
    if (!biometricApproves) return null;
    final v = _bio[_bioKey(key, allowDeviceCredential)];
    return v == null ? null : Uint8List.fromList(v);
  }

  @override
  Future<void> deleteBiometric(
    String key, {
    bool allowDeviceCredential = false,
  }) async => _bio.remove(_bioKey(key, allowDeviceCredential));
}
