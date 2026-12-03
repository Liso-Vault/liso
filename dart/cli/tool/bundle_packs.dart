// SPDX-License-Identifier: Apache-2.0
// Regenerates lib/src/packs/bundled_packs.g.dart from the first-party packs in `packs/`.
//
//   cd dart && dart run cli/tool/bundle_packs.dart
//
// The compiled `liso` binary embeds these packs so it works outside the repository.
// test/bundled_packs_test.dart fails when the generated file is out of date.
import 'dart:io';

import 'package:liso_cli/src/packs/bundle_codegen.dart';

void main(List<String> args) {
  final root = findRepoRoot(Directory.current);
  final out = File('${root.path}/dart/cli/lib/src/packs/bundled_packs.g.dart');
  out.writeAsStringSync(generateBundledPacks('${root.path}/packs'));
  stdout.writeln('wrote ${out.path}');
}
