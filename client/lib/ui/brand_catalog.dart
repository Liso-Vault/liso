// SPDX-License-Identifier: AGPL-3.0-only
import 'dart:convert';

import 'package:flutter/services.dart' show AssetBundle, rootBundle;
import 'package:liso_packs/liso_packs.dart' show PackRegistry;
import 'package:material_ui/material_ui.dart';

import 'brand_logo.dart';

/// One bundled brand mark from `assets/brands/catalog.json` (Simple Icons, CC0-1.0).
class BrandEntry {
  const BrandEntry({
    required this.slug,
    required this.title,
    required this.color,
    required this.pathData,
  });

  final String slug;
  final String title;
  final Color color;
  final String pathData;
}

/// Offline catalog of ~550+ bundled Simple Icons brand marks (`assets/brands/catalog.json`).
///
/// Zero network requests: resolves brands locally from an item's manual `brand:<slug>` override,
/// website URLs, Android/iOS app IDs, `core-domains` equivalences, 2FA issuer, or title keywords.
class BrandCatalog extends ChangeNotifier {
  BrandCatalog._();

  static final BrandCatalog instance = BrandCatalog._();

  static const Set<String> _twoPartTlds = {
    'co.uk',
    'org.uk',
    'ac.uk',
    'gov.uk',
    'com.ph',
    'org.ph',
    'gov.ph',
    'edu.ph',
    'net.ph',
    'com.au',
    'net.au',
    'org.au',
    'gov.au',
    'com.sg',
    'org.sg',
    'gov.sg',
    'co.jp',
    'ne.jp',
    'or.jp',
    'com.br',
    'com.mx',
    'com.hk',
    'com.tw',
    'co.nz',
    'co.in',
    'co.kr',
    'com.my',
    'co.id',
    'co.th',
    'com.tr',
  };

  bool _loaded = false;
  Future<void>? _loading;
  final Map<String, BrandEntry> _brands = {};
  final Map<String, String> _domains = {};
  final List<(String, String)> _keywords = [];
  final Map<String, Path> _parsedPaths = {};
  List<BrandEntry> _sorted = const [];

  bool get isLoaded => _loaded;
  List<BrandEntry> get all => _sorted;

  /// Loads `assets/brands/catalog.json` once and notifies listeners when ready.
  Future<void> ensureLoaded({AssetBundle? bundle}) {
    if (_loaded) return Future.value();
    return _loading ??= _load(bundle ?? rootBundle);
  }

  Future<void> _load(AssetBundle bundle) async {
    try {
      final raw = await bundle.loadString('assets/brands/catalog.json');
      loadFromJsonString(raw);
    } on Object {
      // Missing asset in minimal widget tests: leave empty and fall back cleanly.
      _loaded = true;
      notifyListeners();
    }
  }

  /// Populates the catalog from decoded JSON (also callable directly in tests).
  @visibleForTesting
  void loadFromJsonString(String raw) {
    final doc = jsonDecode(raw) as Map<String, Object?>;
    _brands.clear();
    _domains.clear();
    _keywords.clear();
    _parsedPaths.clear();

    final rawBrands = doc['brands'] as Map<String, Object?>? ?? const {};
    for (final e in rawBrands.entries) {
      final list = e.value as List<Object?>;
      final title = list[0]! as String;
      final hex = int.parse(list[1]! as String, radix: 16);
      final pathData = list[2]! as String;
      _brands[e.key] = BrandEntry(
        slug: e.key,
        title: title,
        color: Color(0xFF000000 | hex),
        pathData: pathData,
      );
    }

    final rawDomains = doc['domains'] as Map<String, Object?>? ?? const {};
    for (final e in rawDomains.entries) {
      final slug = e.value as String;
      if (_brands.containsKey(slug)) {
        _domains[e.key.toLowerCase()] = slug;
      }
    }

    final rawKeywords = doc['keywords'] as Map<String, Object?>? ?? const {};
    final kw = <(String, String)>[];
    for (final e in rawKeywords.entries) {
      final slug = e.value as String;
      if (_brands.containsKey(slug)) {
        kw.add((e.key.toLowerCase(), slug));
      }
    }
    // Longest keywords first so "google cloud" beats "google".
    kw.sort((a, b) => b.$1.length.compareTo(a.$1.length));
    _keywords.addAll(kw);

    _sorted = _brands.values.toList()
      ..sort((a, b) => a.title.toLowerCase().compareTo(b.title.toLowerCase()));
    _loaded = true;
    notifyListeners();
  }

  /// Resets the catalog (unit tests only).
  @visibleForTesting
  void resetForTest() {
    _loaded = false;
    _loading = null;
    _brands.clear();
    _domains.clear();
    _keywords.clear();
    _parsedPaths.clear();
    _sorted = const [];
  }

  BrandEntry? bySlug(String slug) => _brands[slug.toLowerCase()];

  /// Cached parsed [Path] for [entry].
  Path pathFor(BrandEntry entry) =>
      _parsedPaths[entry.slug] ??= BrandLogo.parsePath(entry.pathData);

  /// Searches all bundled brands by display title or slug.
  List<BrandEntry> search(String query) {
    final q = query.trim().toLowerCase();
    if (q.isEmpty) return _sorted;
    final prefix = <BrandEntry>[];
    final contains = <BrandEntry>[];
    for (final b in _sorted) {
      final t = b.title.toLowerCase();
      final s = b.slug;
      if (t.startsWith(q) || s.startsWith(q)) {
        prefix.add(b);
      } else if (t.contains(q) || s.contains(q)) {
        contains.add(b);
      }
    }
    return [...prefix, ...contains];
  }

  /// Resolves the best bundled brand for an item.
  ///
  /// Order: explicit `brand:<slug>` override → URLs & app IDs (including `core-domains`
  /// equivalences) → 2FA issuer → title keywords.
  BrandEntry? resolve({
    String? overrideIcon,
    Iterable<String> urls = const [],
    Iterable<String> appIds = const [],
    String? title,
    String? issuer,
    PackRegistry? packs,
  }) {
    if (!_loaded || _brands.isEmpty) return null;

    if (overrideIcon != null) {
      if (overrideIcon.startsWith('icon:')) return null;
      if (overrideIcon.startsWith('brand:')) {
        return bySlug(overrideIcon.substring(6));
      }
    }

    // 1. Collect candidate hosts from URLs and Android/iOS app IDs.
    final hosts = <String>[];
    for (final raw in urls) {
      final h = extractHost(raw);
      if (h != null) hosts.add(h);
    }
    for (final appId in appIds) {
      final a = appId.trim();
      if (a.isEmpty) continue;
      final mapped =
          packs?.domains.appLinks('android', a).firstOrNull?.domain ??
          packs?.domains.appLinks('ios', a).firstOrNull?.domain;
      if (mapped != null) {
        hosts.add(mapped.toLowerCase());
      } else {
        final inferred = _hostFromPackage(a);
        if (inferred != null) hosts.add(inferred);
      }
    }

    for (final host in hosts) {
      final hit = _matchHost(host, packs);
      if (hit != null) return hit;
    }

    // 2. Match 2FA issuer (often exact brand name like "GitHub", "Cloudflare", "TikTok Ads").
    if (issuer != null && issuer.trim().isNotEmpty) {
      final hit = _matchText(issuer);
      if (hit != null) return hit;
    }

    // 3. Match item title (essential for URL-less Keys & Signing / API token items).
    if (title != null && title.trim().isNotEmpty) {
      final hit = _matchText(title);
      if (hit != null) return hit;
    }

    return null;
  }

  BrandEntry? _matchHost(String host, PackRegistry? packs) {
    final clean = host.startsWith('www.') ? host.substring(4) : host;

    // Exact host (catches console.firebase.google.com, mail.google.com, ads.tiktok.com).
    final exact = _domains[clean];
    if (exact != null) return _brands[exact];

    // Strip leading subdomains one level at a time down to registrable domain.
    final parts = clean.split('.');
    for (var i = 1; i < parts.length - 1; i++) {
      final candidate = parts.sublist(i).join('.');
      final hit = _domains[candidate];
      if (hit != null) return _brands[hit];
    }

    final base = baseDomain(clean);
    if (base != null) {
      final baseHit = _domains[base];
      if (baseHit != null) return _brands[baseHit];

      // Check core-domains equivalences (e.g. me.com -> apple.com, transferwise.com -> wise.com).
      if (packs != null) {
        for (final eq in packs.domains.equivalentDomains(base)) {
          final eqHit = _domains[eq.toLowerCase()];
          if (eqHit != null) return _brands[eqHit];
        }
      }

      // Direct slug match on the domain's primary label (length >= 4 avoids short false matches).
      final label = base.split('.').first.replaceAll('-', '');
      if (label.length >= 4 && _brands.containsKey(label)) {
        return _brands[label];
      }
    }
    return null;
  }

  BrandEntry? _matchText(String text) {
    final cleaned = text
        .replaceAll(RegExp(r'\s*\(Alt\s*-\s*[^)]+\)\s*$', caseSensitive: false), '')
        .trim()
        .toLowerCase();
    if (cleaned.isEmpty) return null;
    final lower = cleaned;

    // If text itself looks like a domain (e.g. "namecheap.com (oliverbytes)").
    final domMatch = RegExp(
      r'\b([a-z0-9-]+(?:\.[a-z0-9-]+)+)\b',
    ).firstMatch(lower);
    if (domMatch != null) {
      final hit = _matchHost(domMatch.group(1)!, null);
      if (hit != null) return hit;
    }

    // Exact brand title or slug match (e.g. "GitHub", "Threads", "Instagram").
    final compact = lower.replaceAll(RegExp(r'[^a-z0-9]+'), '');
    if (compact.length >= 3 && _brands.containsKey(compact)) {
      return _brands[compact];
    }

    // Curated keyword match with word boundaries so "aws" never matches "flaws".
    for (final (kw, slug) in _keywords) {
      if (_containsWholeWord(lower, kw)) {
        return _brands[slug];
      }
    }
    return null;
  }

  static bool _containsWholeWord(String haystack, String needle) {
    var start = 0;
    while (true) {
      final idx = haystack.indexOf(needle, start);
      if (idx < 0) return false;
      final beforeOk = idx == 0 || !_isWordChar(haystack.codeUnitAt(idx - 1));
      final afterIdx = idx + needle.length;
      final afterOk =
          afterIdx == haystack.length ||
          !_isWordChar(haystack.codeUnitAt(afterIdx));
      if (beforeOk && afterOk) return true;
      start = idx + 1;
    }
  }

  static bool _isWordChar(int codeUnit) =>
      (codeUnit >= 0x30 && codeUnit <= 0x39) || // 0-9
      (codeUnit >= 0x61 && codeUnit <= 0x7A); // a-z

  /// Extracts a normalized lowercase hostname from a URL, bare domain, or `android://` URI.
  static String? extractHost(String raw) {
    final u = raw.trim();
    if (u.isEmpty) return null;
    if (u.startsWith('android://')) {
      final m = RegExp(r'@([a-zA-Z0-9_.-]+)').firstMatch(u);
      return m == null ? null : _hostFromPackage(m.group(1)!);
    }
    final withScheme = u.contains('://') ? u : 'https://$u';
    final uri = Uri.tryParse(withScheme);
    if (uri == null || uri.host.isEmpty) return null;
    final host = uri.host.toLowerCase().replaceAll(RegExp(r'\.+$'), '');
    return host.isEmpty ? null : host;
  }

  static String? _hostFromPackage(String pkg) {
    final clean = pkg.toLowerCase().replaceAll(RegExp(r'/+$'), '');
    final parts = clean.split('.');
    if (parts.length >= 2 &&
        const {
          'com',
          'org',
          'net',
          'io',
          'ph',
          'app',
          'co',
          'dev',
          'ai',
          'me',
          'tv',
          'gg',
          'ch',
          'us',
        }.contains(parts[0])) {
      return '${parts[1]}.${parts[0]}';
    }
    return null;
  }

  /// Registrable base domain (eTLD+1) for common 1-part and 2-part TLDs.
  static String? baseDomain(String host) {
    final h = host.toLowerCase().replaceAll(RegExp(r'\.+$'), '');
    if (h.isEmpty || h == 'localhost' || RegExp(r'^\d+\.\d+\.\d+\.\d+$').hasMatch(h)) {
      return null;
    }
    final parts = h.split('.');
    if (parts.length < 2) return null;
    if (parts.length == 2) return h;
    final last2 = '${parts[parts.length - 2]}.${parts.last}';
    if (_twoPartTlds.contains(last2) && parts.length >= 3) {
      return '${parts[parts.length - 3]}.$last2';
    }
    return last2;
  }
}
