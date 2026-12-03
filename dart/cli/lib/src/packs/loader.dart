// SPDX-License-Identifier: Apache-2.0
import 'dart:convert';
import 'dart:io';

import 'package:liso_packs/liso_packs.dart';
import 'package:path/path.dart' as p;

import 'bundled_packs.g.dart';

/// Pack files of one bundled first-party pack folder.
List<PackFile> bundledPackFiles(String folder) => [
  for (final e in bundledPacks[folder]!.entries)
    PackFile(e.key, utf8.encode(e.value)),
];

int _rank(String dir) => dir.endsWith('core-wordlists')
    ? 0
    : dir.endsWith('core-vault')
    ? 1
    : dir.endsWith('core-domains')
    ? 2
    : 3;

/// Problems loading user-installed packs (shown as warnings, never fatal).
class PackLoadReport {
  final List<String> warnings = [];
}

/// The embedded first-party packs (validated strictly) plus packs installed into
/// [installedDir] (validated as third-party; a pack that fails is skipped with a warning).
PackRegistry loadPackRegistry({String? installedDir, PackLoadReport? report}) {
  final registry = PackRegistry();
  final folders = bundledPacks.keys.toList()
    ..sort((a, b) {
      final r = _rank(a).compareTo(_rank(b));
      return r != 0 ? r : a.compareTo(b);
    });
  for (final f in folders) {
    registry.loadFiles(bundledPackFiles(f), trust: PackTrust.firstParty, strict: true);
  }
  final firstParty = {for (final pk in registry.packs) pk.id};
  if (installedDir != null && Directory(installedDir).existsSync()) {
    final dirs = Directory(installedDir).listSync().whereType<Directory>().toList()
      ..sort((a, b) => a.path.compareTo(b.path));
    for (final d in dirs) {
      try {
        final (files, symlinks) = PackValidator.readDirectory(d.path);
        final probe = PackValidator.check(files, symlinks: symlinks);
        if (probe.packId != null && firstParty.contains(probe.packId)) {
          report?.warnings.add('${p.basename(d.path)}: cannot replace first-party pack ${probe.packId}');
          continue;
        }
        registry.loadFiles(files, symlinks: symlinks, trust: PackTrust.thirdParty);
      } on PackRejectedException catch (e) {
        report?.warnings.add(
          '${p.basename(d.path)}: rejected (${e.result.errors.map((x) => x.code).toSet().join(', ')})',
        );
      } on Object {
        report?.warnings.add('${p.basename(d.path)}: could not be read');
      }
    }
  }
  return registry;
}
