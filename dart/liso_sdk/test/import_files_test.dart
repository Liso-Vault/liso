// SPDX-License-Identifier: Apache-2.0
// Opens real export containers (1PUX, Proton Pass zip, Dashlane zip) built from the importer
// fixtures in packs/core-importers/tests and maps them end to end.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:liso_contracts/liso_contracts.dart';
import 'package:liso_packs/liso_packs.dart';
import 'package:liso_sdk/liso_sdk.dart';
import 'package:test/test.dart';

import 'support.dart';

String fixture(String name) {
  final dir = Directory('$repoRoot/packs/core-importers/tests/importers/$name');
  return dir
      .listSync()
      .whereType<File>()
      .firstWhere((f) => f.path.contains('input.'))
      .readAsStringSync();
}

Uint8List zip(Map<String, String> files) {
  final a = Archive();
  for (final e in files.entries) {
    final b = utf8.encode(e.value);
    a.addFile(ArchiveFile(e.key, b.length, b));
  }
  return Uint8List.fromList(ZipEncoder().encode(a));
}

Uint8List bytesOf(String s) => Uint8List.fromList(utf8.encode(s));

Matcher fileError(ImportFileError e) =>
    throwsA(isA<ImportFileException>().having((x) => x.error, 'error', e));

/// A field's value by template key (`id`) or custom-field label.
Object? value(ItemRecord i, String key) => i.fields
    .where((f) => f.toJson()['id'] == key || f.toJson()['label'] == key)
    .map((f) => f.toJson()['value'])
    .firstOrNull;

void main() {
  late Liso liso;

  setUp(() async {
    liso = await openLiso(clock: FakeClock());
    await liso.createAccount(password: 'correct horse');
  });

  tearDown(() => liso.close());

  test(
    '1Password .1pux: zip opened, every vault and category mapped',
    () async {
      final pux = zip({
        'export.attributes': '{"version":3,"description":"1Password Unencrypted Export","createdAt":1710000000}',
        'export.data': fixture('onepassword-1pux'),
        'files/docid1__lease.pdf': '%PDF-1.4 fake',
      });
      final parts = liso.importers.open(pux);
      expect(parts.single.importerId, 'liso.import.onepassword-1pux');
      expect(parts.single.entry, 'export.data');

      final plan = liso.importers.planFile(pux);
      expect(plan.warnings, isEmpty);
      // 20 items in the fixture, one of them trashed.
      expect(plan.items, hasLength(19));
      expect(plan.folders.map((f) => f.nameValue).toSet(), {
        'Personal',
        'Work',
        'Shared',
      });
      ItemRecord byTitle(String t) =>
          plan.items.firstWhere((i) => i.title == t);

      final mail = byTitle('Example Mail');
      expect(mail.favorite, isTrue);
      expect(mail.tags, ['Email', 'Personal/Core']);
      expect(mail.urls.map((u) => u.url), [
        'https://mail.example.com/login',
        'https://webmail.example.com',
      ]);
      final totp = mail.fields.firstWhere((f) => f.toJson()['type'] == 'totp');
      expect((totp.toJson()['value']! as Map)['secret'], 'JBSWY3DPEHPK3PXP');
      final answer = mail.fields.firstWhere(
        (f) => f.toJson()['label'] == 'Security answer',
      );
      expect(answer.toJson()['type'], 'password');
      expect(answer.toJson()['sensitive'], isTrue);
      expect(plan.items.where((i) => i.title == 'Deleted Login'), isEmpty);

      expect(byTitle('Old Forum').urls.single.url, 'https://forum.example.org');
      expect(byTitle('Alice Example').template.templateId, 'liso.identity');
      expect(byTitle('Example Visa').template.templateId, 'liso.card');
      expect(byTitle('Home Wi-Fi').template.templateId, 'liso.wifi');

      expect(await liso.importers.commit(plan), 19);
      expect(value(byTitle('Alice Example'), 'birth_date'), '1990-01-01');
      expect(value(byTitle('Home Wi-Fi'), 'security'), 'wpa2');
      expect(value(byTitle('Example Visa'), 'brand'), 'visa');
      expect(value(byTitle('Example Visa'), 'expiry'), '12/2029');
    },
  );

  test('Proton Pass zip: data.json found in its folder', () {
    final z = zip({'Proton Pass/data.json': fixture('protonpass-json')});
    final plan = liso.importers.planFile(z);
    expect(plan.importerIds, ['liso.import.protonpass-json']);
    expect(plan.items, hasLength(7)); // 8 items, one trashed
    expect(plan.folders.map((f) => f.nameValue).toSet(), {'Personal', 'Work'});
    // Picking the CSV tile still reads the JSON zip (same source).
    final viaCsv = liso.importers.planFile(
      z,
      importerId: 'liso.import.protonpass-csv',
    );
    expect(viaCsv.items, hasLength(7));
  });

  test('Dashlane zip: every CSV is imported together', () {
    final z = zip({
      'credentials.csv': fixture('dashlane-csv'),
      'securenotes.csv': fixture('dashlane-notes-csv'),
      'payments.csv': fixture('dashlane-payments-csv'),
      'ids.csv': fixture('dashlane-ids-csv'),
      'personalInfo.csv': fixture('dashlane-personal-csv'),
    });
    final plan = liso.importers.planFile(
      z,
      importerId: 'liso.import.dashlane-csv',
    );
    expect(plan.importerIds.toSet(), {
      'liso.import.dashlane-csv',
      'liso.import.dashlane-notes-csv',
      'liso.import.dashlane-payments-csv',
      'liso.import.dashlane-ids-csv',
      'liso.import.dashlane-personal-csv',
    });
    expect(plan.items, hasLength(3 + 2 + 2 + 4 + 4));
    expect(liso.importers.planFile(z).items, hasLength(15));
  });

  test('a picked importer reads its siblings, refuses other files', () {
    final notes = bytesOf(fixture('dashlane-notes-csv'));
    expect(
      liso.importers
          .open(notes, importerId: 'liso.import.dashlane-csv')
          .single
          .importerId,
      'liso.import.dashlane-notes-csv',
    );
    expect(
      () => liso.importers.open(
        bytesOf(fixture('bitwarden-csv')),
        importerId: 'liso.import.chrome-csv',
      ),
      throwsA(
        isA<ImportFileException>()
            .having((e) => e.error, 'error', ImportFileError.wrongFile)
            .having((e) => e.importerTitle, 'title', contains('Chrome')),
      ),
    );
    expect(
      () => liso.importers.open(
        zip({'export.data': fixture('onepassword-1pux')}),
        importerId: 'liso.import.bitwarden-json',
      ),
      fileError(ImportFileError.wrongFile),
    );
  });

  test('clear errors for files no importer reads', () {
    final o = liso.importers;
    expect(() => o.open(Uint8List(0)), fileError(ImportFileError.empty));
    expect(
      () => o.open(Uint8List.fromList([0x03, 0xD9, 0xA2, 0x9A, 0x67, 0xFB])),
      fileError(ImportFileError.keepassDatabase),
    );
    expect(
      () => o.open(
        bytesOf(
          '{"encrypted": true, "passwordProtected": true, "salt": "x", '
          '"encKeyValidation_DO_NOT_EDIT": "2.x", "data": "2.y"}',
        ),
      ),
      throwsA(
        isA<ImportFileException>()
            .having((e) => e.error, 'error', ImportFileError.encrypted)
            .having((e) => e.source, 'source', 'bitwarden'),
      ),
    );
    expect(
      () => o.open(bytesOf('-----BEGIN PGP MESSAGE-----\n\nhQIMA...\n')),
      fileError(ImportFileError.encrypted),
    );
    expect(
      () => o.open(zip({'Proton Pass/data.pgp': 'binary'})),
      fileError(ImportFileError.encrypted),
    );
    expect(
      () => o.open(zip({'a.txt': 'x', 'b.txt': 'y'})),
      fileError(ImportFileError.zipWithoutExport),
    );
    expect(
      () => o.open(Uint8List.fromList([0x50, 0x4B, 0x03, 0x04, 1, 2, 3])),
      fileError(ImportFileError.zipWithoutExport),
    );
    expect(
      () => o.open(bytesOf('just some text\nwith lines\n')),
      fileError(ImportFileError.notDetected),
    );
  });

  test('a zip around one CSV, and UTF-16 files, are read', () {
    final csv = fixture('chrome-csv');
    expect(
      liso.importers.open(zip({'passwords.csv': csv})).single.importerId,
      'liso.import.chrome-csv',
    );
    final utf16 = <int>[0xFF, 0xFE];
    for (final u in csv.codeUnits) {
      utf16
        ..add(u & 0xFF)
        ..add(u >> 8);
    }
    final parts = liso.importers.open(Uint8List.fromList(utf16));
    expect(parts.single.importerId, 'liso.import.chrome-csv');
    expect(parts.single.text, csv);
  });

  test('choices, dates and URLs fit the template', () {
    final card = liso.packs.template('liso.card')!;
    expect(matchChoice(card.field('brand')!.choices, 'Diners Club'), 'diners');
    expect(matchChoice(card.field('brand')!.choices, 'mc'), 'mastercard');
    expect(
      matchChoice(card.field('brand')!.choices, 'AMERICAN EXPRESS'),
      'amex',
    );
    expect(matchChoice(card.field('brand')!.choices, 'Laser'), isNull);
    expect(normalizeImportDate('631152000'), '1990-01-01');
    expect(normalizeImportDate('1990-01-01T00:00:00.000Z'), '1990-01-01');
    expect(normalizeImportDate('2030-01-01'), '2030-01-01');
    expect(normalizeImportDate('next tuesday'), isNull);

    final (ii, urls) = normalizeImported(
      ImportedItem(
        templateId: 'liso.card',
        title: 'Card',
        fields: {'brand': 'Laser', 'number': '4111111111111111'},
      ),
      card,
    );
    expect(ii.fields.containsKey('brand'), isFalse);
    expect(ii.customFields.single.name, 'Brand');
    expect(urls, isEmpty);
    final login = liso.importers.mapImported(
      ImportedItem(
        templateId: 'liso.login',
        title: 'Two sites',
        fields: {'website': 'https://a.example.com\nhttps://b.example.com\n'},
        customFields: const [
          ImportedCustomField('PIN', '1234', sensitive: true),
        ],
      ),
    );
    expect(login.urls.map((u) => u.url), [
      'https://a.example.com',
      'https://b.example.com',
    ]);
    expect(value(login, 'website'), 'https://a.example.com');
    expect(value(login, 'PIN'), '1234');
  });
}
