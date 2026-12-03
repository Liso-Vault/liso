// SPDX-License-Identifier: Apache-2.0
import 'package:liso_contracts/liso_contracts.dart';
import 'package:liso_crypto/liso_crypto.dart' as cr;

import '../core/errors.dart';
import '../core/ids.dart';
import '../liso.dart';

/// A device of this account with its enrollment checked against the identity key.
class AccountDevice {
  const AccountDevice(
    this.info, {
    required this.isThisDevice,
    required this.verified,
  });
  final DeviceInfo info;
  final bool isThisDevice;

  /// The enrollment statement verifies with the account identity key.
  final bool verified;

  bool get revoked => info.revokedAt != null;
}

/// Lists and revokes devices (PLAN §6.5).
class DeviceService {
  DeviceService(this.liso);

  final Liso liso;

  Future<List<AccountDevice>> list() async {
    final idKey = unb64(liso.account!.info.identityPubkey);
    return [
      for (final d in await liso.requireApi.devices())
        AccountDevice(
          d,
          isThisDevice: d.deviceId == liso.deviceId,
          verified:
              d.statement.accountId == liso.accountId &&
              d.statement.deviceId == d.deviceId &&
              d.statement.devicePubkey == d.devicePubkey &&
              cr.verifyDetached(
                unb64(d.identitySignature),
                signingBytes(
                  SignaturePurpose.deviceEnroll,
                  d.statement.toJson(),
                ),
                idKey,
              ),
        ),
    ];
  }

  /// Revokes another device: its socket closes at once and HTTP access ends within 5 minutes.
  /// Revoking this device signs out (wipes local data).
  Future<DeviceInfo> revoke(String deviceId) async {
    final info = await liso.requireApi.revokeDevice(deviceId);
    if (deviceId == liso.deviceId) await liso.signOut();
    return info;
  }

  /// Signs out this device: revokes it on the server (best effort) and wipes local data.
  Future<void> signOutThisDevice() async {
    try {
      if (liso.api != null) await liso.requireApi.revokeDevice(liso.deviceId);
    } on LisoSdkException {
      // offline: local wipe still happens
    }
    await liso.signOut();
  }
}
