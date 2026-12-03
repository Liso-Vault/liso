// SPDX-License-Identifier: Apache-2.0
import 'dart:convert';
import 'dart:io';

import 'package:liso_packs/liso_packs.dart';
import 'package:liso_packs/src/generated/shared_data.g.dart';
import 'package:test/test.dart';

import '_repo.dart';

void main() {
  final v = readJson('$fixturesDir/vectors.json')! as Map<String, Object?>;
  List<List<Object?>> rows(String k) =>
      (v[k]! as List<Object?>).cast<List<Object?>>();

  group('shared vectors (same as pack-check)', () {
    test('registrable domains', () {
      for (final r in rows('registrable')) {
        expect([r[0], Psl.registrableDomain(r[0]! as String)], r);
      }
    });
    test('secret scanner', () {
      for (final r in rows('secrets')) {
        expect([r[0], SecretScanner.scanString(r[0]! as String)], r);
      }
    });
    test('svg checker', () {
      for (final r in rows('svg')) {
        expect([r[0], SvgSanitizer.check(r[0]! as String).code], r);
      }
    });
    test('regex safety', () {
      for (final r in rows('regex')) {
        expect([r[0], RegexCheck.check(r[0]! as String)], r);
      }
    });
  });

  group('svg sanitizer', () {
    test('strips scripts, handlers, foreignObject and external refs', () {
      const dirty =
          '<svg xmlns="http://www.w3.org/2000/svg" onload="x()"><script>alert(1)</script>'
          '<foreignObject><div>hi</div></foreignObject><use href="https://evil.example/a#b"/>'
          '<path d="M0 0h1" fill="#02F297" onclick="y()"/></svg>';
      final r = SvgSanitizer.sanitize(dirty);
      expect(r.code, 'svg.unsafe');
      expect(
        r.sanitized,
        '<svg xmlns="http://www.w3.org/2000/svg"><use/><path d="M0 0h1" fill="#02F297"/></svg>',
      );
      expect(SvgSanitizer.check(r.sanitized!).isClean, isTrue);
    });
    test('keeps clean files and refuses DOCTYPE input', () {
      const clean =
          '<svg viewBox="0 0 1 1"><path d="M0 0" fill="url(#g)"/></svg>';
      expect(SvgSanitizer.sanitize(clean).sanitized, clean);
      expect(SvgSanitizer.sanitize('<!DOCTYPE x><svg/>').sanitized, isNull);
    });
  });

  group('generated shared data matches packages/pack-formats', () {
    final pf = '$repoRoot/packages/pack-formats';
    Object? file(String p) => jsonDecode(File('$pf/$p').readAsStringSync());
    test('rules, PSL and protected domains', () {
      expect(jsonDecode(kRulesJson), file('data/rules.json'));
      expect(jsonDecode(kPslJson), file('data/psl.json'));
      expect(
        (jsonDecode(kProtectedDomainsJson) as Map)['domains'],
        (file('data/protected-domains.json')! as Map)['domains'],
      );
    });
    test('JSON Schemas', () {
      for (final e in kSchemasJson.entries) {
        expect(
          jsonDecode(e.value),
          file('schemas/${e.key}.schema.json'),
          reason: e.key,
        );
      }
    });
  });

  test('JSON Schema validator basics', () {
    final t = JsonSchemaValidator.named('template');
    expect(
      t.isValid({
        'id': 'liso.v1.login',
        'version': 1,
        'title': 'Login',
        'fields': [
          {'key': 'u', 'type': 'textField'},
        ],
      }),
      isTrue,
    );
    expect(
      t.isValid({'id': 'x', 'version': 1, 'title': 'T', 'fields': <Object?>[]}),
      isFalse,
    );
    expect(
      JsonSchemaValidator.named('audit').isValid({
        'id': 'a.b',
        'version': 1,
        'title': 't',
        'description': 'd',
        'severity': 'low',
        'where': {
          'regex': ['x'],
        },
      }),
      isFalse,
    );
  });
}
