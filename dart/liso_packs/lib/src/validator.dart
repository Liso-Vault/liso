// SPDX-License-Identifier: Apache-2.0
import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'directory_reader_stub.dart' if (dart.library.io) 'directory_reader_io.dart';
import 'generated/shared_data.g.dart';
import 'json_schema.dart';
import 'psl.dart';
import 'rules.dart';
import 'secrets.dart';
import 'svg.dart';

/// Who stands behind a pack. Only first-party packs may use the reserved `dev.liso.` and
/// `liso.` namespaces; only first-party and gallery-reviewed packs get autofill equivalences.
enum PackTrust {
  firstParty('first-party'),
  reviewed('reviewed'),
  thirdParty('third-party');

  const PackTrust(this.label);
  final String label;

  static PackTrust parse(String s) => values.firstWhere(
    (t) => t.label == s,
    orElse: () => throw ArgumentError('trust $s'),
  );
}

enum IssueSeverity { error, warning, info }

/// One problem found in a pack. [code] values match pack-check's (packages/pack-formats codes.ts).
class PackIssue {
  const PackIssue(this.code, this.severity, this.message, [this.file]);
  final String code;
  final IssueSeverity severity;
  final String message;
  final String? file;

  @override
  String toString() => '${severity.name} $code ${file ?? ''}: $message';
}

/// A file of a pack: path relative to the pack root (forward slashes) and its bytes.
class PackFile {
  PackFile(this.path, this.bytes);
  PackFile.text(this.path, String text)
    : bytes = Uint8List.fromList(utf8.encode(text));
  final String path;
  final Uint8List bytes;
}

/// An equivalence group and whether it may drive autofill.
class EquivalenceGroup {
  const EquivalenceGroup(
    this.id,
    this.owner,
    this.domains, {
    required this.autofill,
  });
  final String id;
  final String owner;
  final List<String> domains;

  /// False: suggestion only, never autofills until the user confirms it per item (PLAN §7).
  final bool autofill;
}

/// The parts of a checked pack other packs may refer to.
class CheckedPackRefs {
  const CheckedPackRefs({
    required this.id,
    required this.templates,
    required this.wordlists,
    required this.policies,
  });
  final String? id;

  /// Template id to its decoded JSON.
  final Map<String, Map<String, Object?>> templates;
  final Set<String> wordlists;
  final Set<String> policies;
}

class PackCheckResult {
  PackCheckResult({
    required this.trust,
    required this.strict,
    required this.errors,
    required this.warnings,
    required this.notices,
    required this.packId,
    required this.packTitle,
    required this.kinds,
    required this.pluginName,
    required this.pluginVersion,
    required this.equivalences,
    required this.fileCount,
    required this.byteCount,
    required this.refs,
    required this.documents,
  });

  final PackTrust trust;
  final bool strict;
  final List<PackIssue> errors;
  final List<PackIssue> warnings;
  final List<PackIssue> notices;
  final String? packId;
  final String? packTitle;
  final Map<String, int> kinds;
  final String? pluginName;
  final String? pluginVersion;
  final List<EquivalenceGroup> equivalences;
  final int fileCount;
  final int byteCount;
  final CheckedPackRefs refs;

  /// Schema-valid documents by kind (`templates`, `domains`...), path to decoded JSON.
  final Map<String, Map<String, Map<String, Object?>>> documents;

  bool get ok => errors.isEmpty;
}

/// Validates Liso Content Packs with the same rules and issue codes as `@liso/pack-check`.
abstract final class PackValidator {
  static final PackRules _r = PackRules.instance;
  static final Set<String> _protected = {
    ...((jsonDecode(kProtectedDomainsJson) as Map<String, Object?>)['domains']!
            as List<Object?>)
        .cast<String>(),
  };
  static const _packFile = 'dev.liso/pack.json';
  static const _kinds = [
    'templates',
    'blueprints',
    'domains',
    'policies',
    'wordlists',
    'importers',
    'audits',
    'themes',
    'icons',
    'cliPlugins',
  ];
  static const _kindDirs = {
    'templates': 'templates',
    'blueprints': 'blueprints',
    'domains': 'domains',
    'policies': 'policies',
    'wordlists': 'wordlists',
    'importers': 'importers',
    'audits': 'audits',
    'looks/themes': 'themes',
    'looks/icons': 'icons',
    'cli-plugins': 'cliPlugins',
  };
  static const _schemaForKind = {
    'templates': 'template',
    'blueprints': 'blueprint',
    'domains': 'domains',
    'policies': 'policy',
    'importers': 'importer',
    'audits': 'audit',
    'themes': 'theme',
    'cliPlugins': 'cli-plugin',
  };
  static const _pluginFields = {
    r'$schema',
    'name',
    'version',
    'description',
    'author',
    'homepage',
    'repository',
    'license',
    'keywords',
    'extensions',
  };
  static const _layoutTypes = {'section', 'divider', 'spacer'};
  static final RegExp _fileName = RegExp(r'^[A-Za-z0-9][A-Za-z0-9._-]*$');
  static final RegExp _semver = RegExp(
    r'^(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)(-[0-9A-Za-z.-]+)?(\+[0-9A-Za-z.-]+)?$',
  );

  /// Reads a folder into pack files; symlinks are listed in the second value, never followed.
  /// Needs `dart:io` (throws [UnsupportedError] on the web, where packs come from assets).
  static (List<PackFile>, List<String>) readDirectory(String dir) => readPackDirectory(dir);

  /// Checks a pack folder.
  static PackCheckResult checkDirectory(
    String dir, {
    bool strict = false,
    PackTrust trust = PackTrust.thirdParty,
    List<CheckedPackRefs> context = const [],
  }) {
    final (files, symlinks) = readDirectory(dir);
    return check(
      files,
      symlinks: symlinks,
      strict: strict,
      trust: trust,
      context: context,
    );
  }

  /// Why a pack-relative path is unsafe, or null.
  static String? pathProblem(String path) {
    if (path.isEmpty || path.length > 255) return 'empty or too long';
    if (path.startsWith('/') || RegExp('^[A-Za-z]:').hasMatch(path)) {
      return 'absolute path';
    }
    if (path.contains(r'\')) return 'backslash in path';
    if (RegExp(r'[\x00-\x1f\x7f]').hasMatch(path)) {
      return 'control character in path';
    }
    final segs = path.split('/');
    if (segs.any((s) => s.isEmpty || s == '.' || s == '..')) {
      return 'path traversal';
    }
    if (segs.any((s) => s.length > 100)) return 'segment too long';
    return null;
  }

  static String? _decode(Uint8List bytes) {
    try {
      return utf8.decode(bytes);
    } on FormatException {
      return null;
    }
  }

  static double _luminance(String hex) {
    final c = [
      1,
      3,
      5,
    ].map((i) => int.parse(hex.substring(i, i + 2), radix: 16) / 255);
    final lin = c
        .map(
          (v) => v <= 0.03928
              ? v / 12.92
              : math.pow((v + 0.055) / 1.055, 2.4).toDouble(),
        )
        .toList();
    return 0.2126 * lin[0] + 0.7152 * lin[1] + 0.0722 * lin[2];
  }

  /// WCAG 2 contrast ratio of two `#RRGGBB` colors (alpha ignored).
  static double contrast(String a, String b) {
    final la = _luminance(a);
    final lb = _luminance(b);
    return (math.max(la, lb) + 0.05) / (math.min(la, lb) + 0.05);
  }

  /// Depth and node count of a predicate (same as pack-formats `predicateSize`).
  static (int, int) predicateSize(Object? p, [int depth = 1]) {
    if (p is! Map) return (depth, 1);
    final List<Object?> children = p['and'] is List
        ? p['and'] as List<Object?>
        : p['or'] is List
        ? p['or'] as List<Object?>
        : p.containsKey('not') && p['not'] != null
        ? [p['not']]
        : const [];
    var maxDepth = depth;
    var nodes = 1;
    for (final c in children) {
      final (d, n) = predicateSize(c, depth + 1);
      maxDepth = math.max(maxDepth, d);
      nodes += n;
    }
    return (maxDepth, nodes);
  }

  /// Problems with a wordlist file, or null.
  static String? wordlistProblem(Uint8List bytes) {
    if (bytes.length > _r.maxWordlistBytes) {
      return 'over ${_r.maxWordlistBytes} bytes';
    }
    final text = _decode(bytes);
    if (text == null) return 'not UTF-8';
    final lines = text.split('\n');
    if (lines.isNotEmpty && lines.last.isEmpty) lines.removeLast();
    final words = <String>{};
    for (var i = 0; i < lines.length; i++) {
      final raw = lines[i];
      final line = raw.endsWith('\r') ? raw.substring(0, raw.length - 1) : raw;
      final word = line.replaceFirst(RegExp(r'^[0-9]+\t'), '');
      if (!RegExp(r'^\S+$').hasMatch(word)) {
        return 'line ${i + 1} is not a single word';
      }
      if (!words.add(word)) return 'line ${i + 1} repeats $word';
    }
    if (words.length < _r.minWordlistWords) {
      return 'fewer than ${_r.minWordlistWords} words';
    }
    return null;
  }

  /// Words of a wordlist file (EFF dice prefixes removed).
  static List<String> wordlistWords(String text) => [
    for (final raw in text.split('\n'))
      if (raw.trim().isNotEmpty)
        raw.replaceAll('\r', '').replaceFirst(RegExp(r'^[0-9]+\t'), ''),
  ];

  /// Problems with a SKILL.md, or null.
  static String? skillProblem(String text, String folder) {
    final m = RegExp(r'^﻿?---\r?\n([\s\S]*?)\r?\n---\r?\n?([\s\S]*)$')
        .firstMatch(text);
    if (m == null) {
      return 'SKILL.md must start with front matter between --- lines';
    }
    final meta = <String, String>{};
    for (final line in m.group(1)!.split(RegExp(r'\r?\n'))) {
      final kv = RegExp(r'^([A-Za-z0-9_-]+):\s*(.*)$').firstMatch(line);
      if (kv != null) {
        meta[kv.group(1)!] = kv
            .group(2)!
            .trim()
            .replaceFirstMapped(
              RegExp(r'''^(["'])(.*)\1$'''),
              (x) => x.group(2)!,
            );
      }
    }
    final name = meta['name'] ?? '';
    if (!RegExp(r'^[a-z0-9][a-z0-9_-]{0,62}$').hasMatch(name)) {
      return 'name must be lowercase letters, digits, - or _';
    }
    if (name != folder) return 'name $name must match its folder $folder';
    if ((meta['description'] ?? '').isEmpty) return 'description is required';
    return null;
  }

  static List<String> _folderPaths(Object? folders, [String prefix = '']) {
    final out = <String>[];
    for (final f in (folders as List<Object?>?) ?? const []) {
      final m = f! as Map<String, Object?>;
      final p = prefix.isEmpty ? m['name']! as String : '$prefix/${m['name']}';
      out
        ..add(p)
        ..addAll(_folderPaths(m['children'], p));
    }
    return out;
  }

  static void _collect(
    Object? doc,
    String key,
    List<String> out, {
    required bool lists,
  }) {
    if (doc is List) {
      for (final v in doc) {
        _collect(v, key, out, lists: lists);
      }
    } else if (doc is Map) {
      for (final e in doc.entries) {
        if (e.key == key && !lists && e.value is String) {
          out.add(e.value as String);
        } else if (e.key == key && lists && e.value is List) {
          out.addAll((e.value as List<Object?>).cast<String>());
        } else {
          _collect(e.value, key, out, lists: lists);
        }
      }
    }
  }

  /// Validates the files of one pack.
  static PackCheckResult check(
    List<PackFile> files, {
    List<String> symlinks = const [],
    bool strict = false,
    PackTrust trust = PackTrust.thirdParty,
    List<CheckedPackRefs> context = const [],
  }) {
    final issues = <PackIssue>[];
    void add(String code, IssueSeverity s, String message, [String? file]) =>
        issues.add(PackIssue(code, s, message, file));
    const err = IssueSeverity.error;

    // --- paths, counts, sizes
    final byPath = <String, PackFile>{};
    final lower = <String>{};
    var bytes = 0;
    for (final s in symlinks) {
      add('path.symlink', err, 'symlinks are not allowed', s);
    }
    for (final f in files) {
      final why = pathProblem(f.path);
      if (why != null) {
        add('path.unsafe', err, why, f.path);
        continue;
      }
      if (!lower.add(f.path.toLowerCase())) {
        add('path.duplicate', err, 'two files differ only in case', f.path);
      }
      byPath[f.path] = f;
      bytes += f.bytes.length;
      if (f.bytes.length > _r.maxFileBytes) {
        add('file.size', err, 'file is over ${_r.maxFileBytes} bytes', f.path);
      }
    }
    if (files.length + symlinks.length > _r.maxFiles) {
      add('file.too-many', err, 'more than ${_r.maxFiles} files');
    }
    if (bytes > _r.maxBytes) {
      add('file.too-large', err, 'more than ${_r.maxBytes} bytes');
    }

    (bool, Object?) readJson(String path) {
      final f = byPath[path];
      if (f == null) return (false, null);
      final text = _decode(f.bytes);
      if (text == null) {
        add('json.invalid', err, 'not UTF-8', path);
        return (false, null);
      }
      try {
        return (true, jsonDecode(text));
      } on FormatException catch (e) {
        add('json.invalid', err, e.message, path);
        return (false, null);
      }
    }

    // --- plugin.json
    Map<String, Object?>? plugin;
    if (!byPath.containsKey('plugin.json')) {
      add('plugin.missing', err, 'plugin.json is missing');
    } else {
      final (ok, raw) = readJson('plugin.json');
      if (ok) {
        final problems = JsonSchemaValidator.named('plugin').validate(raw);
        if (problems.isNotEmpty) {
          add('plugin.schema', err, problems.take(3).join('; '), 'plugin.json');
        } else {
          plugin = raw! as Map<String, Object?>;
          for (final k in plugin.keys) {
            if (!_pluginFields.contains(k)) {
              add(
                'plugin.unknown-field',
                IssueSeverity.warning,
                'unknown field $k',
                'plugin.json',
              );
            }
          }
        }
      }
    }

    // --- layout
    final kindFiles = {for (final k in _kinds) k: <String>[]};
    final skillDirs = <String>{};
    var hasPackDir = false;
    for (final path in byPath.keys) {
      final segs = path.split('/');
      final top = segs.first;
      if (segs.length == 1) {
        if (!_r.topLevelAllowed.contains(path)) {
          add(
            'path.unknown',
            IssueSeverity.warning,
            'unexpected file at the pack root',
            path,
          );
        }
        continue;
      }
      if (path == '.claude-plugin/plugin.json') continue;
      if (!_r.topLevelDirsAllowed.contains(top)) {
        add(
          'path.unknown',
          IssueSeverity.warning,
          'unexpected folder at the pack root',
          path,
        );
        continue;
      }
      if (top == 'skills') {
        if (segs.length >= 3) {
          skillDirs.add(segs[1]);
        } else {
          add(
            'path.unknown',
            IssueSeverity.warning,
            'skills/ holds one folder per skill',
            path,
          );
        }
        continue;
      }
      if (top != 'dev.liso') continue;
      hasPackDir = true;
      if (path == _packFile) continue;
      final name = segs.last;
      final dir = segs.sublist(1, segs.length - 1).join('/');
      final kind = _kindDirs[dir];
      final dot = name.lastIndexOf('.');
      final ext = dot >= 0 ? name.substring(dot) : '';
      final allowed = kind == null ? null : _r.kindDirs[dir];
      if (kind == null ||
          allowed == null ||
          !allowed.contains(ext) ||
          !_fileName.hasMatch(name)) {
        add(
          'path.unknown',
          err,
          'not a known pack file (see the kind folders in FORMAT.md)',
          path,
        );
        continue;
      }
      kindFiles[kind]!.add(path);
    }
    for (final l in kindFiles.values) {
      l.sort();
    }

    final extensions = plugin?['extensions'] as Map<String, Object?>?;
    final ext = extensions?['dev.liso'];
    if (plugin != null && hasPackDir && ext == null) {
      add(
        'plugin.extension-missing',
        err,
        'dev.liso/ exists but plugin.json has no extensions["dev.liso"]',
        'plugin.json',
      );
    }
    if (plugin != null && ext != null && !byPath.containsKey(_packFile)) {
      add('pack.missing', err, 'dev.liso/pack.json is missing');
    }
    if (ext != null) {
      final e = ext as Map<String, Object?>;
      final okExt =
          e['pack'] == _packFile &&
          e.keys.every((k) => k == 'pack' || k == 'minAppVersion') &&
          (!e.containsKey('minAppVersion') ||
              (e['minAppVersion'] is String &&
                  _semver.hasMatch(e['minAppVersion']! as String)));
      if (!okExt) {
        add(
          'plugin.schema',
          err,
          'extensions.dev.liso must be {pack, minAppVersion?}',
          'plugin.json',
        );
      }
    }

    // --- mcp.json
    if (byPath.containsKey('mcp.json')) {
      final (ok, raw) = readJson('mcp.json');
      if (ok) {
        final problems = JsonSchemaValidator.named('mcp').validate(raw);
        if (problems.isNotEmpty) {
          add('mcp.schema', err, problems.take(3).join('; '), 'mcp.json');
        }
      }
    }

    // --- skills
    for (final s in skillDirs.toList()..sort()) {
      final path = 'skills/$s/SKILL.md';
      final f = byPath[path];
      final text = f == null ? null : _decode(f.bytes);
      final problem = text == null
          ? 'SKILL.md is missing or not UTF-8'
          : skillProblem(text, s);
      if (problem != null) add('skill.invalid', err, problem, path);
    }

    // --- pack.json
    Map<String, Object?>? manifest;
    if (byPath.containsKey(_packFile)) {
      final (ok, raw) = readJson(_packFile);
      if (ok) {
        final problems = JsonSchemaValidator.named('pack').validate(raw);
        if (problems.isNotEmpty) {
          add('pack.schema', err, problems.take(3).join('; '), _packFile);
        } else {
          manifest = raw! as Map<String, Object?>;
        }
        for (final h in SecretScanner.scanJson(raw)) {
          add(
            'secret.literal',
            err,
            '${h.path} looks like a ${h.kind}',
            _packFile,
          );
        }
      }
    }
    final packId = manifest?['id'] as String?;
    if (packId != null &&
        packId.startsWith(_r.reservedPackIdPrefix) &&
        trust != PackTrust.firstParty) {
      add(
        'id.reserved',
        err,
        'pack ids starting with ${_r.reservedPackIdPrefix} are first-party',
        _packFile,
      );
    }
    if (manifest != null) {
      final kinds = manifest['kinds']! as Map<String, Object?>;
      for (final k in _kinds) {
        final declared = (kinds[k] as num?)?.toInt() ?? 0;
        final actual = kindFiles[k]!.length;
        if (declared != actual) {
          add(
            'pack.kinds-mismatch',
            err,
            'kinds.$k says $declared, the pack has $actual',
            _packFile,
          );
        }
      }
    }

    // --- parse kind documents
    final docs = <String, Map<String, Map<String, Object?>>>{};
    for (final entry in _schemaForKind.entries) {
      final out = <String, Map<String, Object?>>{};
      for (final path in kindFiles[entry.key]!) {
        final (ok, raw) = readJson(path);
        if (!ok) continue;
        final problems = JsonSchemaValidator.named(entry.value).validate(raw);
        if (problems.isNotEmpty) {
          add('schema.invalid', err, problems.take(3).join('; '), path);
        } else {
          out[path] = raw! as Map<String, Object?>;
        }
      }
      docs[entry.key] = out;
    }
    Iterable<MapEntry<String, Map<String, Object?>>> of(String kind) =>
        docs[kind]!.entries;

    // --- ids
    final ids = <String, String>{};
    for (final kind in _schemaForKind.keys) {
      for (final e in of(kind)) {
        final id = e.value['id']! as String;
        if (ids.containsKey(id)) {
          add('id.duplicate', err, 'id $id is also used by ${ids[id]}', e.key);
        } else {
          ids[id] = e.key;
        }
        if (id.startsWith(_r.reservedItemIdPrefix) &&
            trust != PackTrust.firstParty) {
          add(
            'id.reserved',
            err,
            'ids starting with ${_r.reservedItemIdPrefix} are first-party',
            e.key,
          );
        }
      }
    }

    // --- reference resolution
    final localTemplates = {
      for (final e in of('templates')) e.value['id']! as String: e.value,
    };
    final localPolicies = {
      for (final e in of('policies')) e.value['id']! as String,
    };
    final localWordlists = {
      for (final p in kindFiles['wordlists']!)
        p.substring(p.lastIndexOf('/') + 1, p.length - 4),
    };
    final reserved = _r.reservedItemIdPrefix;
    (bool, Map<String, Object?>?) findTemplate(String id) {
      final local = localTemplates[id];
      if (local != null) return (true, local);
      for (final c in context) {
        final t = c.templates[id];
        if (t != null) return (true, t);
      }
      if (id.startsWith(reserved) && context.isEmpty) return (true, null);
      return (false, null);
    }

    Map<String, Object?>? refTemplate(String id, String path, String where) {
      final (found, t) = findTemplate(id);
      if (!found) {
        add('ref.unresolved', err, '$where: template $id not found', path);
      }
      return t;
    }

    void refField(
      Map<String, Object?>? tpl,
      String key,
      String path,
      String where,
    ) {
      if (tpl == null) return;
      final fields = (tpl['fields']! as List<Object?>)
          .cast<Map<String, Object?>>();
      if (!fields.any((f) => f['key'] == key)) {
        add(
          'ref.unresolved',
          err,
          '$where: ${tpl['id']} has no field $key',
          path,
        );
      }
    }

    void refPolicy(String id, String path, String where) {
      if (localPolicies.contains(id) ||
          context.any((c) => c.policies.contains(id))) {
        return;
      }
      if (id.startsWith(reserved) && context.isEmpty) return;
      add('ref.unresolved', err, '$where: policy $id not found', path);
    }

    final iconFiles = kindFiles['icons']!.toSet();
    void refIcons(Object? doc, String path) {
      final icons = <String>[];
      _collect(doc, 'icon', icons, lists: false);
      for (final i in icons) {
        if (i.startsWith('looks/') && !iconFiles.contains('dev.liso/$i')) {
          add('ref.unresolved', err, 'icon $i not found', path);
        }
      }
    }

    if (manifest != null) refIcons(manifest, _packFile);

    // --- secret scan
    for (final kind in [
      'templates',
      'blueprints',
      'policies',
      'importers',
      'audits',
      'cliPlugins',
    ]) {
      for (final e in of(kind)) {
        for (final h in SecretScanner.scanJson(e.value)) {
          add('secret.literal', err, '${h.path} looks like a ${h.kind}', e.key);
        }
      }
    }

    // --- templates
    for (final e in of('templates')) {
      final path = e.key;
      final doc = e.value;
      refIcons(doc, path);
      final keys = <String>{};
      final fields = (doc['fields']! as List<Object?>)
          .cast<Map<String, Object?>>();
      for (var i = 0; i < fields.length; i++) {
        final f = fields[i];
        final type = f['type']! as String;
        final key = f['key'] as String?;
        final layout = _layoutTypes.contains(type);
        if (!layout && (key == null || key.isEmpty)) {
          add(
            'template.key-missing',
            err,
            'fields[$i] ($type) needs a key',
            path,
          );
        }
        if (key != null && key.isNotEmpty) {
          if (!keys.add(key)) {
            add(
              'template.key-duplicate',
              err,
              'field key $key is used twice',
              path,
            );
          }
        }
        final choices = f['choices'] as List<Object?>?;
        if (type == 'choices' && (choices == null || choices.isEmpty)) {
          add(
            'template.choices-missing',
            err,
            'fields[$i] has type choices but no choices',
            path,
          );
        }
        final min = f['min'] as num?;
        final max = f['max'] as num?;
        if (min != null && max != null && min > max) {
          add('range.invalid', err, 'fields[$i] min is above max', path);
        }
        final validation = f['validation'] as Map<String, Object?>?;
        if (validation != null) {
          final r = RegexCheck.check(validation['pattern']! as String);
          if (r != null) add(r, err, 'fields[$i].validation.pattern', path);
        }
        final generator = f['generator'] as String?;
        if (generator != null) {
          refPolicy(generator, path, 'fields[$i].generator');
        }
      }
      final primary = doc['primaryField'] as String?;
      if (primary != null) {
        final pf = fields.where((f) => f['key'] == primary).firstOrNull;
        if (pf == null || _layoutTypes.contains(pf['type'])) {
          add(
            'template.primary-field',
            err,
            'primaryField $primary is not a field',
            path,
          );
        }
      }
    }

    // --- blueprints
    for (final e in of('blueprints')) {
      final path = e.key;
      final doc = e.value;
      refIcons(doc, path);
      final folders = _folderPaths(doc['folders']).toSet();
      final items = (doc['items'] as List<Object?>? ?? const [])
          .cast<Map<String, Object?>>();
      for (var i = 0; i < items.length; i++) {
        refTemplate(items[i]['template']! as String, path, 'items[$i]');
        final folder = items[i]['folder'] as String?;
        if (folder != null && !folders.contains(folder)) {
          add(
            'ref.unresolved',
            err,
            'items[$i].folder $folder is not in folders',
            path,
          );
        }
      }
      final views = (doc['smartViews'] as List<Object?>? ?? const [])
          .cast<Map<String, Object?>>();
      for (var i = 0; i < views.length; i++) {
        final (depth, nodes) = predicateSize(views[i]['where']);
        if (depth > _r.maxPredicateDepth || nodes > _r.maxPredicateNodes) {
          add(
            'predicate.limits',
            err,
            'smartViews[$i] is too deep or too large',
            path,
          );
        }
        final refs = <String>[];
        _collect(views[i]['where'], 'template', refs, lists: true);
        for (final r in refs) {
          refTemplate(r, path, 'smartViews[$i]');
        }
      }
    }

    // --- domains
    final equivalences = <EquivalenceGroup>[];
    final seenDomains = <String, String>{};
    final elevated =
        trust == PackTrust.firstParty || trust == PackTrust.reviewed;
    for (final e in of('domains')) {
      final path = e.key;
      final doc = e.value;
      for (final g
          in (doc['equivalences'] as List<Object?>? ?? const [])
              .cast<Map<String, Object?>>()) {
        final id = g['id']! as String;
        final domains = (g['domains']! as List<Object?>).cast<String>();
        var hijack = false;
        for (final d in domains) {
          if (Psl.registrableDomain(d) != d) {
            add(
              'domain.not-registrable',
              err,
              '$id: $d is not a registrable domain (eTLD+1)',
              path,
            );
          }
          if (seenDomains.containsKey(d)) {
            add(
              'domain.duplicate',
              err,
              '$d is in groups ${seenDomains[d]} and $id',
              path,
            );
          } else {
            seenDomains[d] = id;
          }
          if (!elevated && _protected.contains(d)) hijack = true;
        }
        if (hijack) {
          add(
            'domain.hijack',
            err,
            '$id: a ${trust.label} pack may not add equivalences for protected domains',
            path,
          );
        } else if (!elevated) {
          add(
            'domain.suggestion-only',
            IssueSeverity.info,
            '$id: suggestion only; never autofills until the user confirms',
            path,
          );
        }
        equivalences.add(
          EquivalenceGroup(
            id,
            g['owner']! as String,
            domains,
            autofill: elevated,
          ),
        );
      }
      final apps = (doc['apps'] as List<Object?>? ?? const [])
          .cast<Map<String, Object?>>();
      for (var i = 0; i < apps.length; i++) {
        final domain = apps[i]['domain']! as String;
        final reg = Psl.registrableDomain(domain);
        if (reg == null) {
          add(
            'domain.not-registrable',
            err,
            'apps[$i]: $domain is a public suffix',
            path,
          );
        }
        if (!elevated &&
            (_protected.contains(domain) ||
                (reg != null && _protected.contains(reg)))) {
          add(
            'domain.hijack',
            err,
            'apps[$i]: a ${trust.label} pack may not link apps to $domain',
            path,
          );
        }
      }
      for (final (key, label) in [
        ('formHints', 'formHints'),
        ('twoFactor', 'twoFactor'),
      ]) {
        final list = (doc[key] as List<Object?>? ?? const [])
            .cast<Map<String, Object?>>();
        for (var i = 0; i < list.length; i++) {
          final domain = list[i]['domain']! as String;
          if (Psl.registrableDomain(domain) == null) {
            add(
              'domain.not-registrable',
              err,
              '$label[$i]: $domain is a public suffix',
              path,
            );
          }
        }
      }
      for (final rule in (doc['rules'] as List<Object?>? ?? const [])
          .cast<Map<String, Object?>>()) {
        for (final domain in (rule['domains']! as List).cast<String>()) {
          if (Psl.registrableDomain(domain) != domain) {
            add('domain.not-registrable', err, 'rules: $domain is not registrable', path);
          }
        }
      }
      final change = (doc['passwordChange'] as List<Object?>? ?? const [])
          .cast<Map<String, Object?>>();
      for (var i = 0; i < change.length; i++) {
        final domain = change[i]['domain']! as String;
        final url = change[i]['url']! as String;
        final reg = Psl.registrableDomain(domain);
        final host = Psl.httpsHost(url);
        if (reg == null) {
          add(
            'domain.not-registrable',
            err,
            'passwordChange[$i]: $domain is a public suffix',
            path,
          );
        } else if (host == null || Psl.registrableDomain(host) != reg) {
          add(
            'domain.change-url-mismatch',
            err,
            'passwordChange[$i]: $url is not on $reg',
            path,
          );
        }
      }
    }

    // --- policies and wordlists
    final requires = (manifest?['requires'] as List<Object?>? ?? const [])
        .cast<String>();
    void refWordlist(String ref, String path) {
      final slash = ref.indexOf('/');
      if (slash < 0) {
        if (!localWordlists.contains(ref)) {
          add('ref.unresolved', err, 'wordlist $ref not found', path);
        }
        return;
      }
      final packRef = ref.substring(0, slash);
      final name = ref.substring(slash + 1);
      final ctx = context.where((c) => c.id == packRef).firstOrNull;
      if (ctx != null
          ? !ctx.wordlists.contains(name)
          : !requires.contains(packRef)) {
        add(
          'ref.unresolved',
          err,
          'wordlist $ref not found (list $packRef in requires)',
          path,
        );
      }
    }

    for (final e in of('policies')) {
      final path = e.key;
      final doc = e.value;
      final kind = doc['kind']! as String;
      final range =
          (kind == 'passphrase' ? doc['words'] : doc['length'])!
              as Map<String, Object?>;
      final min = (range['min']! as num).toInt();
      final max = (range['max']! as num).toInt();
      final def = (range['default']! as num).toInt();
      if (min > max || def < min || def > max) {
        add('range.invalid', err, 'min <= default <= max is required', path);
      }
      if (kind == 'password') {
        final classes = [
          'lower',
          'upper',
          'digits',
          'symbols',
        ].where((k) => doc[k] == true).length;
        if (classes == 0) {
          add(
            'range.invalid',
            err,
            'at least one character class is required',
            path,
          );
        }
        if (((doc['minEach'] as num?)?.toInt() ?? 0) * classes > min) {
          add(
            'range.invalid',
            err,
            'minEach for every class does not fit the minimum length',
            path,
          );
        }
      }
      if (kind == 'passphrase') refWordlist(doc['wordlist']! as String, path);
    }
    for (final path in kindFiles['wordlists']!) {
      final problem = wordlistProblem(byPath[path]!.bytes);
      if (problem != null) add('wordlist.invalid', err, problem, path);
    }

    // --- importers
    for (final e in of('importers')) {
      final path = e.key;
      final doc = e.value;
      final format = doc['format']! as String;
      if (format == 'json' && doc['json'] == null) {
        add('importer.config', err, 'json importers need json.root', path);
      }
      if (format == 'csv' && doc['json'] != null) {
        add('importer.config', err, 'csv importers cannot have json', path);
      }
      if (format == 'json' && doc['csv'] != null) {
        add('importer.config', err, 'json importers cannot have csv', path);
      }
      final rules = (doc['rules']! as List<Object?>)
          .cast<Map<String, Object?>>();
      for (var i = 0; i < rules.length; i++) {
        final tpl = refTemplate(
          rules[i]['template']! as String,
          path,
          'rules[$i]',
        );
        for (final key in (rules[i]['fields']! as Map<String, Object?>).keys) {
          refField(tpl, key, path, 'rules[$i].fields');
        }
      }
    }

    // --- audits
    for (final e in of('audits')) {
      final path = e.key;
      final doc = e.value;
      final (depth, nodes) = predicateSize(doc['where']);
      if (depth > _r.maxPredicateDepth || nodes > _r.maxPredicateNodes) {
        add('predicate.limits', err, 'where is too deep or too large', path);
      }
      final refs = [
        ...(doc['templates'] as List<Object?>? ?? const []).cast<String>(),
      ];
      _collect(doc['where'], 'template', refs, lists: true);
      for (final r in refs) {
        refTemplate(r, path, 'templates');
      }
    }

    // --- looks
    var defaults = 0;
    final themeIds = {for (final e in of('themes')) e.value['id']! as String};
    for (final e in of('themes')) {
      final path = e.key;
      final doc = e.value;
      if (doc['default'] == true) defaults++;
      final pair = doc['pair'] as String?;
      if (pair != null && !themeIds.contains(pair)) {
        add('ref.unresolved', err, 'pair $pair not found', path);
      }
      final t = (doc['tokens']! as Map<String, Object?>).cast<String, String>();
      final pairs = [
        ('text', t['text']!, t['background']!, _r.minTextContrast),
        ('text on surface', t['text']!, t['surface']!, _r.minTextContrast),
        ('onPrimary', t['onPrimary']!, t['primary']!, _r.minTextContrast),
        ('primary', t['primary']!, t['background']!, _r.minLargeContrast),
      ];
      for (final (name, fg, bg, min) in pairs) {
        final c = contrast(fg, bg);
        if (c < min) {
          add(
            'theme.contrast',
            IssueSeverity.warning,
            '$name contrast ${c.toStringAsFixed(2)} is below $min',
            path,
          );
        }
      }
    }
    if (defaults > 1) {
      add(
        'theme.default-multiple',
        err,
        'more than one theme says default',
        _packFile,
      );
    }
    for (final path in kindFiles['icons']!) {
      final f = byPath[path]!;
      if (f.bytes.length > _r.maxSvgBytes) {
        add('svg.invalid', err, 'icon is over ${_r.maxSvgBytes} bytes', path);
        continue;
      }
      final text = _decode(f.bytes);
      if (text == null) {
        add('svg.invalid', err, 'not UTF-8', path);
        continue;
      }
      final r = SvgSanitizer.check(text);
      if (r.code != null) {
        add(r.code!, err, r.problems.take(3).join('; '), path);
      }
    }

    // --- cli plugins
    for (final e in of('cliPlugins')) {
      final path = e.key;
      final doc = e.value;
      final tpl = refTemplate(doc['template']! as String, path, 'template');
      final names = <String>{};
      for (final env
          in (doc['env'] as List<Object?>? ?? const [])
              .cast<Map<String, Object?>>()) {
        final name = env['name']! as String;
        if (_r.blockedEnv.contains(name) ||
            _r.blockedEnvPrefixes.any(name.startsWith)) {
          add('cli.env-blocked', err, '$name cannot be set by a pack', path);
        }
        if (!names.add(name)) {
          add('cli.duplicate', err, '$name is bound twice', path);
        }
        refField(tpl, env['field']! as String, path, 'env $name');
      }
      for (final flag
          in (doc['flags'] as List<Object?>? ?? const [])
              .cast<Map<String, Object?>>()) {
        final name = flag['flag']! as String;
        if (!names.add(name)) {
          add('cli.duplicate', err, '$name is bound twice', path);
        }
        refField(tpl, flag['field']! as String, path, 'flag $name');
      }
    }

    // --- result
    IssueSeverity severityOf(PackIssue i) =>
        strict && i.severity == IssueSeverity.warning
        ? IssueSeverity.error
        : i.severity;
    final errors = [
      for (final i in issues)
        if (severityOf(i) == IssueSeverity.error)
          PackIssue(i.code, IssueSeverity.error, i.message, i.file),
    ];
    final warnings = issues
        .where((i) => severityOf(i) == IssueSeverity.warning)
        .toList();
    final notices = issues
        .where((i) => i.severity == IssueSeverity.info)
        .toList();
    final kinds = <String, int>{
      for (final k in _kinds)
        if (kindFiles[k]!.isNotEmpty) k: kindFiles[k]!.length,
    };
    docs['wordlists'] = {};
    return PackCheckResult(
      trust: trust,
      strict: strict,
      errors: errors,
      warnings: warnings,
      notices: notices,
      packId: packId,
      packTitle: manifest?['title'] as String?,
      kinds: kinds,
      pluginName: plugin?['name'] as String?,
      pluginVersion: plugin?['version'] as String?,
      equivalences: equivalences,
      fileCount: files.length,
      byteCount: bytes,
      refs: CheckedPackRefs(
        id: packId,
        templates: localTemplates,
        wordlists: localWordlists,
        policies: localPolicies,
      ),
      documents: docs,
    );
  }
}
