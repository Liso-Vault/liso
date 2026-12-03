import 'dart:io';

import 'package:liso_legacy_v1/liso_legacy_v1.dart';
import 'package:test/test.dart';

import 'support.dart';

const importer = LegacyImporter();

List<Map<String, dynamic>> jsonList(String key) =>
    (vaultJson[key] as List).cast<Map<String, dynamic>>();

/// Asserts 100% field fidelity: the model re-serialized in v1's own toJson
/// shape equals the source JSON exactly, for every item, group and category.
void expectFullFidelity(LegacyVault v, {bool expectVaultMeta = true}) {
  expect(v.items.map((i) => i.toV1Json()).toList(), jsonList('items'));
  expect(v.groups.map((g) => g.toV1Json()).toList(), jsonList('groups'));
  expect(v.categories.map((c) => c.toV1Json()).toList(), jsonList('categories'));
  if (expectVaultMeta) {
    expect(v.version, 1);
    expect(v.metadata!.toV1Json(), vaultJson['metadata']);
  }
  expect(v.report.unreadable, isEmpty);
}

void main() {
  group('file imports', () {
    test('vault.liso + cipherKey', () {
      final v = importer.importLisoBytes(fixtureBytes('vault.liso'),
          cipherKey: cipherKey0);
      expect(v.source, LegacySource.lisoFile);
      expectFullFidelity(v);
    });

    test('.liso export + v1 mnemonic', () {
      final v = importer.importLisoWithMnemonic(
          fixtureBytes('$exportBase.liso'), w0['mnemonic'] as String);
      expectFullFidelity(v);
    });

    test('.liso export + .wallet.json + password', () {
      final v = importer.importLisoWithKeystore(
        fixtureBytes('$exportBase.liso'),
        keystoreJson: fixture('$address0.wallet.json').readAsStringSync(),
        password: 'test-password',
      );
      expectFullFidelity(v);
    });

    test('plaintext .json export', () {
      final v = importer.importPlainJson(fixtureBytes('$exportBase.json'));
      expect(v.source, LegacySource.plainJson);
      expectFullFidelity(v);
    });

    test('persistence map is discarded', () {
      final v = importer.importPlainJson(fixtureBytes('$exportBase.json'));
      expect(v.report.discardedPersistenceKeys,
          (vaultJson['persistence'] as Map).length);
      final serialized = v.toV1JsonString();
      expect(serialized, isNot(contains('persistence')));
      expect(serialized, isNot(contains('FAKE-must-be-discarded')));
      expect(serialized, isNot(contains('FAKEACCESSKEY')));
      expect(serialized, isNot(contains('FAKE.jwt.token')));
    });

    test('detectFileKind', () {
      expect(LegacyImporter.detectFileKind(fixtureBytes('$exportBase.json')),
          LegacyFileKind.plainVaultJson);
      expect(LegacyImporter.detectFileKind(fixtureBytes('$address0.wallet.json')),
          LegacyFileKind.keystore);
      expect(LegacyImporter.detectFileKind(fixtureBytes('vault.liso')),
          LegacyFileKind.encrypted);
      expect(LegacyImporter.detectFileKind(fixtureBytes('cipher_tool.txt')),
          LegacyFileKind.cipherToolText);
      expect(LegacyImporter.detectFileKind(fixtureBytes('attachments/photo.png')),
          LegacyFileKind.unknown);
    });
  });

  group('typed values (all 24 field types)', () {
    late LegacyVault v;
    setUpAll(() => v = importer.importLisoBytes(fixtureBytes('vault.liso'),
        cipherKey: cipherKey0));

    test('the all-types item covers every LegacyFieldType', () {
      final item = v.items.firstWhere((i) => i.identifier == 'item-alltypes-0001');
      final types = item.fields.map((f) => f.type).toSet();
      expect(types, LegacyFieldType.values.toSet()..remove(LegacyFieldType.unknown));
      expect(types, hasLength(24));
    });

    test('every field type parses to its typed value', () {
      final item = v.items.firstWhere((i) => i.identifier == 'item-alltypes-0001');
      LegacyFieldValue val(String id) => item.field(id)!.value;

      expect(item.fields.first.value, isA<LegacySectionValue>()
          .having((s) => s.title, 'title', 'Section A'));
      expect(val('seed2'), isA<LegacySeedValue>()
          .having((s) => s.words.length, 'words', 12));
      expect(val('text'), isA<LegacyTextValue>()
          .having((t) => t.text, 'text', 'Hello, world'));
      expect(val('area'), isA<LegacyTextValue>()
          .having((t) => t.text, 'text', 'multi\nline\ntext'));
      expect(val('rich'), isA<LegacyRichTextValue>()
          .having((r) => r.plainText, 'plain', 'plain\n'));
      expect(val('addr'), isA<LegacyAddressValue>()
          .having((a) => a.city, 'city', 'Cupertino')
          .having((a) => a.country, 'country', 'US')
          .having((a) => a.street2, 'street2', ''));
      expect(val('date'), isA<LegacyDateValue>()
          .having((d) => d.iso, 'iso', '2026-12-01'));
      expect(val('time'), isA<LegacyUnstoredValue>());
      expect(val('datetime'), isA<LegacyUnstoredValue>());
      expect(val('coords'), isA<LegacyUnstoredValue>());
      expect(val('phone'), isA<LegacyTextValue>()
          .having((t) => t.type, 'type', LegacyFieldType.phone));
      expect(val('email'), isA<LegacyTextValue>()
          .having((t) => t.text, 'text', 'a@b.co'));
      expect(val('url'), isA<LegacyTextValue>()
          .having((t) => t.type, 'type', LegacyFieldType.url));
      expect(val('password'), isA<LegacyTextValue>()
          .having((t) => t.isSecret, 'secret', isTrue));
      expect(val('totp'), isA<LegacyTextValue>()
          .having((t) => t.isSecret, 'secret', isTrue));
      expect(val('pin'), isA<LegacyTextValue>()
          .having((t) => t.text, 'text', '0042'));
      expect(val('choice'), isA<LegacyChoicesValue>()
          .having((c) => c.selected, 'selected', 'b')
          .having((c) => c.selectedName, 'name', 'Option B')
          .having((c) => c.options.length, 'options', 2));
      expect(item.fields.where((f) => f.type == LegacyFieldType.divider).single.value,
          isA<LegacyLayoutValue>());
      expect(item.fields.where((f) => f.type == LegacyFieldType.spacer).single.value,
          isA<LegacyLayoutValue>());
      expect(val('tags'), isA<LegacyTagsValue>());
      expect(val('number'), isA<LegacyNumberValue>()
          .having((n) => n.value, 'value', 3.14159));
      expect(val('passport'), isA<LegacyTextValue>()
          .having((t) => t.type, 'type', LegacyFieldType.passport));
      expect(val('toggle'), isA<LegacyToggleValue>()
          .having((t) => t.value, 'value', isTrue));
      expect(val('slider'), isA<LegacySliderValue>()
          .having((s) => s.value, 'value', 42.5)
          .having((s) => s.min, 'min', 0)
          .having((s) => s.max, 'max', 100));
    });

    test('rich text Quill delta keeps the original string and ops', () {
      final note = v.items.firstWhere((i) => i.identifier == 'item-note-0001');
      final rt = note.field('note')!.value as LegacyRichTextValue;
      expect(rt.isValidDelta, isTrue);
      expect(rt.deltaJson, note.field('note')!.rawValue);
      expect(rt.ops, hasLength(10));
      expect(rt.plainText, contains('Keep this offline.'));
    });

    test('address extra map and dd/MM/yyyy dates', () {
      final id = v.items.firstWhere((i) => i.identifier == 'item-identity-0001');
      final a = id.field('address')!.value as LegacyAddressValue;
      expect([a.street1, a.street2, a.city, a.state, a.zip, a.country],
          ['123 Rizal Ave', 'Unit 4B', 'Makati', 'Metro Manila', '1200', 'PH']);
      final d = id.field('birth_date')!.value as LegacyDateValue;
      expect(d.date, DateTime.utc(1990, 3, 15));
      final leap = v.items
          .firstWhere((i) => i.identifier == 'item-passport-0001')
          .field('issued')!
          .value as LegacyDateValue;
      expect(leap.iso, '2024-02-29');
      expect(LegacyDateValue.parse('31/02/2024').isValid, isFalse);
    });

    test('OTP item config (slider "30.0", sha256, google false)', () {
      final otp = v.items.firstWhere((i) => i.category == 'otp').otpConfig!;
      expect(otp.secret, 'GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ');
      expect(otp.interval, 30);
      expect(otp.digits, 8);
      expect(otp.algorithm, 'sha256');
      expect(otp.google, isFalse);
      expect(otp.toString(), isNot(contains(otp.secret)));
    });

    test('seed item, item states, groups, categories', () {
      final seed = v.seedItem!;
      expect(seed.groupId, 'secrets');
      expect(seed.category, 'cryptoWallet');
      expect(seed.protected && seed.reserved, isTrue);
      expect((seed.field('seed')!.value as LegacySeedValue).phrase, w0['mnemonic']);
      expect(seed.field('private_key')!.rawValue, w0['private_key_hex']);
      expect(seed.field('address')!.rawValue, address0);

      expect(v.items.where((i) => i.trashed).single.identifier, 'item-trashed-0001');
      expect(v.items.where((i) => i.deleted).single.identifier, 'item-deleted-0001');
      expect(v.groups.map((g) => (g.id, g.deleted)),
          [('g-travel-0001', false), ('g-old-0002', true)]);
      expect(v.groups.any((g) => g.isBuiltin), isFalse);
      expect(v.categories.first.fields, hasLength(4));
      expect(v.categories.last.deleted, isTrue);
      expect(v.categories.last.metadata, isNull);
      expect(LegacyBuiltins.categoryIds, hasLength(25));
      final gym = v.items.firstWhere((i) => i.identifier == 'item-gym-0001');
      expect(gym.title, 'ジム 💪 Gym');
      expect(gym.sharedVaultIds, ['legacy-shared-vault-1']);
    });

    test('attachments are ETag references with quotes', () {
      final login = v.items.firstWhere((i) => i.identifier == 'item-login-0001');
      expect(login.attachments.map((a) => a.rawEtag),
          ['"9b2cf535f27731c974343645a3985328"', '"d41d8cd98f00b204e9800998ecf8427e-2"']);
      expect(login.attachments.first.etag, '9b2cf535f27731c974343645a3985328');
      expect(login.attachments.last.isMultipart, isTrue);
      expect(login.uris, ['https://github.com', 'https://gist.github.com']);
      expect(login.appIds, ['com.github.android']);

      final index = LegacyAttachmentIndex([
        LegacyStoredObject(
            key: '$address0/Files/photo.png.liso.enc',
            etag: '"9B2CF535F27731C974343645A3985328"'),
      ]);
      final r = index.resolveAll(v.attachmentRefs);
      expect(r.resolved.values.single.single.originalName, 'photo.png');
      expect(r.unresolved.single.etag, 'd41d8cd98f00b204e9800998ecf8427e-2');
    });

    test('metadata times are UTC with millisecond precision', () {
      final login = v.items.firstWhere((i) => i.identifier == 'item-login-0001');
      expect(login.metadata.updatedTime,
          DateTime.utc(2024, 6, 30, 23, 59, 59, 123));
      expect(login.metadata.device.info!['isPhysicalDevice'], isTrue);
      expect(login.metadata.app.version, '1.3.5');
    });
  });

  group('Hive boxes', () {
    test('vault boxes decode with full fidelity (+ Aug 2022 item)', () async {
      final dir = copyFixtureDir('hive/app_support/hive');
      addTearDown(() => dir.deleteSync(recursive: true));
      final v = await importer.importHiveDirectory(dir.path, cipherKey: cipherKey0);
      expect(v.source, LegacySource.hiveBoxes);
      expect(v.version, isNull);
      expect(v.metadata, isNull);

      final aug = v.items.last;
      expect(aug.identifier, 'item-aug2022-0001');
      expect(aug.legacyDomainCount, 2);
      expect(aug.uris, isNull);
      expect(aug.appIds, ['com.github.android']);

      final rest = LegacyVault(
        source: v.source,
        groups: v.groups,
        categories: v.categories,
        items: v.items.sublist(0, v.items.length - 1),
        report: v.report,
      );
      expectFullFidelity(rest, expectVaultMeta: false);
      expect(v.report.isClean, isTrue);
      // The hard-deleted item and the stale title must not resurface.
      expect(v.items.any((i) => i.identifier == 'item-hard-deleted-0001'), isFalse);
      expect(v.items.any((i) => i.title == 'GitHub (old title)'), isFalse);
    });

    test('Persistence box with signature (fake static key)', () async {
      final u = await importer.unlockPersistenceBox(
          '${fixturesDir.path}hive/app_documents/fixture_persistence.hive',
          staticKey: fakeStaticKey);
      expect(u.source, LegacyCipherKeySource.storedSignature);
      expect(u.cipherKey, cipherKey0);
      expect(u.address, address0);
      expect(u.keys!.address, address0);
      expect(u.toString(), isNot(contains(w0['cipher_key_ascii'] as String)));
    });

    test('Persistence box without signature re-derives from private key',
        () async {
      final u = await importer.unlockPersistenceBox(
          '${fixturesDir.path}hive/app_documents_no_signature/fixture_persistence.hive',
          staticKey: fakeStaticKey);
      expect(u.source, LegacyCipherKeySource.privateKey);
      expect(u.cipherKey, cipherKey0);
    });

    test('Persistence box with only keystore + password', () async {
      final u = await importer.unlockPersistenceBox(
          '${fixturesDir.path}hive/app_documents_keystore_only/fixture_persistence.hive',
          staticKey: fakeStaticKey);
      expect(u.source, LegacyCipherKeySource.keystore);
      expect(u.cipherKey, cipherKey0);
      expect(u.address, address0);
    });

    test('path 1 end to end: Persistence box → cipherKey → vault boxes',
        () async {
      final hiveDir = copyFixtureDir('hive/app_support/hive');
      final docs = copyFixtureDir('hive/app_documents');
      addTearDown(() {
        hiveDir.deleteSync(recursive: true);
        docs.deleteSync(recursive: true);
      });
      final r = await importer.importInstalledApp(
        hiveDirectory: hiveDir.path,
        persistenceBoxFile: '${docs.path}/fixture_persistence.hive',
        staticKey: fakeStaticKey,
      );
      expect(r.vault.items, hasLength(jsonList('items').length + 1));
      expect(r.vault.seedItem, isNotNull);
      r.unlock.dispose();
      expect(r.unlock.cipherKey.every((b) => b == 0), isTrue);
    });

    test('missing boxes count as empty', () async {
      final dir = Directory.systemTemp.createTempSync('liso_legacy_empty_');
      addTearDown(() => dir.deleteSync(recursive: true));
      final v = await importer.importHiveDirectory(dir.path, cipherKey: cipherKey0);
      expect(v.items, isEmpty);
      expect(v.report.isClean, isTrue);
    });
  });

  group('attachments and Cipher Tool', () {
    test('.liso.enc attachment decrypts to the original bytes', () {
      final p = importer.decryptAttachment(
          fixtureBytes('attachments/photo.png.liso.enc'), cipherKey0);
      expect(p.wasEncrypted, isTrue);
      expect(p.bytes, fixtureBytes('attachments/photo.png'));
    });

    test('pre-0.8.0 unencrypted upload passes through', () {
      final p = importer.decryptAttachment(
          fixtureBytes('attachments/legacy-plain.pdf'), cipherKey0);
      expect(p.wasEncrypted, isFalse);
      expect(p.bytes, fixtureBytes('attachments/legacy-plain.pdf'));
    });

    test('unrecognized garbage with a wrong key throws', () {
      expect(
          () => importer.decryptAttachment(
              fixtureBytes('vault.liso').sublist(0, 32),
              LegacyV1Keys.fromMnemonic(walletVectors[1]['mnemonic'] as String)
                  .cipherKey),
          throwsA(isA<LegacyDecryptException>()));
    });
  });
}
