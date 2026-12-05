// SPDX-License-Identifier: AGPL-3.0-only
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:liso_packs/liso_packs.dart';

import 'packs_cache.dart';

/// First-party packs the app always loads; the rest can be turned off in the pack directory.
const Set<String> corePackIds = {
  'dev.liso.core-wordlists',
  'dev.liso.core-vault',
  'dev.liso.core-domains',
  'dev.liso.core-importers',
  'dev.liso.core-audits',
  'dev.liso.themes-collection',
};

/// Files of one bundled pack (`assets/packs/<name>.json`, made by `tool/bundle_packs.dart`).
List<PackFile> decodePackBundle(String json) {
  final j = jsonDecode(json) as Map<String, Object?>;
  return [
    for (final f in (j['files']! as List<Object?>).cast<Map<String, Object?>>())
      PackFile(f['path']! as String, base64Decode(f['b64']! as String)),
  ];
}

/// Encodes a list of [PackFile] entries back into a `.lisopack.json` bundle string.
String encodePackBundle(List<PackFile> files) => jsonEncode({
  'files': [
    for (final f in files) {'path': f.path, 'b64': base64Encode(f.bytes)},
  ],
});

/// Validates and loads the bundled first-party packs (strict, as `pack-check --strict`), skipping
/// optional packs in [disabled] (pack ids), then reloads any cached community packs from local
/// app-support storage (re-validating each with [PackTrust.thirdParty]).
Future<PackRegistry> loadBundledPacks({
  AssetBundle? bundle,
  Set<String> disabled = const {},
  bool loadCachedCommunity = true,
  String? communityCacheDirOverride,
}) async {
  final b = bundle ?? rootBundle;
  final index = jsonDecode(
    await b.loadString('assets/packs/index.json'),
  ) as Map<String, Object?>;
  final registry = PackRegistry();
  final enabledNames = [
    for (final name in (index['packs']! as List<Object?>).cast<String>())
      if (!disabled.contains('dev.liso.$name') ||
          corePackIds.contains('dev.liso.$name'))
        name,
  ];
  // Fetch bundled pack JSONs in parallel (9 separate HTTP requests on web), then load in order.
  final rawBundles = await Future.wait([
    for (final name in enabledNames) b.loadString('assets/packs/$name.json'),
  ]);
  for (final raw in rawBundles) {
    registry.loadFiles(
      decodePackBundle(raw),
      trust: PackTrust.firstParty,
      strict: true,
    );
  }
  if (loadCachedCommunity) {
    try {
      final cached = await loadCachedCommunityPackBundles(
        baseDirOverride: communityCacheDirOverride,
      );
      for (final entry in cached.entries) {
        if (disabled.contains(entry.key)) continue;
        try {
          registry.loadFiles(
            decodePackBundle(entry.value),
            trust: PackTrust.thirdParty,
          );
        } on Object {
          // Skip invalid/corrupted cached community packs; never block startup.
        }
      }
    } on Object {
      // Ignore storage errors on startup (e.g. unit test bindings without path_provider).
    }
  }
  return registry;
}

/// All bundled pack names with their ids, for the pack directory.
Future<List<String>> bundledPackNames({AssetBundle? bundle}) async {
  final index = jsonDecode(
    await (bundle ?? rootBundle).loadString('assets/packs/index.json'),
  ) as Map<String, Object?>;
  return (index['packs']! as List<Object?>).cast<String>();
}
