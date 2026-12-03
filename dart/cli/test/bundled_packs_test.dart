// SPDX-License-Identifier: Apache-2.0
import 'dart:io';

import 'package:liso_cli/src/packs/bundle_codegen.dart';
import 'package:liso_cli/src/packs/loader.dart';
import 'package:test/test.dart';

void main() {
  test('embedded packs match packs/ (run `dart run cli/tool/bundle_packs.dart`)', () {
    final root = findRepoRoot(Directory.current);
    final generated = File('${root.path}/dart/cli/lib/src/packs/bundled_packs.g.dart').readAsStringSync();
    expect(generated == generateBundledPacks('${root.path}/packs'), isTrue,
        reason: 'bundled_packs.g.dart is stale: run `cd dart && dart run cli/tool/bundle_packs.dart`');
  });

  test('embedded packs load strictly as first-party', () {
    final r = loadPackRegistry();
    expect(r.packs.length, greaterThanOrEqualTo(8));
    expect(r.template('liso.login'), isNotNull);
    expect(r.cliPlugins.map((c) => c.id), contains('liso.cli.gh'));
    expect(r.wordlist('eff-large'), isNotNull);
  });
}
