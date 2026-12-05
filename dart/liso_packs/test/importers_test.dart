// SPDX-License-Identifier: Apache-2.0
// Runs every importer in packs/core-importers over its sample export and compares the items
// with tests/importers/<name>/expected.json. Set LISO_UPDATE_GOLDENS=1 to rewrite them.
import 'dart:convert';
import 'dart:io';

import 'package:liso_packs/liso_packs.dart';
import 'package:test/test.dart';

import '_repo.dart';

void main() {
  late PackRegistry registry;
  setUpAll(() => registry = PackRegistry.loadBundled(firstPartyPacks()));
  final testsDir = Directory('$repoRoot/packs/core-importers/tests/importers');
  final update = Platform.environment['LISO_UPDATE_GOLDENS'] == '1';

  for (final dir
      in testsDir.listSync().whereType<Directory>().toList()
        ..sort((a, b) => a.path.compareTo(b.path))) {
    final name = dir.path.split(Platform.pathSeparator).last;
    test(name, () {
      final input = dir.listSync().whereType<File>().firstWhere(
        (f) => f.path.contains('input.'),
      );
      final text = input.readAsStringSync();
      final result = registry.runImporter('liso.import.$name', text);
      expect(result.warnings, isEmpty);
      final actual = [for (final i in result.items) i.toJson()];
      final golden = File('${dir.path}/expected.json');
      if (update || !golden.existsSync()) {
        golden.writeAsStringSync(
          '${const JsonEncoder.withIndent('  ').convert(actual)}\n',
        );
      }
      expect(actual, jsonDecode(golden.readAsStringSync()));
      for (final item in result.items) {
        final t = registry.template(item.templateId)!;
        for (final k in item.fields.keys) {
          expect(t.field(k), isNotNull, reason: '${item.templateId} has $k');
        }
      }
      expect(
        registry.detectImporter(text)?['id'],
        'liso.import.$name',
        reason: 'detect',
      );
    });
  }

  test('every importer has a sample', () {
    final names = testsDir
        .listSync()
        .whereType<Directory>()
        .map((d) => d.path.split(Platform.pathSeparator).last)
        .toSet();
    expect(
      names,
      registry.importers
          .map((i) => (i['id']! as String).substring('liso.import.'.length))
          .toSet(),
    );
  });

  group('engine', () {
    test('CSV quoting, CRLF and BOM', () {
      expect(ImporterEngine.parseCsv('﻿a,b\r\n"x, y","say ""hi"""\r\n'), [
        ['a', 'b'],
        ['x, y', 'say "hi"'],
      ]);
      expect(ImporterEngine.parseCsv('a\r\n"one\r\ntwo"\r\n'), [
        ['a'],
        ['one\ntwo'],
      ]);
      expect(
        () => ImporterEngine.parseCsv('a\n"open'),
        throwsA(isA<ImportFormatException>()),
      );
    });
    test('JSON paths: wildcards, object values and filters', () {
      final doc = {
        'v': {
          'a': {
            'items': [1, 2],
          },
          'b': {
            'items': [3],
          },
        },
        'f': [
          {'k': 'u', 'v': 'alice'},
          {'k': 'p', 'v': 'pw'},
        ],
      };
      expect(ImporterEngine.select(doc, r'$.v.*.items[*]'), [1, 2, 3]);
      expect(ImporterEngine.select(doc, 'f[?k=p].v'), ['pw']);
      expect(ImporterEngine.select(doc, 'f[1].k'), ['p']);
    });
    test('transforms', () {
      List<String> t(List<String> v, List<Object?> tr) =>
          ImporterEngine.applyTransforms(v, tr);
      expect(t(['7/29'], ['monthYear']), ['07/2029']);
      expect(t(['203012'], ['monthYear']), ['12/2030']);
      expect(t(['2027-03'], ['monthYear']), ['03/2027']);
      expect(t(['example.com'], ['httpsIfMissing']), ['https://example.com']);
      expect(t(['otpauth://totp/x?secret=ABC&issuer=x'], ['otpauthSecret']), [
        'ABC',
      ]);
      expect(t(['1700000000'], ['isoDate']), ['2023-11-14T22:13:20.000Z']);
      expect(
        t(
          ['a; b;;c'],
          [
            {'name': 'split', 'arg': ';'},
          ],
        ),
        ['a', 'b', 'c'],
      );
      expect(t(['https://www.Example.com/x'], ['host']), ['www.example.com']);
      expect(
        t(
          ['Root/Email/Work', 'Root'],
          [
            {'name': 'afterFirst', 'arg': '/'},
          ],
        ),
        ['Email/Work'],
      );
      expect(() => t(['x'], ['eval']), throwsA(isA<ImportFormatException>()));
    });
    test('parent paths, filtered and sensitive custom fields, favorites', () {
      final importer = {
        'format': 'json',
        'json': {'root': r'$.vaults[*].items[*]'},
        'rules': [
          {
            'template': 'liso.login',
            'title': {'from': 'name'},
            'folder': {'from': '^.name'},
            'favorite': {'from': 'fav'},
            'fields': <String, Object?>{},
            'customFields': {
              'from': 'fields',
              'name': 'k',
              'value': 'v',
              'when': {
                'not': {
                  'eq': {'path': 'k', 'value': 'skip'},
                },
              },
              'sensitive': {
                'eq': {'path': 't', 'value': 'hidden'},
              },
            },
          },
        ],
      };
      final r = const ImporterEngine().run(
        importer,
        jsonEncode({
          'vaults': [
            {
              'name': 'Work',
              'items': [
                {
                  'name': 'a',
                  'fav': 3,
                  'fields': [
                    {'k': 'PIN', 'v': '1', 't': 'hidden'},
                    {'k': 'skip', 'v': '2'},
                    {
                      'k': 'Email',
                      'v': {'email_address': 'a@example.com', 'provider': null},
                    },
                  ],
                },
              ],
            },
          ],
        }),
      );
      final item = r.items.single;
      expect(item.folder, 'Work');
      expect(item.favorite, isTrue);
      expect(
        [for (final c in item.customFields) c.toJson()],
        [
          {'name': 'PIN', 'value': '1', 'sensitive': true},
          {'name': 'Email', 'value': 'a@example.com'},
        ],
      );
    });
    test('CSV cells holding JSON', () {
      final r = const ImporterEngine().run(
        {
          'format': 'csv',
          'rules': [
            {
              'template': 'liso.login',
              'title': {'from': 'name'},
              'fields': {
                'website': {
                  'concat': [
                    {'from': 'url'},
                    {'from': 'more[*]'},
                  ],
                  'sep': '\n',
                },
              },
              'customFields': {
                'from': 'cf[*]',
                'name': 'label',
                'value': 'value',
              },
              'unmapped': 'drop',
            },
          ],
        },
        'name,url,more,cf\nx,https://a.example.com,"[""https://b.example.com""]","[{""label"":""L"",""value"":""V""}]"\n',
      );
      final item = r.items.single;
      expect(
        item.fields['website'],
        'https://a.example.com\nhttps://b.example.com',
      );
      expect(item.customFields.single.name, 'L');
    });
  });
}
