// SPDX-License-Identifier: Apache-2.0
// The shared fixtures in packages/pack-formats/fixtures: the same files and expectations
// @liso/pack-check's vitest suite uses, so both validators agree on every code.
import 'dart:io';
import 'dart:typed_data';

import 'package:liso_packs/liso_packs.dart';
import 'package:test/test.dart';

import '_repo.dart';

void main() {
  final expectations =
      (readJson('$fixturesDir/expectations.json')! as Map<String, Object?>)
          .cast<String, Map<String, Object?>>();

  group('shared fixtures', () {
    for (final MapEntry(key: name, value: exp) in expectations.entries) {
      test(name, () {
        final r = PackValidator.checkDirectory(
          '$fixturesDir/$name',
          trust: PackTrust.parse(exp['trust']! as String),
          strict: exp['strict']! as bool,
        );
        expect(
          {
            'ok': r.ok,
            'codes': codes([...r.errors, ...r.warnings]),
          },
          {
            'ok': exp['ok'],
            'codes': (exp['codes']! as List<Object?>).cast<String>(),
          },
          reason: [...r.errors, ...r.warnings].join('\n'),
        );
        expect(
          codes(r.notices),
          (exp['notices'] as List<Object?>? ?? const []).cast<String>(),
        );
      });
    }
  });

  test('the malicious fixtures of PLAN §14 phase 2 are rejected', () {
    for (final n in [
      'domain-hijack',
      'svg-script',
      'secret-literal',
      'traversal-ref',
    ]) {
      expect(expectations['invalid/$n']!['ok'], isFalse);
      expect(
        PackValidator.checkDirectory(
          '$fixturesDir/invalid/$n',
          strict: true,
        ).ok,
        isFalse,
      );
    }
  });

  test('rejects symlinks', () {
    final dir = Directory.systemTemp.createTempSync('liso-packs-');
    try {
      final src = Directory('$fixturesDir/valid/minimal');
      for (final f in src.listSync(recursive: true).whereType<File>()) {
        final rel = f.path.substring(src.path.length + 1);
        File('${dir.path}/$rel')
          ..createSync(recursive: true)
          ..writeAsBytesSync(f.readAsBytesSync());
      }
      Link('${dir.path}/dev.liso/templates/passwd.json')
          .createSync('/etc/passwd');
      final r = PackValidator.checkDirectory(dir.path, strict: true);
      expect(codes(r.errors), ['path.symlink']);
    } finally {
      dir.deleteSync(recursive: true);
    }
  });

  test('rejects traversal and absolute paths in file lists', () {
    final files = [
      PackFile(
        'plugin.json',
        File('$fixturesDir/valid/minimal/plugin.json').readAsBytesSync(),
      ),
      PackFile.text(
        'dev.liso/pack.json',
        '{"format":"liso.pack","version":1,"id":"com.example.x","title":"X","summary":"x","icon":"box","kinds":{}}',
      ),
      PackFile.text('../outside.json', '{}'),
      PackFile.text('dev.liso/templates/../../escape.json', '{}'),
      PackFile.text('/etc/passwd', 'x'),
      PackFile.text(r'dev.liso\templates\x.json', '{}'),
    ];
    final r = PackValidator.check(files, strict: true);
    expect(codes(r.errors), ['path.unsafe']);
    expect(r.errors.where((e) => e.code == 'path.unsafe'), hasLength(4));
  });

  test('enforces the 400-file and 10 MB limits', () {
    final many = [
      for (var i = 0; i < 401; i++) PackFile.text('tests/f$i.txt', 'x'),
    ];
    expect(codes(PackValidator.check(many).errors), contains('file.too-many'));
    final big = [
      for (var i = 0; i < 6; i++)
        PackFile('tests/big$i.bin', Uint8List(1900000)),
    ];
    expect(codes(PackValidator.check(big).errors), contains('file.too-large'));
  });

  test('classifies equivalences by trust', () {
    final full = '$fixturesDir/valid/full';
    expect(
      PackValidator.checkDirectory(full).equivalences.map((e) => e.autofill),
      [false],
    );
    expect(
      PackValidator.checkDirectory(
        full,
        trust: PackTrust.reviewed,
      ).equivalences.map((e) => e.autofill),
      [true],
    );
    expect(
      PackValidator.checkDirectory(
        '$fixturesDir/invalid/domain-hijack',
        trust: PackTrust.firstParty,
      ).ok,
      isTrue,
    );
  });
}
