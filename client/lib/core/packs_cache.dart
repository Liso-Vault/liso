// SPDX-License-Identifier: AGPL-3.0-only
import 'packs_cache_stub.dart'
    if (dart.library.io) 'packs_cache_io.dart';

/// Persists a validated community `.lisopack.json` bundle in local app-support storage so it can
/// be re-validated and reloaded across app restarts.
Future<void> saveCommunityPackBundle(
  String packId,
  String bundleJson, {
  String? baseDirOverride,
}) => saveCommunityPackBundleImpl(
  packId,
  bundleJson,
  baseDirOverride: baseDirOverride,
);

/// Removes a cached community pack bundle from local app-support storage.
Future<void> deleteCommunityPackBundle(
  String packId, {
  String? baseDirOverride,
}) => deleteCommunityPackBundleImpl(
  packId,
  baseDirOverride: baseDirOverride,
);

/// Loads all cached community pack bundles (`packId -> bundleJson`).
Future<Map<String, String>> loadCachedCommunityPackBundles({
  String? baseDirOverride,
}) => loadCachedCommunityPackBundlesImpl(baseDirOverride: baseDirOverride);
