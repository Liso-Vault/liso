// SPDX-License-Identifier: Apache-2.0
import 'dart:io';

import 'package:liso_contracts/liso_contracts.dart';
import 'package:liso_packs/liso_packs.dart';
import 'package:liso_sdk/liso_sdk.dart';

/// Repository root (walks up to `packs/core-vault`).
final String repoRoot = () {
  var dir = Directory.current.absolute;
  while (true) {
    if (Directory('${dir.path}/packs/core-vault').existsSync() &&
        Directory('${dir.path}/server/sync').existsSync()) {
      return dir.path;
    }
    final parent = dir.parent;
    if (parent.path == dir.path) {
      throw StateError('repo root not found from ${Directory.current.path}');
    }
    dir = parent;
  }
}();

PackRegistry? _packs;

/// First-party packs (loaded once per isolate).
PackRegistry firstPartyPacks() => _packs ??= PackRegistry.loadBundled(
  Directory('$repoRoot/packs')
      .listSync()
      .whereType<Directory>()
      .map((d) => d.path)
      .toList()
    ..sort(),
);

/// A Liso instance on an in-memory store with cheap Argon2 parameters.
Future<Liso> openLiso({
  Uri? serverUrl,
  LocalStore? store,
  SecureKeyStore? keyStore,
  DevicePlatform platform = DevicePlatform.cli,
  String? deviceName,
  Clock clock = const SystemClock(),
  bool connectSocket = true,
  PasskeyAuthenticator? passkeyAuthenticator,
}) => Liso.open(
  LisoConfig(
    store: store ?? MemoryLocalStore(),
    keyStore: keyStore ?? InMemorySecureKeyStore(),
    serverUrl: serverUrl,
    platform: platform,
    deviceName: deviceName,
    clock: clock,
    kdf: LisoKdfConfig.testing,
    connectSocket: connectSocket,
    packs: firstPartyPacks(),
    passkeyAuthenticator: passkeyAuthenticator,
  ),
);

/// Polls [cond] until true or [timeout].
Future<void> eventually(
  bool Function() cond, {
  Duration timeout = const Duration(seconds: 15),
  String? reason,
}) async {
  final end = DateTime.now().add(timeout);
  while (!cond()) {
    if (DateTime.now().isAfter(end)) {
      throw StateError(
        'timed out waiting${reason == null ? '' : ' for $reason'}',
      );
    }
    await Future<void>.delayed(const Duration(milliseconds: 50));
  }
}
