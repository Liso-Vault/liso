// SPDX-License-Identifier: AGPL-3.0-only
import 'dart:io';

import 'package:path_provider/path_provider.dart';

String _safePackFileName(String packId) {
  final clean = packId.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
  if (clean.isEmpty || clean == '.' || clean == '..' || clean.contains('..')) {
    throw ArgumentError.value(packId, 'packId', 'invalid pack id');
  }
  return '$clean.json';
}

Future<Directory> _packsDir({String? baseDirOverride}) async {
  final base = baseDirOverride ?? (await getApplicationSupportDirectory()).path;
  final sep = Platform.pathSeparator;
  return Directory('$base${sep}community_packs');
}

Future<void> saveCommunityPackBundleImpl(
  String packId,
  String bundleJson, {
  String? baseDirOverride,
}) async {
  final dir = await _packsDir(baseDirOverride: baseDirOverride);
  await dir.create(recursive: true);
  final file = File('${dir.path}${Platform.pathSeparator}${_safePackFileName(packId)}');
  await file.writeAsString(bundleJson);
}

Future<void> deleteCommunityPackBundleImpl(
  String packId, {
  String? baseDirOverride,
}) async {
  final dir = await _packsDir(baseDirOverride: baseDirOverride);
  final file = File('${dir.path}${Platform.pathSeparator}${_safePackFileName(packId)}');
  if (await file.exists()) {
    await file.delete();
  }
}

Future<Map<String, String>> loadCachedCommunityPackBundlesImpl({
  String? baseDirOverride,
}) async {
  final dir = await _packsDir(baseDirOverride: baseDirOverride);
  if (!await dir.exists()) return const {};
  final out = <String, String>{};
  await for (final entity in dir.list()) {
    if (entity is! File || !entity.path.endsWith('.json')) continue;
    try {
      final base = entity.path.split(Platform.pathSeparator).last;
      final name = base.substring(0, base.length - 5);
      out[name] = await entity.readAsString();
    } on Object {
      // Skip unreadable cached bundle; never block startup.
    }
  }
  return out;
}
