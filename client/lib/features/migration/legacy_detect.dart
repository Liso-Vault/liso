// SPDX-License-Identifier: AGPL-3.0-only
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:liso_legacy_v1/liso_legacy_v1.dart';
import 'package:liso_sdk/liso_sdk.dart';
import 'package:path_provider/path_provider.dart';

import '../../app/config.dart';
import '../../state/providers.dart';

/// Liso 1.x files in this app's sandbox (PLAN §8.1): vault boxes in `<AppSupport>/hive/` and
/// the app-core Persistence box `<AppDocuments>/<HIVE_BOX_NAME>.hive`.
class LegacyInstall {
  const LegacyInstall({
    required this.found,
    this.hiveDirectory,
    this.persistenceBox,
  });

  static const LegacyInstall none = LegacyInstall(found: false);

  final bool found;
  final String? hiveDirectory;
  final String? persistenceBox;

  bool get hasPersistence =>
      persistenceBox != null && File(persistenceBox!).existsSync();
}

Future<LegacyInstall> detectLegacyInstall(
  AppConfig config, {
  Directory? supportDir,
  Directory? documentsDir,
}) async {
  // The web has no installed Liso 1.x files; v1 data comes in through a picked file instead.
  if (kIsWeb || !config.canMigrateInPlace) return LegacyInstall.none;
  try {
    final support = supportDir ?? await getApplicationSupportDirectory();
    final docs = documentsDir ?? await getApplicationDocumentsDirectory();
    final hive = '${support.path}/hive';
    final box = '${docs.path}/${config.legacyHiveBox.toLowerCase()}.hive';
    final found =
        File(box).existsSync() ||
        LegacyImporter.vaultBoxNames.any(
          (n) => File('$hive/$n.hive').existsSync(),
        );
    return found
        ? LegacyInstall(found: true, hiveDirectory: hive, persistenceBox: box)
        : LegacyInstall.none;
  } on Object {
    return LegacyInstall.none;
  }
}

final legacyInstallProvider = FutureProvider<LegacyInstall>((ref) async {
  final prefs = ref.read(prefsProvider);
  if (prefs.legacyMigrationDone) return LegacyInstall.none;
  return detectLegacyInstall(ref.read(appConfigProvider));
});

/// Path 1: reads the copied Persistence box with the build's static key, then the copied vault
/// boxes (all in a background isolate: scrypt, PBKDF2 and secp256k1 are slow in pure Dart).
/// The original files are never opened for writing.
Future<LegacyVault> readInstalledV1({
  required LegacyInstall install,
  required String staticKeyBase64,
}) {
  final hive = install.hiveDirectory!;
  final box = install.persistenceBox!;
  final key = base64Decode(staticKeyBase64);
  return Isolate.run(() async {
    final r = await const LegacyImporter().importInstalledApp(
      hiveDirectory: hive,
      persistenceBoxFile: box,
      staticKey: key,
    );
    r.unlock.dispose();
    return r.vault;
  });
}

/// Path 1 fallback when the Persistence box cannot be read: the v1 phrase derives the key.
Future<LegacyVault> readInstalledV1WithPhrase({
  required LegacyInstall install,
  required String v1Mnemonic,
}) {
  final hive = install.hiveDirectory!;
  return Isolate.run(() async {
    final keys = LegacyV1Keys.fromMnemonic(v1Mnemonic);
    try {
      return await const LegacyImporter().importHiveDirectory(
        hive,
        cipherKey: keys.cipherKey,
      );
    } finally {
      keys.dispose();
    }
  });
}

/// Runs slow v1 decryption on a background isolate. The web has no isolates: it runs inline
/// after one frame, so the progress indicator the caller shows is painted first.
Future<T> _background<T>(FutureOr<T> Function() job) async {
  if (!kIsWeb) return Isolate.run(job);
  await Future<void>.delayed(const Duration(milliseconds: 32));
  return job();
}

/// Path 3 readers (background isolate; inline on the web).
Future<LegacyVault> readLisoFileWithPhrase(
  Uint8List bytes,
  String v1Mnemonic,
) => _background(
  () => const LegacyImporter().importLisoWithMnemonic(bytes, v1Mnemonic),
);

Future<LegacyVault> readLisoFileWithKeystore(
  Uint8List bytes,
  String keystoreJson,
  String password,
) => _background(
  () => const LegacyImporter().importLisoWithKeystore(
    bytes,
    keystoreJson: keystoreJson,
    password: password,
  ),
);

/// Deletes the v1 files after the user confirmed everything arrived (PLAN §8.3 path 1).
Future<void> wipeLegacyInstall(LegacyInstall install) async {
  final box = install.persistenceBox;
  if (box != null) {
    for (final p in [box, box.replaceAll(RegExp(r'\.hive$'), '.lock')]) {
      final f = File(p);
      if (f.existsSync()) await f.delete();
    }
  }
  final dir = install.hiveDirectory;
  if (dir != null) {
    for (final n in [...LegacyImporter.vaultBoxNames, 'secret_persistence']) {
      for (final ext in ['hive', 'lock']) {
        final f = File('$dir/$n.$ext');
        if (f.existsSync()) await f.delete();
      }
    }
  }
}

/// Maps and writes a v1 vault (the user creates a new v2 phrase and password first; PLAN §8.5).
Future<LegacyMigrationPreview> commitLegacy(
  Liso liso,
  LegacyMigrationPlan plan, {
  String? vaultId,
}) => liso.legacy.commit(plan, vaultId: vaultId);
