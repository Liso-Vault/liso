import 'dart:io';
import 'dart:typed_data';

import 'package:liso_legacy_v1/liso_legacy_v1.dart';
import 'package:test/test.dart';

import 'support.dart';

void main() {
  final fixtureIndex = (vectors['fixtures'] as Map).cast<String, String>();
  final wrongKey =
      LegacyV1Keys.fromMnemonic(walletVectors[1]['mnemonic'] as String).cipherKey;

  group('wrong keys never corrupt the original files', () {
    test('Hive vault dir with a wrong key: throws, originals byte-identical',
        () async {
      final dir = copyFixtureDir('hive/app_support/hive');
      addTearDown(() => dir.deleteSync(recursive: true));
      final before = hashDir(dir);
      final mtimes = {
        for (final f in dir.listSync().whereType<File>())
          f.path: f.lastModifiedSync()
      };

      await expectLater(
        const LegacyImporter().importHiveDirectory(dir.path, cipherKey: wrongKey),
        throwsA(isA<LegacyWrongKeyException>()),
      );

      expect(hashDir(dir), before);
      for (final e in mtimes.entries) {
        expect(File(e.key).lastModifiedSync(), e.value);
      }
      // No lock or temp files were created next to the originals.
      expect(dir.listSync().map((e) => e.uri.pathSegments.last).toSet(),
          before.keys.toSet());
      // And the right key still works afterwards.
      final v = await const LegacyImporter()
          .importHiveDirectory(dir.path, cipherKey: cipherKey0);
      expect(v.items, isNotEmpty);
    });

    test('committed fixtures still match the generator hashes', () {
      for (final e in fixtureIndex.entries) {
        expect(sha256Hex(fixtureBytes(e.key)), e.value, reason: e.key);
      }
    });

    test('Persistence box with a wrong static key throws and is unchanged',
        () async {
      final docs = copyFixtureDir('hive/app_documents');
      addTearDown(() => docs.deleteSync(recursive: true));
      final before = hashDir(docs);
      await expectLater(
        const LegacyImporter().unlockPersistenceBox(
            '${docs.path}/fixture_persistence.hive',
            staticKey: Uint8List(32)),
        throwsA(isA<LegacyWrongKeyException>()),
      );
      expect(hashDir(docs), before);
    });

    test('temporary copies are removed (success and failure)', () async {
      final root = Directory.systemTemp.createTempSync('liso_legacy_root_');
      final dir = copyFixtureDir('hive/app_support/hive');
      addTearDown(() {
        root.deleteSync(recursive: true);
        dir.deleteSync(recursive: true);
      });
      final imp = LegacyImporter(tempRoot: root);
      await imp.importHiveDirectory(dir.path, cipherKey: cipherKey0);
      expect(root.listSync(), isEmpty);
      await expectLater(imp.importHiveDirectory(dir.path, cipherKey: wrongKey),
          throwsA(isA<LegacyWrongKeyException>()));
      expect(root.listSync(), isEmpty);
    });

    test('.liso with a wrong mnemonic throws LegacyDecryptException', () {
      expect(
        () => const LegacyImporter().importLisoWithMnemonic(
            fixtureBytes('vault.liso'), walletVectors[2]['mnemonic'] as String),
        throwsA(isA<LegacyDecryptException>()),
      );
      expect(
        () => const LegacyImporter()
            .importLisoBytes(fixtureBytes('vault.liso'), cipherKey: wrongKey),
        throwsA(isA<LegacyDecryptException>()),
      );
    });

    test('.liso with a wrong keystore password throws', () {
      expect(
        () => const LegacyImporter().importLisoWithKeystore(
          fixtureBytes('vault.liso'),
          keystoreJson: fixture('$address0.wallet.json').readAsStringSync(),
          password: 'nope',
        ),
        throwsA(isA<LegacyKeystoreException>()),
      );
    });

    test('non-JSON input to importPlainJson throws LegacyFormatException', () {
      expect(() => const LegacyImporter().importPlainJson(fixtureBytes('vault.liso')),
          throwsA(isA<LegacyFormatException>()));
    });
  });

  group('unknown type IDs are reported, not fatal', () {
    late LegacyVault v;
    setUpAll(() {
      final bytes = fixtureBytes('hive/unknown_types/items.hive');
      v = vaultFromSnapshots(
          HiveReader.parse(bytes, boxName: 'items', key: cipherKey0));
    });

    test('known items around the unknown frames still decode', () {
      expect(v.items.map((i) => i.identifier),
          ['item-login-0001', 'item-otp-0001', 'item-note-0001']);
    });

    test('generated-layout unknown type (99) is reported with its id', () {
      final issue = v.report.unreadable.firstWhere((i) => i.typeId == 99);
      expect(issue.box, 'items');
      expect(issue.key, 1);
      expect(issue.reason, contains('Unknown type id 99'));
    });

    test('non-generated layout (98) is reported as unreadable', () {
      final issue = v.report.unreadable.firstWhere((i) => i.key == 3);
      expect(issue.typeId, 98);
      expect(issue.reason, contains('not in generated-adapter layout'));
      expect(v.report.unreadable, hasLength(2));
    });

    test('nested legacy HiveDomain (31) inside items is tolerated', () async {
      final dir = copyFixtureDir('hive/app_support/hive');
      addTearDown(() => dir.deleteSync(recursive: true));
      final vault = await const LegacyImporter()
          .importHiveDirectory(dir.path, cipherKey: cipherKey0);
      expect(vault.items.last.legacyDomainCount, 2);
    });
  });

  group('corruption handling (copies only)', () {
    test('truncated box keeps earlier frames and reports the tail', () {
      final bytes = fixtureBytes('hive/app_support/hive/items.hive');
      final cut = Uint8List.sublistView(bytes, 0, bytes.length - 10);
      final snap = HiveReader.parse(cut, boxName: 'items', key: cipherKey0);
      expect(snap.corruptTailOffset, isNotNull);
      final v = vaultFromSnapshots(snap);
      expect(v.items, isNotEmpty);
      expect(v.report.corruptTails.keys, ['items']);
    });

    test('a flipped byte mid-file stops at that frame, keeps the rest before',
        () {
      final bytes = Uint8List.fromList(
          fixtureBytes('hive/app_support/hive/items.hive'));
      bytes[bytes.length ~/ 2] ^= 0xff;
      final snap = HiveReader.parse(bytes, boxName: 'items', key: cipherKey0);
      expect(snap.corruptTailOffset, isNotNull);
      expect(snap.corruptTailOffset, lessThan(bytes.length ~/ 2 + 1));
      expect(snap.entries, isNotEmpty);
    });

    test('garbage is not mistaken for a box', () {
      expect(
          () => HiveReader.parse(Uint8List.fromList(List.filled(64, 7)),
              boxName: 'items', key: cipherKey0),
          throwsA(isA<LegacyException>()));
    });
  });
}

LegacyVault vaultFromSnapshots(HiveBoxSnapshot items) {
  HiveBoxSnapshot empty(String n) => HiveBoxSnapshot(
      boxName: n, entries: const {}, unreadable: const [], frameCount: 0);
  return LegacyImporter.vaultFromSnapshots(
      items: items, groups: empty('groups'), categories: empty('categories'));
}
