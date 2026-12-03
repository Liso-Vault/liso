// SPDX-License-Identifier: Apache-2.0
import 'dart:convert';
import 'dart:io';

/// The repository root (found by walking up to packages/pack-formats).
final String repoRoot = () {
  var dir = Directory.current.absolute;
  while (true) {
    if (Directory('${dir.path}/packages/pack-formats/fixtures').existsSync()) {
      return dir.path;
    }
    final parent = dir.parent;
    if (parent.path == dir.path) {
      throw StateError('repo root not found from ${Directory.current.path}');
    }
    dir = parent;
  }
}();

String get fixturesDir => '$repoRoot/packages/pack-formats/fixtures';

Object? readJson(String path) => jsonDecode(File(path).readAsStringSync());

List<String> codes(Iterable<dynamic> issues) =>
    {for (final i in issues) i.code as String}.toList()..sort();

/// First-party pack folders, in load order.
List<String> firstPartyPacks() {
  final dirs = Directory(
    '$repoRoot/packs',
  ).listSync().whereType<Directory>().map((d) => d.path).toList()..sort();
  return dirs;
}
