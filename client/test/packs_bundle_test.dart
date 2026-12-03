// SPDX-License-Identifier: AGPL-3.0-only
// The bundled packs in assets/packs must match ../packs (run `dart run tool/bundle_packs.dart`).
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:liso/core/packs_loader.dart';
import 'package:liso_packs/liso_packs.dart';

import 'helpers.dart';

void main() {
  test('assets/packs matches ../packs', () {
    final index = jsonDecode(
      File('assets/packs/index.json').readAsStringSync(),
    ) as Map<String, Object?>;
    for (final name in (index['packs']! as List<Object?>).cast<String>()) {
      final bundled = {
        for (final f in decodePackBundle(
          File('assets/packs/$name.json').readAsStringSync(),
        ))
          f.path: base64Encode(f.bytes),
      };
      final source = {
        for (final f in PackValidator.readDirectory('../packs/$name').$1)
          f.path: base64Encode(f.bytes),
      };
      expect(
        bundled,
        source,
        reason: '$name is stale: run dart run tool/bundle_packs.dart',
      );
    }
  });

  test('bundled packs load strictly and include the core templates', () {
    final r = bundledPacks();
    expect(r.template('liso.login'), isNotNull);
    expect(r.template('liso.authenticator'), isNotNull);
  });
}
