// SPDX-License-Identifier: Apache-2.0
import 'dart:io';

import 'validator.dart';

/// Reads a folder into pack files; symlinks are listed in the second value, never followed.
(List<PackFile>, List<String>) readPackDirectory(String dir) {
  final files = <PackFile>[];
  final symlinks = <String>[];
  void walk(String rel) {
    final entries = Directory(rel.isEmpty ? dir : '$dir/$rel').listSync(
      followLinks: false,
    )..sort((a, b) => _base(a.path).compareTo(_base(b.path)));
    for (final e in entries) {
      final name = _base(e.path);
      if (name == '.git' || name == '.DS_Store' || name == 'node_modules') {
        continue;
      }
      final path = rel.isEmpty ? name : '$rel/$name';
      final type = FileSystemEntity.typeSync(
        '$dir/$path',
        followLinks: false,
      );
      if (type == FileSystemEntityType.link) {
        symlinks.add(path);
      } else if (type == FileSystemEntityType.directory) {
        walk(path);
      } else if (type == FileSystemEntityType.file) {
        files.add(PackFile(path, File('$dir/$path').readAsBytesSync()));
      }
    }
  }

  walk('');
  return (files, symlinks);
}

String _base(String p) =>
    p.substring(p.lastIndexOf(Platform.pathSeparator) + 1);
