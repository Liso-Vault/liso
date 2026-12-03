// SPDX-License-Identifier: AGPL-3.0-only
// Copies the first-party content packs from ../packs into assets/packs/ (one JSON file per
// pack, file bytes base64-encoded, exactly the files PackValidator.readDirectory sees) so the
// app can validate and load them at runtime with PackRegistry.loadFiles.
//
// Run from client/:  dart run tool/bundle_packs.dart
// The pack bundle test fails when the committed bundle is out of date.
import 'dart:convert';
import 'dart:io';

import 'package:liso_packs/liso_packs.dart';

/// First-party packs in load order (wordlists and vault first, as PackRegistry.loadBundled).
const List<String> bundledPacks = [
  'core-wordlists',
  'core-vault',
  'core-domains',
  'core-importers',
  'core-audits',
  'themes-collection',
  'developer-kit',
  'family-emergency',
  'web3-kit',
];

String encodePack(String dir) {
  final (files, symlinks) = PackValidator.readDirectory(dir);
  if (symlinks.isNotEmpty) throw StateError('symlinks in $dir: $symlinks');
  return const JsonEncoder.withIndent(' ').convert({
    'files': [
      for (final f in files) {'path': f.path, 'b64': base64Encode(f.bytes)},
    ],
  });
}

void main() {
  final out = Directory('assets/packs')..createSync(recursive: true);
  for (final name in bundledPacks) {
    File('${out.path}/$name.json').writeAsStringSync('${encodePack('../packs/$name')}\n');
  }
  File('${out.path}/index.json').writeAsStringSync(
    '${const JsonEncoder.withIndent('  ').convert({'packs': bundledPacks})}\n',
  );
  stdout.writeln('bundled ${bundledPacks.length} packs into ${out.path}');
}
