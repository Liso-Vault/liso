// SPDX-License-Identifier: AGPL-3.0-only
// v1 migration paths 1 (in place) and 3 (file + v1 phrase) from the shared liso_legacy_v1
// fixtures (public test vectors). Fixtures are copied to a temp dir first; the originals are
// never opened (AGENTS.md: copy a v1 .hive file before opening it).
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:liso/app/config.dart';
import 'package:liso/features/migration/legacy_detect.dart';

import 'helpers.dart';

const String _fixtures = '../dart/liso_legacy_v1/test/fixtures';

Map<String, Object?> get _vectors =>
    jsonDecode(File('$_fixtures/vectors.json').readAsStringSync())
        as Map<String, Object?>;

void _copyDir(String from, String to) {
  Directory(to).createSync(recursive: true);
  for (final f in Directory(from).listSync().whereType<File>()) {
    f.copySync('$to/${f.uri.pathSegments.last}');
  }
}

void main() {
  late Directory tmp;

  setUp(
    () => tmp = Directory.systemTemp.createTempSync('liso-client-migration-'),
  );
  tearDown(() => tmp.deleteSync(recursive: true));

  test(
    'path 1: detect, read with the static key, commit, wipe the copies',
    () async {
      final hive = _vectors['hive']! as Map<String, Object?>;
      final config = AppConfig(
        apiUrl: testConfig.apiUrl,
        officialBuild: false,
        revenueCatApple: '',
        revenueCatAndroid: '',
        legacyHiveBox: hive['persistence_box_name']! as String,
        legacyHiveKey: hive['fake_static_key_base64']! as String,
      );
      final support = Directory('${tmp.path}/support');
      final docs = Directory('${tmp.path}/documents');
      _copyDir('$_fixtures/hive/app_support/hive', '${support.path}/hive');
      _copyDir('$_fixtures/hive/app_documents', docs.path);
      final before = File('$_fixtures/hive/app_support/hive/items.hive')
          .readAsBytesSync();

      expect(
        (await detectLegacyInstall(
          testConfig,
          supportDir: support,
          documentsDir: docs,
        )).found,
        isFalse,
        reason: 'FOSS builds without the v1 key never look',
      );
      final install = await detectLegacyInstall(
        config,
        supportDir: support,
        documentsDir: docs,
      );
      expect(install.found, isTrue);
      expect(install.hasPersistence, isTrue);

      final vault = await readInstalledV1(
        install: install,
        staticKeyBase64: config.legacyHiveKey,
      );
      expect(vault.items, isNotEmpty);
      expect(vault.seedItem, isNotNull);

      final liso = await openTestLiso();
      await liso.createAccount(password: testPassword);
      final plan = liso.legacy.plan(vault);
      final preview = await commitLegacy(liso, plan);
      expect(preview.items, greaterThan(0));
      expect(
        liso.items.list().length + liso.items.list(trashed: true).length,
        preview.items,
      );

      await wipeLegacyInstall(install);
      expect(
        (await detectLegacyInstall(
          config,
          supportDir: support,
          documentsDir: docs,
        )).found,
        isFalse,
      );
      expect(
        File('$_fixtures/hive/app_support/hive/items.hive').readAsBytesSync(),
        before,
      );
      await liso.close();
    },
  );

  test('path 3: .liso file with the v1 recovery phrase', () async {
    final wallets = (_vectors['wallets']! as List<Object?>)
        .cast<Map<String, Object?>>();
    final mnemonic = wallets.first['mnemonic']! as String;
    final copy = File('${tmp.path}/vault.liso')
      ..writeAsBytesSync(File('$_fixtures/vault.liso').readAsBytesSync());
    final vault = await readLisoFileWithPhrase(
      Uint8List.fromList(copy.readAsBytesSync()),
      mnemonic,
    );
    expect(vault.items, isNotEmpty);

    final liso = await openTestLiso();
    await liso.createAccount(password: testPassword);
    final preview = await commitLegacy(
      liso,
      liso.legacy.plan(vault, v1Mnemonic: mnemonic),
    );
    expect(preview.items, vault.items.length);
    await liso.close();
  });
}
