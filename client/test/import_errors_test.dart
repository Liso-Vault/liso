// SPDX-License-Identifier: AGPL-3.0-only
// Every reason an import file is refused maps to a translated message.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:liso/features/import_export/import_errors.dart';
import 'package:liso_sdk/liso_sdk.dart';

void main() {
  test('each import file error has a message in every locale', () {
    final locales = Directory('assets/translations')
        .listSync()
        .whereType<File>()
        .where((f) => f.path.endsWith('.json'))
        .map((f) => jsonDecode(f.readAsStringSync()) as Map<String, Object?>)
        .toList();
    expect(locales, hasLength(34));
    for (final error in ImportFileError.values) {
      for (final source in [null, 'bitwarden', 'pgp']) {
        final (key, args) = importFileErrorKey(
          ImportFileException(error, importerTitle: 'X', source: source),
        );
        for (final l in locales) {
          final text = l[key];
          expect(text, isA<String>(), reason: '$key missing');
          for (final a in args.keys) {
            expect(text! as String, contains('{$a}'), reason: '$key {$a}');
          }
        }
      }
    }
  });

  test(
    'wrong file names the picked importer; encrypted Bitwarden is specific',
    () {
      final (key, args) = importFileErrorKey(
        const ImportFileException(
          ImportFileError.wrongFile,
          importerTitle: 'Bitwarden (JSON)',
        ),
      );
      expect(key, 'import_wrong_file');
      expect(args, {'name': 'Bitwarden (JSON)'});
      expect(
        importFileErrorKey(
          const ImportFileException(
            ImportFileError.encrypted,
            source: 'bitwarden',
          ),
        ).$1,
        'import_bitwarden_encrypted_unsupported',
      );
      expect(
        importFileErrorKey(
          const ImportFileException(ImportFileError.encrypted, source: 'pgp'),
        ).$1,
        'import_encrypted_unsupported',
      );
    },
  );
}
