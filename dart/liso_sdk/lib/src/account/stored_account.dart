// SPDX-License-Identifier: Apache-2.0
import 'dart:convert';

import 'package:liso_contracts/liso_contracts.dart';

import '../store/local_store.dart';

/// What this device remembers about its account between launches (LocalStore meta
/// [StoredAccount.metaKey]). Holds only public data and wrapped keys, never plaintext secrets.
class StoredAccount {
  StoredAccount({
    required this.accountId,
    required this.deviceId,
    required this.info,
    required this.platform,
    required this.personalVaultId,
    this.serverUrl,
    this.deviceName,
    this.biometricWrappedAmk,
    this.biometricDeviceCredential = false,
  });

  factory StoredAccount.fromJson(Map<String, Object?> j) => StoredAccount(
    accountId: j['account_id']! as String,
    deviceId: j['device_id']! as String,
    info: AccountInfo.fromJson(j['info']! as Map<String, Object?>),
    platform: DevicePlatform.fromJson(j['platform']! as String),
    personalVaultId: j['personal_vault_id']! as String,
    serverUrl: j['server_url'] as String?,
    deviceName: j['device_name'] as String?,
    biometricWrappedAmk: j['biometric_wrapped_amk'] as String?,
    biometricDeviceCredential: j['biometric_device_credential'] == true,
  );

  static const String metaKey = 'account';

  final String accountId;
  final String deviceId;

  /// The account as the server last returned it (bundle, keys, version). In local-only mode it
  /// is built locally with `bundle_version` 0.
  AccountInfo info;
  final DevicePlatform platform;
  String personalVaultId;

  /// Null in local-only mode. Changes only when the account moves to another server.
  String? serverUrl;
  final String? deviceName;

  /// AMK wrapped under the device-local biometric KEK (slot `biometric`), or null.
  String? biometricWrappedAmk;

  /// The biometric slot's hardware item also opens with the device passcode (opt-in).
  bool biometricDeviceCredential;

  bool get localOnly => serverUrl == null;

  Map<String, Object?> toJson() => {
    'account_id': accountId,
    'device_id': deviceId,
    'info': info.toJson(),
    'platform': platform.toJson(),
    'personal_vault_id': personalVaultId,
    'server_url': serverUrl,
    'device_name': deviceName,
    'biometric_wrapped_amk': biometricWrappedAmk,
    'biometric_device_credential': biometricDeviceCredential,
  };

  Future<void> save(LocalStore store) =>
      store.putMeta(metaKey, jsonEncode(toJson()));

  static Future<StoredAccount?> load(LocalStore store) async {
    final s = await store.getMeta(metaKey);
    if (s == null) return null;
    return StoredAccount.fromJson(jsonDecode(s) as Map<String, Object?>);
  }
}
