// SPDX-License-Identifier: AGPL-3.0-only
import 'dart:convert';
import 'dart:io' show Platform;

import 'package:biometric_storage/biometric_storage.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:liso_sdk/liso_sdk.dart';

import 'secure_platform.dart';
import 'web/web_key_vault_stub.dart'
    if (dart.library.js_interop) 'web/web_key_vault.dart';

/// [SecureKeyStore] on the platform keystores (PLAN §5.7).
///
/// - Plain secrets (the device key seed): Keychain / Android Keystore via flutter_secure_storage.
/// - Biometric KEK: biometric_storage, which binds the item to hardware crypto and the current
///   biometric set (iOS/macOS `kSecAccessControlBiometryCurrentSet`; Android Keystore key with
///   user authentication and a `BiometricPrompt` CryptoObject). Windows, Linux and the web
///   report no biometric support, so they unlock with the password only.
/// - Device passcode ("screen lock", opt-in): a separate biometric_storage item whose access
///   control also accepts the device passcode (iOS/macOS `.userPresence`; Android Keystore key
///   with `AUTH_DEVICE_CREDENTIAL | AUTH_BIOMETRIC_STRONG` and a short validity window, which
///   the plugin requires for device credentials).
/// - Quick-unlock state (`liso.quick.*`: the PIN slot, its failure counter, the last
///   master-password time): Keychain this-device-only items, never backed up or synced.
/// - The web has no OS keystore: plain secrets go to [WebKeyVault] (IndexedDB, encrypted under a
///   non-extractable WebCrypto key). See the README "Web" section for its limits.
class PlatformKeyStore implements SecureKeyStore {
  PlatformKeyStore({required this.promptTitle, required this.promptCancel});

  /// Localized prompt texts, resolved lazily when a biometric prompt is shown
  /// (the SDK passes its own reason when reading).
  final String Function() promptTitle;
  final String Function() promptCancel;

  /// Device-only Keychain items (not in backups, not in iCloud Keychain) for both the device
  /// key seed and quick-unlock state (K2). Release macOS builds use the modern Data Protection
  /// Keychain; unsigned debug/test builds fall back to the legacy file keychain so local runs
  /// do not fail with errSecMissingEntitlement (-34018).
  static const FlutterSecureStorage _store = FlutterSecureStorage(
    iOptions: IOSOptions(
      accessibility: KeychainAccessibility.unlocked_this_device,
    ),
    mOptions: MacOsOptions(
      usesDataProtectionKeychain: kReleaseMode,
      accessibility: KeychainAccessibility.unlocked_this_device,
    ),
  );

  static FlutterSecureStorage _storeFor(String key) => _store;

  /// Android needs a validity window for device-credential keys (no CryptoObject then). Kept
  /// short; the plugin still shows its own prompt before every read.
  static const Duration _deviceCredentialWindow = Duration(seconds: 5);

  static StorageFileInitOptions _options(bool deviceCredential) =>
      deviceCredential
      ? StorageFileInitOptions(
          androidBiometricOnly: false,
          darwinBiometricOnly: false,
          androidAuthenticationValidityDuration: _deviceCredentialWindow,
        )
      : StorageFileInitOptions();

  static bool get _biometricPlatform =>
      !kIsWeb && (Platform.isIOS || Platform.isAndroid || Platform.isMacOS);

  @override
  Future<void> write(String key, Uint8List value) => kIsWeb
      ? WebKeyVault.instance.write(key, value)
      : _storeFor(key).write(key: key, value: base64Encode(value));

  @override
  Future<Uint8List?> read(String key) async {
    if (kIsWeb) return WebKeyVault.instance.read(key);
    final v = await _storeFor(key).read(key: key);
    return v == null ? null : base64Decode(v);
  }

  @override
  Future<void> delete(String key) => kIsWeb
      ? WebKeyVault.instance.delete(key)
      : _storeFor(key).delete(key: key);

  @override
  Future<bool> get supportsBiometric async {
    if (!_biometricPlatform) return false;
    try {
      return await BiometricStorage().canAuthenticate() ==
          CanAuthenticateResponse.success;
    } on Object {
      return false;
    }
  }

  @override
  Future<bool> get supportsDeviceCredential async {
    if (!_biometricPlatform) return false;
    try {
      return await BiometricStorage().canAuthenticate(
            options: _options(true),
          ) ==
          CanAuthenticateResponse.success;
    } on Object {
      return false;
    }
  }

  PromptInfo _prompt(String? reason) {
    final title = promptTitle();
    final cancel = promptCancel();
    return PromptInfo(
      androidPromptInfo: AndroidPromptInfo(
        title: title,
        subtitle: reason,
        negativeButton: cancel,
      ),
      iosPromptInfo: IosPromptInfo(
        saveTitle: title,
        accessTitle: reason ?? title,
      ),
      macOsPromptInfo: IosPromptInfo(
        saveTitle: title,
        accessTitle: reason ?? title,
      ),
    );
  }

  /// Access options are fixed when an item is created, so the device-passcode variant is a
  /// separate item (`_dc` suffix).
  Future<BiometricStorageFile> _file(String key, bool deviceCredential) =>
      BiometricStorage().getStorage(
        key.replaceAll(RegExp('[^A-Za-z0-9_.-]'), '_') +
            (deviceCredential ? '_dc' : ''),
        options: _options(deviceCredential),
        promptInfo: _prompt(null),
      );

  @override
  Future<void> writeBiometric(
    String key,
    Uint8List value, {
    bool allowDeviceCredential = false,
  }) async {
    if (!_biometricPlatform) {
      throw UnsupportedError('no biometric storage on this platform');
    }
    await BackgroundLockSuppressor.run(() async {
      await (await _file(
        key,
        allowDeviceCredential,
      )).write(base64Encode(value), promptInfo: _prompt(null));
    });
  }

  @override
  Future<Uint8List?> readBiometric(
    String key, {
    String? reason,
    bool allowDeviceCredential = false,
  }) async {
    if (!_biometricPlatform) return null;
    try {
      final v = await BackgroundLockSuppressor.run(
        () async => (await _file(
          key,
          allowDeviceCredential,
        )).read(promptInfo: _prompt(reason)),
      );
      return v == null ? null : base64Decode(v);
    } on AuthException {
      return null; // cancelled, locked out or the biometric set changed
    } on PlatformException catch (e) {
      // iOS Keychain returns errSecInteractionNotAllowed (-25308) when a biometric read runs
      // while the app is not yet active (e.g. during resume/transition); treat as cancelled so
      // the user can retry Face ID instead of seeing a raw SecurityError toast.
      if (e.code == 'SecurityError' ||
          (e.message?.contains('-25308') ?? false)) {
        return null;
      }
      rethrow;
    }
  }

  @override
  Future<void> deleteBiometric(
    String key, {
    bool allowDeviceCredential = false,
  }) async {
    if (!_biometricPlatform) return;
    try {
      await (await _file(
        key,
        allowDeviceCredential,
      )).delete(promptInfo: _prompt(null));
    } on Object {
      // nothing stored
    }
  }
}
