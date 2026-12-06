// SPDX-License-Identifier: AGPL-3.0-only
// en.json is the source locale. Every key used in lib/ must exist, every locale file must have
// exactly the en.json keys and placeholders, and no locale may be a copy of English.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:liso/features/cloud/billing.dart';
import 'package:liso/features/vault/item_edit_screen.dart';
import 'package:liso_contracts/liso_contracts.dart';
import 'package:liso_packs/liso_packs.dart';

Map<String, Object?> _load(String path) =>
    jsonDecode(File(path).readAsStringSync()) as Map<String, Object?>;

Set<String> _placeholders(Object? v) => switch (v) {
  final String s => RegExp(
    r'\{(\w+)\}',
  ).allMatches(s).map((m) => m.group(1)!).toSet(),
  final Map<String, Object?> m => {
    for (final x in m.values) ..._placeholders(x),
  },
  _ => {},
};

Iterable<File> _dartFiles() =>
    Directory('lib')
        .listSync(recursive: true)
        .whereType<File>()
        .where((f) => f.path.endsWith('.dart'));

void main() {
  final en = _load('assets/translations/en.json');

  test('every literal key passed to t()/tp() exists in en.json', () {
    final used = <String, String>{};
    final re = RegExp(r"""\btp?\(\s*'([a-z0-9_]+)'""");
    for (final f in _dartFiles()) {
      for (final m in re.allMatches(f.readAsStringSync())) {
        used[m.group(1)!] = f.path;
      }
    }
    final missing = {
      for (final e in used.entries)
        if (!en.containsKey(e.key)) e.key: e.value,
    };
    expect(missing, isEmpty, reason: 'keys missing from en.json');
    expect(used.length, greaterThan(300));
  });

  test('dynamic key families are complete', () {
    final dynamicKeys = [
      for (final f in FieldType.values) 'field_${f.wire}',
      for (final r in VaultRole.values) 'role_${r.wire}',
      for (final p in PlanPeriod.values) 'plan_${p.name}',
      for (final p in PackTrust.values) 'trust_${p.name}',
      for (final ty in addableFieldTypes) 'field_$ty',
      for (final s in ['very_weak', 'weak', 'fair', 'good', 'strong']) s,
      for (final s in ['synced', 'syncing', 'offline']) s,
      for (final s in [
        'street_1',
        'street_2',
        'city',
        'state_province',
        'zip_code',
        'country',
      ])
        s,
      for (final s in ['apple', 'google', 'web']) 'cancel_subscription_$s',
      for (final s in ['renews_on', 'expires_on']) s,
      for (final s in ['sync', 'files', 'sharing', 'e2ee'])
        'paywall_benefit_$s',
      for (final s in [
        'reused',
        'old',
        'missing_2fa',
        'insecure_url',
        'pack_audits',
      ])
        'health_$s',
      'weak_passwords',
      for (final s in ['vault', 'two_factor', 'files', 'health', 'settings']) s,
    ];
    expect([
      for (final k in dynamicKeys)
        if (!en.containsKey(k)) k,
    ], isEmpty);
  });

  test('en.json values are non-empty strings or plural maps', () {
    for (final e in en.entries) {
      final v = e.value;
      if (v is Map) {
        expect(v.containsKey('other'), isTrue, reason: e.key);
      } else {
        expect(v, isA<String>(), reason: e.key);
        expect((v! as String).trim(), isNotEmpty, reason: e.key);
      }
    }
  });

  test('every locale file has the en.json keys and placeholders and is not English', () {
    final files = Directory('assets/translations')
        .listSync()
        .whereType<File>()
        .where(
          (f) =>
              f.path.endsWith('.json') && f.uri.pathSegments.last != 'en.json',
        );
    for (final f in files) {
      final other = _load(f.path);
      expect(
        other.keys.toSet(),
        en.keys.toSet(),
        reason: '${f.path} key parity',
      );
      var identical = 0;
      for (final k in en.keys) {
        expect(
          _placeholders(other[k]),
          _placeholders(en[k]),
          reason: '${f.path} $k placeholders',
        );
        if (jsonEncode(other[k]) == jsonEncode(en[k])) identical++;
      }
      // Brand names and short words may match; a mostly identical file is an English stand-in.
      expect(
        identical / en.length,
        lessThan(0.25),
        reason: '${f.path} looks like untranslated English',
      );
    }
  });

  test('no hard-coded user-facing Text literals in lib/', () {
    final re = RegExp(r"""\bText\(\s*'([^']*)'""");
    final offenders = <String>[];
    for (final f in _dartFiles()) {
      final lines = f.readAsLinesSync();
      for (var i = 0; i < lines.length; i++) {
        for (final m in re.allMatches(lines[i])) {
          // Interpolations only (numbers, names from data) are fine; literal words are not.
          final literal = m
              .group(1)!
              .replaceAll(RegExp(r'\$\{[^}]*\}|\$\w+|\\n'), '');
          if (RegExp('[A-Za-z]{2}').hasMatch(literal)) {
            offenders.add('${f.path}:${i + 1}');
          }
        }
      }
    }
    expect(offenders, isEmpty);
  });
}
