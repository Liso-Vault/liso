// SPDX-License-Identifier: Apache-2.0
import 'psl.dart';

/// How an item's URL relates to the page or app asking for credentials.
enum DomainMatchKind {
  /// Unrelated (or one side has no usable host).
  none,

  /// Same host.
  exactHost,

  /// Same registrable domain (eTLD+1).
  sameSite,

  /// Different domains in an equivalence group that may drive autofill (first-party or
  /// gallery-reviewed, or confirmed by the user for this item).
  equivalent,

  /// Different domains in a group from an unreviewed pack: offer it, never autofill until the
  /// user confirms the rule for this item (docs/PLAN.md §7 rule 1).
  suggestion,
}

class DomainMatch {
  const DomainMatch(this.kind, [this.groupId]);
  final DomainMatchKind kind;
  final String? groupId;

  /// True when the client may fill without asking.
  bool get autofill =>
      kind == DomainMatchKind.exactHost ||
      kind == DomainMatchKind.sameSite ||
      kind == DomainMatchKind.equivalent;
}

class _Group {
  _Group(this.id, this.domains, this.autofill);
  final String id;
  final Set<String> domains;
  final bool autofill;
}

class AppLink {
  const AppLink(
    this.platform,
    this.appId,
    this.domain, {
    required this.autofill,
  });
  final String platform;
  final String appId;
  final String domain;
  final bool autofill;
}

/// Domain knowledge from installed packs: equivalences (with trust), app links,
/// password-change pages and two-factor support.
class DomainMatcher {
  final Map<String, ({String folder, List<String> tags})> _categories = {};

  ({String folder, List<String> tags})? domainCategoryFor(String registrableDomain) =>
      _categories[registrableDomain];

  final List<_Group> _groups = [];
  final List<AppLink> _apps = [];
  final Map<String, String> _change = {};
  final Map<String, Set<String>> _twoFactor = {};

  /// Clears all loaded domain documents so the registry can rebuild after unloading a pack.
  void clear() {
    _categories.clear();
    _groups.clear();
    _apps.clear();
    _change.clear();
    _twoFactor.clear();
  }

  /// Adds one decoded `domains` document. [elevated] is true for first-party or reviewed packs.
  void addDocument(Map<String, Object?> doc, {required bool elevated}) {
    for (final rule in (doc['rules'] as List<Object?>? ?? const [])
        .cast<Map<String, Object?>>()) {
      final entry = (
        folder: (rule['folder']! as String).trim(),
        tags: List<String>.unmodifiable((rule['tags']! as List).cast<String>().map((t) => t.trim())),
      );
      for (final domain in (rule['domains']! as List).cast<String>()) {
        _categories.putIfAbsent(domain, () => entry);
      }
    }
    for (final g
        in (doc['equivalences'] as List<Object?>? ?? const [])
            .cast<Map<String, Object?>>()) {
      _groups.add(
        _Group(
          '${doc['id']}#${g['id']}',
          (g['domains']! as List<Object?>).cast<String>().toSet(),
          elevated,
        ),
      );
    }
    for (final a
        in (doc['apps'] as List<Object?>? ?? const [])
            .cast<Map<String, Object?>>()) {
      _apps.add(
        AppLink(
          a['platform']! as String,
          a['id']! as String,
          a['domain']! as String,
          autofill: elevated,
        ),
      );
    }
    for (final c
        in (doc['passwordChange'] as List<Object?>? ?? const [])
            .cast<Map<String, Object?>>()) {
      final reg = Psl.registrableDomain(c['domain']! as String);
      final url = c['url']! as String;
      final host = Psl.httpsHost(url);
      // Same rule as the validator: never follow a change URL off the item's site.
      if (reg != null && host != null && Psl.registrableDomain(host) == reg) {
        _change.putIfAbsent(c['domain']! as String, () => url);
      }
    }
    for (final t
        in (doc['twoFactor'] as List<Object?>? ?? const [])
            .cast<Map<String, Object?>>()) {
      final reg = Psl.registrableDomain(t['domain']! as String);
      if (reg == null) continue;
      _twoFactor
          .putIfAbsent(reg, () => {})
          .addAll((t['methods']! as List<Object?>).cast<String>());
    }
  }

  /// The registrable domain of a URL or host.
  static String? siteOf(String urlOrHost) {
    final host = Psl.hostOf(urlOrHost) ?? urlOrHost.trim().toLowerCase();
    return Psl.registrableDomain(host);
  }

  /// How [itemUrl] relates to [pageUrl]. Groups whose id is in [confirmedGroups] (the user
  /// confirmed them for this item) count as [DomainMatchKind.equivalent].
  DomainMatch match(
    String itemUrl,
    String pageUrl, {
    Set<String> confirmedGroups = const {},
  }) {
    final a = Psl.hostOf(itemUrl);
    final b = Psl.hostOf(pageUrl);
    if (a == null || b == null) return const DomainMatch(DomainMatchKind.none);
    if (a == b) return const DomainMatch(DomainMatchKind.exactHost);
    final ra = Psl.registrableDomain(a);
    final rb = Psl.registrableDomain(b);
    if (ra == null || rb == null) {
      return const DomainMatch(DomainMatchKind.none);
    }
    if (ra == rb) return const DomainMatch(DomainMatchKind.sameSite);
    DomainMatch? suggestion;
    for (final g in _groups) {
      if (g.domains.contains(ra) && g.domains.contains(rb)) {
        if (g.autofill || confirmedGroups.contains(g.id)) {
          return DomainMatch(DomainMatchKind.equivalent, g.id);
        }
        suggestion ??= DomainMatch(DomainMatchKind.suggestion, g.id);
      }
    }
    return suggestion ?? const DomainMatch(DomainMatchKind.none);
  }

  /// Domains linked to a native app id.
  List<AppLink> appLinks(String platform, String appId) =>
      _apps.where((l) => l.platform == platform && l.appId == appId).toList();

  /// All elevated equivalent domains for [urlOrHost], if any.
  Set<String> equivalentDomains(String urlOrHost) {
    final site = siteOf(urlOrHost);
    if (site == null) return const {};
    final out = <String>{};
    for (final g in _groups) {
      if (g.autofill && g.domains.contains(site)) out.addAll(g.domains);
    }
    return out;
  }

  /// Where to change the password for [url]: a pack-provided page on the same site, else the
  /// site's `/.well-known/change-password`. Null when the URL has no registrable domain.
  String? passwordChangeUrl(String url) {
    final host = Psl.hostOf(url);
    if (host == null) return null;
    final reg = Psl.registrableDomain(host);
    if (reg == null) return null;
    return _change[host] ??
        _change[reg] ??
        'https://$reg/.well-known/change-password';
  }

  bool hasPasswordChangePage(String url) {
    final host = Psl.hostOf(url);
    final reg = host == null ? null : Psl.registrableDomain(host);
    return reg != null &&
        (_change.containsKey(host) || _change.containsKey(reg));
  }

  /// Two-factor methods the site behind [url] supports (empty when unknown).
  Set<String> twoFactorMethods(String url) {
    final site = siteOf(url);
    return site == null ? const {} : (_twoFactor[site] ?? const {});
  }
}
