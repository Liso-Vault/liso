// SPDX-License-Identifier: Apache-2.0
import 'dart:convert';

import 'audit.dart';
import 'domains.dart';
import 'importer.dart';
import 'model/pack.dart';
import 'model/template.dart';
import 'svg.dart';
import 'validator.dart';

/// A pack failed validation and was not loaded.
class PackRejectedException implements Exception {
  PackRejectedException(this.result);
  final PackCheckResult result;
  @override
  String toString() =>
      'PackRejectedException: ${result.packId ?? result.pluginName ?? 'pack'}: '
      '${result.errors.map((e) => e.code).toSet().join(', ')}';
}

/// Loads packs (validating each with [PackValidator]) and answers what the app needs:
/// templates, importers, audits, domain matching, themes, generator policies and wordlists.
class PackRegistry {
  final List<LoadedPack> _packs = [];
  final DomainMatcher domains = DomainMatcher();

  List<LoadedPack> get packs => List.unmodifiable(_packs);

  List<CheckedPackRefs> get _refs => [for (final p in _packs) p.result.refs];

  /// Validates and loads one pack from its files (for example the app's bundled assets).
  /// Throws [PackRejectedException] when it does not pass. [strict] treats warnings as errors.
  LoadedPack loadFiles(
    List<PackFile> files, {
    PackTrust trust = PackTrust.thirdParty,
    bool strict = false,
    List<String> symlinks = const [],
  }) {
    final result = PackValidator.check(
      files,
      symlinks: symlinks,
      trust: trust,
      strict: strict,
      context: _refs,
    );
    if (!result.ok || result.packId == null) {
      throw PackRejectedException(result);
    }
    final byPath = {for (final f in files) f.path: f};
    final manifest = jsonDecode(
      utf8.decode(byPath['dev.liso/pack.json']!.bytes),
    ) as Map<String, Object?>;
    List<Map<String, Object?>> docs(String kind) =>
        result.documents[kind]!.values.toList();
    final wordlists = <String, List<String>>{};
    final icons = <String, String>{};
    for (final f in files) {
      if (f.path.startsWith('dev.liso/wordlists/') && f.path.endsWith('.txt')) {
        final name = f.path.substring(
          'dev.liso/wordlists/'.length,
          f.path.length - 4,
        );
        wordlists[name] = PackValidator.wordlistWords(utf8.decode(f.bytes));
      } else if (f.path.startsWith('dev.liso/looks/icons/')) {
        final r = SvgSanitizer.sanitize(utf8.decode(f.bytes));
        if (r.sanitized != null) {
          icons[f.path.substring('dev.liso/'.length)] = r.sanitized!;
        }
      }
    }
    final pack = LoadedPack(
      id: result.packId!,
      title: manifest['title']! as String,
      summary: manifest['summary']! as String,
      icon: manifest['icon']! as String,
      version: result.pluginVersion ?? '0.0.0',
      trust: trust,
      result: result,
      templates: [
        for (final t in docs('templates'))
          Template.fromJson(t, packId: result.packId!),
      ],
      blueprints: docs('blueprints'),
      domains: docs('domains'),
      policies: docs('policies'),
      wordlists: wordlists,
      importers: docs('importers'),
      audits: docs('audits'),
      themes: [for (final t in docs('themes')) ThemeTokens.fromJson(t)],
      cliPlugins: [for (final c in docs('cliPlugins')) CliPlugin.fromJson(c)],
      icons: icons,
    );
    _packs.removeWhere((p) => p.id == pack.id);
    _packs.add(pack);
    final elevated =
        trust == PackTrust.firstParty || trust == PackTrust.reviewed;
    for (final d in pack.domains) {
      domains.addDocument(d, elevated: elevated);
    }
    return pack;
  }

  /// Removes a loaded pack by [packId] and rebuilds domain rules from the remaining packs.
  bool unload(String packId) {
    final before = _packs.length;
    _packs.removeWhere((p) => p.id == packId);
    if (_packs.length == before) return false;
    domains.clear();
    for (final p in _packs) {
      final elevated =
          p.trust == PackTrust.firstParty || p.trust == PackTrust.reviewed;
      for (final d in p.domains) {
        domains.addDocument(d, elevated: elevated);
      }
    }
    return true;
  }

  /// Validates and loads a pack folder.
  LoadedPack loadDirectory(
    String dir, {
    PackTrust trust = PackTrust.thirdParty,
    bool strict = false,
  }) {
    final (files, symlinks) = PackValidator.readDirectory(dir);
    return loadFiles(files, trust: trust, strict: strict, symlinks: symlinks);
  }

  /// Loads several first-party pack folders in dependency-friendly order (wordlists and vault
  /// first), as the app does for its bundled packs.
  static PackRegistry loadBundled(List<String> dirs, {bool strict = true}) {
    final registry = PackRegistry();
    final ordered = [...dirs]..sort((a, b) => _rank(a).compareTo(_rank(b)));
    for (final d in ordered) {
      registry.loadDirectory(d, trust: PackTrust.firstParty, strict: strict);
    }
    return registry;
  }

  static int _rank(String dir) => dir.endsWith('core-wordlists')
      ? 0
      : dir.endsWith('core-vault')
      ? 1
      : dir.endsWith('core-domains')
      ? 2
      : 3;

  // ------------------------------------------------------------ templates

  List<Template> get templates => [for (final p in _packs) ...p.templates];

  Template? template(String id) =>
      templates.where((t) => t.id == id).firstOrNull;

  /// The template for a Liso v1 category (`liso.v1.<category>`).
  Template? legacyTemplate(String v1Category) =>
      template('liso.v1.$v1Category');

  List<Map<String, Object?>> get blueprints => [
    for (final p in _packs) ...p.blueprints,
  ];

  // ------------------------------------------------------------ importers

  List<Map<String, Object?>> get importers => [
    for (final p in _packs) ...p.importers,
  ];

  Map<String, Object?>? importer(String id) =>
      importers.where((i) => i['id'] == id).firstOrNull;

  /// The importer whose detect rules best match [text], or null.
  Map<String, Object?>? detectImporter(String text) =>
      ImporterEngine.detect(importers, text);

  /// Runs importer [id] over [text] (for zip containers such as 1PUX, pass the entry the importer
  /// names in `container.entry`). Imported items whose template is unknown are dropped with a
  /// warning.
  ImportResult runImporter(String id, String text) {
    final imp = importer(id) ?? (throw ArgumentError('no importer $id'));
    final r = const ImporterEngine().run(imp, text);
    final known = r.items.where((i) => template(i.templateId) != null).toList();
    return ImportResult(known, r.skipped, [
      ...r.warnings,
      if (known.length != r.items.length)
        '${r.items.length - known.length} item(s) use unknown templates',
    ]);
  }

  // --------------------------------------------------------------- audits

  List<Map<String, Object?>> get audits => [
    for (final p in _packs) ...p.audits,
  ];

  /// Runs every installed audit (or those in [only]) over [items].
  List<AuditFinding> runAudits(
    List<AuditItem> items, {
    Set<String>? only,
    DateTime? now,
    int Function(String password)? strength,
  }) => PredicateEvaluator.forItems(
    items,
    domains: domains,
    now: now,
    strength: strength,
  ).runAudits(audits.where((a) => only == null || only.contains(a['id'])));

  /// Items matching a smart view or any predicate.
  List<AuditItem> filter(
    List<AuditItem> items,
    Object? predicate, {
    DateTime? now,
  }) {
    final e = PredicateEvaluator.forItems(items, domains: domains, now: now);
    return items.where((i) => e.matches(i, predicate)).toList();
  }

  // ---------------------------------------------------- looks and policies

  List<ThemeTokens> get themes => [for (final p in _packs) ...p.themes];

  ThemeTokens? get defaultTheme =>
      themes.where((t) => t.isDefault).firstOrNull ?? themes.firstOrNull;

  List<Map<String, Object?>> get policies => [
    for (final p in _packs) ...p.policies,
  ];

  Map<String, Object?>? policy(String id) =>
      policies.where((p) => p['id'] == id).firstOrNull;

  /// Words of a wordlist ref: `name` within [fromPack], or `<pack-id>/<name>`.
  List<String>? wordlist(String ref, {String? fromPack}) {
    final slash = ref.indexOf('/');
    final packId = slash < 0 ? fromPack : ref.substring(0, slash);
    final name = slash < 0 ? ref : ref.substring(slash + 1);
    for (final p in _packs) {
      if ((packId == null || p.id == packId) && p.wordlists.containsKey(name)) {
        return p.wordlists[name];
      }
    }
    return null;
  }

  List<CliPlugin> get cliPlugins => [for (final p in _packs) ...p.cliPlugins];
}
