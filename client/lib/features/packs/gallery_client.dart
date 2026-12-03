// SPDX-License-Identifier: AGPL-3.0-only
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:liso_packs/liso_packs.dart';

/// Default public Liso pack gallery index URL.
const String defaultPackGalleryUrl =
    'https://raw.githubusercontent.com/Liso-Vault/liso/main/gallery/packs.json';

/// Maximum bytes accepted when fetching a gallery index or pack bundle (10 MB, matching pack limits).
const int maxGalleryResponseBytes = 10 * 1024 * 1024;

/// Trust tier of a gallery pack entry.
enum GalleryTrustTier {
  firstParty,
  reviewed,
  community;

  /// Parses `trustTier` or legacy `trust` values from `gallery/packs.json`.
  static GalleryTrustTier parse(String? raw) => switch (raw) {
    'first-party' => GalleryTrustTier.firstParty,
    'reviewed' => GalleryTrustTier.reviewed,
    _ => GalleryTrustTier.community,
  };

  /// Maps to [PackTrust] used by [PackValidator] and [PackRegistry].
  PackTrust get packTrust => switch (this) {
    GalleryTrustTier.firstParty => PackTrust.firstParty,
    GalleryTrustTier.reviewed => PackTrust.reviewed,
    GalleryTrustTier.community => PackTrust.thirdParty,
  };

  /// Existing localization key in `assets/translations/*.json`.
  String get l10nKey => 'trust_${packTrust.name}';
}

/// One entry in `gallery/packs.json`.
class GalleryPackEntry {
  const GalleryPackEntry({
    required this.id,
    required this.plugin,
    required this.version,
    required this.title,
    required this.summary,
    required this.icon,
    required this.kinds,
    required this.trustTier,
    this.bundled = false,
    this.author,
    this.categories = const [],
    this.repository,
    this.bundleUrl,
    this.sha256,
    this.signature,
    this.license,
    this.commit,
    this.requires = const [],
  });

  factory GalleryPackEntry.fromJson(Map<String, Object?> j) {
    final source = j['source'] as Map<String, Object?>?;
    final rawAuthor = j['author'];
    final author = switch (rawAuthor) {
      final String s => s,
      final Map<String, Object?> m => m['name'] as String?,
      _ => null,
    };
    final rawKinds = (j['kinds'] as Map<String, Object?>?) ?? const {};
    final kinds = <String, int>{
      for (final e in rawKinds.entries)
        if (e.value is num) e.key: (e.value! as num).toInt(),
    };
    return GalleryPackEntry(
      id: j['id']! as String,
      plugin: (j['plugin'] as String?) ?? (j['id']! as String),
      version: (j['version'] as String?) ?? '0.0.0',
      title: j['title']! as String,
      summary: (j['summary'] as String?) ?? '',
      icon: (j['icon'] as String?) ?? 'extension',
      kinds: kinds,
      trustTier: GalleryTrustTier.parse(
        (j['trustTier'] as String?) ?? (j['trust'] as String?),
      ),
      bundled: j['bundled'] == true,
      author: author,
      categories: [
        for (final c in (j['categories'] as List<Object?>? ?? const []))
          if (c is String && c.isNotEmpty) c,
      ],
      repository:
          (j['repository'] as String?) ?? (source?['repository'] as String?),
      bundleUrl: j['bundleUrl'] as String?,
      sha256: j['sha256'] as String?,
      signature: j['signature'] as String?,
      license: j['license'] as String?,
      commit: source?['commit'] as String?,
      requires: [
        for (final r in (j['requires'] as List<Object?>? ?? const []))
          if (r is String && r.isNotEmpty) r,
      ],
    );
  }

  final String id;
  final String plugin;
  final String version;
  final String title;
  final String summary;
  final String icon;
  final Map<String, int> kinds;
  final GalleryTrustTier trustTier;
  final bool bundled;
  final String? author;
  final List<String> categories;
  final String? repository;
  final String? bundleUrl;
  final String? sha256;
  final String? signature;
  final String? license;
  final String? commit;
  final List<String> requires;

  /// Whether this entry declares domain rules (equivalences, password change, form hints).
  bool get hasDomainRules => (kinds['domains'] ?? 0) > 0;

  /// Whether this pack is not first-party (reviewed or community).
  bool get isNonFirstParty => trustTier != GalleryTrustTier.firstParty;

  /// Categories for filtering; falls back to the pack's declared kinds when `categories` is empty.
  List<String> get effectiveCategories =>
      categories.isNotEmpty ? categories : kinds.keys.toList();
}

/// Parsed `gallery/packs.json` index.
class GalleryIndex {
  const GalleryIndex({
    required this.format,
    required this.version,
    required this.packs,
  });

  factory GalleryIndex.fromJson(Map<String, Object?> j) {
    final format = j['format'] as String?;
    final version = (j['version'] as num?)?.toInt();
    if (format != 'liso.gallery' || version != 1) {
      throw const FormatException('Unsupported gallery index format');
    }
    final rawPacks = (j['packs'] as List<Object?>? ?? const [])
        .cast<Map<String, Object?>>();
    return GalleryIndex(
      format: format!,
      version: version!,
      packs: [for (final p in rawPacks) GalleryPackEntry.fromJson(p)],
    );
  }

  final String format;
  final int version;
  final List<GalleryPackEntry> packs;
}

/// Validates that a user-entered gallery or pack URL is safe to fetch (`https`, or loopback `http`).
Uri? parseSafePackUri(String raw) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty) return null;
  final uri = Uri.tryParse(trimmed);
  if (uri == null || !uri.hasScheme || uri.host.isEmpty) return null;
  if (uri.scheme == 'https') return uri;
  if (uri.scheme == 'http' &&
      (uri.host == 'localhost' || uri.host == '127.0.0.1')) {
    return uri;
  }
  return null;
}

/// Client interface for loading the pack gallery index and remote pack bundles.
abstract class PackGalleryClient {
  Future<GalleryIndex> fetchIndex(Uri uri);
  Future<String> fetchPackBundle(Uri uri);
}

/// Default HTTP implementation of [PackGalleryClient].
class HttpPackGalleryClient implements PackGalleryClient {
  HttpPackGalleryClient({this.client});

  final http.Client? client;

  Future<String> _get(Uri uri) async {
    final httpClient = client ?? http.Client();
    try {
      final res = await httpClient.get(
        uri,
        headers: const {'Accept': 'application/json'},
      );
      if (res.statusCode != 200) {
        throw FormatException('HTTP ${res.statusCode}');
      }
      if (res.bodyBytes.length > maxGalleryResponseBytes) {
        throw const FormatException('Response exceeds maximum pack size');
      }
      return utf8.decode(res.bodyBytes);
    } finally {
      if (client == null) httpClient.close();
    }
  }

  @override
  Future<GalleryIndex> fetchIndex(Uri uri) async {
    final body = await _get(uri);
    final decoded = jsonDecode(body);
    if (decoded is! Map<String, Object?>) {
      throw const FormatException('Gallery index must be a JSON object');
    }
    return GalleryIndex.fromJson(decoded);
  }

  @override
  Future<String> fetchPackBundle(Uri uri) => _get(uri);
}
