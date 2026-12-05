// SPDX-License-Identifier: Apache-2.0
import 'dart:convert';

import 'psl.dart';

/// One item produced by an importer. Values are plain strings ready for the vault (which
/// encrypts them); nothing here is logged or persisted by this package.
class ImportedItem {
  ImportedItem({
    required this.templateId,
    required this.title,
    required this.fields,
    this.folder,
    this.tags = const [],
    this.favorite = false,
    this.createdAt,
    this.updatedAt,
    this.customFields = const [],
  });

  final String templateId;
  final String title;
  final String? folder;
  final List<String> tags;
  final bool favorite;
  final String? createdAt;
  final String? updatedAt;

  /// Template field key to value (empty values left out).
  final Map<String, String> fields;

  /// Values with no template field.
  final List<ImportedCustomField> customFields;

  Map<String, Object?> toJson() => {
    'template': templateId,
    'title': title,
    if (folder != null) 'folder': folder,
    if (tags.isNotEmpty) 'tags': tags,
    if (favorite) 'favorite': true,
    if (createdAt != null) 'createdAt': createdAt,
    if (updatedAt != null) 'updatedAt': updatedAt,
    'fields': fields,
    if (customFields.isNotEmpty)
      'customFields': [for (final c in customFields) c.toJson()],
  };
}

/// A value with no template field. [sensitive] values (hidden or concealed fields in the
/// source) are stored masked.
class ImportedCustomField {
  const ImportedCustomField(this.name, this.value, {this.sensitive = false});
  final String name;
  final String value;
  final bool sensitive;

  Map<String, Object?> toJson() => {
    'name': name,
    'value': value,
    if (sensitive) 'sensitive': true,
  };
}

class ImportResult {
  ImportResult(this.items, this.skipped, this.warnings);
  final List<ImportedItem> items;

  /// Records dropped on purpose (a rule with `skip: true`, e.g. folder rows).
  final int skipped;

  /// Records no rule matched, or that could not be read (no values included).
  final List<String> warnings;
}

class ImportFormatException implements Exception {
  ImportFormatException(this.message);
  final String message;
  @override
  String toString() => 'ImportFormatException: $message';
}

/// Runs declarative importers (`dev.liso/importers/*.json`) over CSV or JSON exports.
///
/// The mapping language is data only: column names or a small JSON path syntax
/// (`a.b`, `a[0]`, `a[*]`, `a[?key=value]`, `*` for every value of an object), value sources
/// (`from`, `const`, `concat`, `lookup`) and the fixed transform list in rules.json.
class ImporterEngine {
  const ImporterEngine();

  static final RegExp _scheme = RegExp(
    r'^[a-z][a-z0-9+.-]*://',
    caseSensitive: false,
  );
  static const Set<String> _truthy = {'1', 'true', 'yes', 'y', 'on', 'x'};

  // ------------------------------------------------------------------- CSV

  /// Parses RFC 4180 CSV (quoted fields, doubled quotes, CRLF or LF, optional BOM). Line breaks
  /// inside quoted fields come back as `\n`.
  static List<List<String>> parseCsv(String text, {String delimiter = ','}) {
    var s = text;
    if (s.startsWith('﻿')) s = s.substring(1);
    final rows = <List<String>>[];
    var row = <String>[];
    final field = StringBuffer();
    var inQuotes = false;
    var i = 0;
    var fieldStarted = false;
    void endField() {
      row.add(field.toString());
      field.clear();
      fieldStarted = false;
    }

    void endRow() {
      endField();
      if (!(row.length == 1 && row.first.isEmpty)) rows.add(row);
      row = <String>[];
    }

    while (i < s.length) {
      final c = s[i];
      if (inQuotes) {
        if (c == '"') {
          if (i + 1 < s.length && s[i + 1] == '"') {
            field.write('"');
            i += 2;
            continue;
          }
          inQuotes = false;
          i++;
          continue;
        }
        // Line breaks inside quoted cells become \n whatever the file uses.
        if (c == '\r') {
          field.write('\n');
          i += (i + 1 < s.length && s[i + 1] == '\n') ? 2 : 1;
          continue;
        }
        field.write(c);
        i++;
        continue;
      }
      if (c == '"' && !fieldStarted) {
        inQuotes = true;
        fieldStarted = true;
        i++;
      } else if (c == delimiter) {
        endField();
        i++;
      } else if (c == '\r') {
        endRow();
        i += (i + 1 < s.length && s[i + 1] == '\n') ? 2 : 1;
      } else if (c == '\n') {
        endRow();
        i++;
      } else {
        field.write(c);
        fieldStarted = true;
        i++;
      }
    }
    if (inQuotes) throw ImportFormatException('unterminated quoted field');
    if (field.isNotEmpty || row.isNotEmpty) endRow();
    return rows;
  }

  // ------------------------------------------------------------- JSON paths

  static List<Object?> _segments(String path) {
    final segs = <Object?>[];
    var p = path;
    if (p.startsWith(r'$')) p = p.substring(1);
    if (p.startsWith('.')) p = p.substring(1);
    final re = RegExp(r'([^.\[\]]+)|\[(\*|\d+|\?[^=\]]+=[^\]]*)\]');
    for (final m in re.allMatches(p)) {
      if (m.group(1) != null) {
        segs.add(m.group(1) == '*' ? const _Wildcard() : m.group(1));
      } else {
        final b = m.group(2)!;
        if (b == '*') {
          segs.add(const _Wildcard());
        } else if (b.startsWith('?')) {
          final eq = b.indexOf('=');
          segs.add(_Filter(b.substring(1, eq), b.substring(eq + 1)));
        } else {
          segs.add(int.parse(b));
        }
      }
    }
    return segs;
  }

  /// Every value [path] reaches from [node] (wildcards and filters may give several).
  static List<Object?> select(Object? node, String path) {
    var current = <Object?>[node];
    for (final seg in _segments(path)) {
      final next = <Object?>[];
      for (final n in current) {
        if (seg is String && n is Map) {
          if (n.containsKey(seg)) next.add(n[seg]);
        } else if (seg is int && n is List) {
          if (seg < n.length) next.add(n[seg]);
        } else if (seg is _Wildcard) {
          if (n is List) next.addAll(n);
          if (n is Map) next.addAll(n.values);
        } else if (seg is _Filter && n is List) {
          next.addAll(
            n.where((e) => e is Map && _scalar(e[seg.key]) == seg.value),
          );
        }
      }
      current = next;
    }
    return current;
  }

  /// Like [select], but also returns each value's enclosing objects (nearest first), which
  /// importer paths reach with a leading `^` (`^.name` is the parent object's `name`).
  static List<(Object?, List<Map<Object?, Object?>>)> selectWithParents(
    Object? node,
    String path,
  ) {
    var current = <(Object?, List<Map<Object?, Object?>>)>[(node, const [])];
    for (final seg in _segments(path)) {
      final next = <(Object?, List<Map<Object?, Object?>>)>[];
      for (final (n, parents) in current) {
        final up = n is Map ? [n, ...parents] : parents;
        if (seg is String && n is Map) {
          if (n.containsKey(seg)) next.add((n[seg], up));
        } else if (seg is int && n is List) {
          if (seg < n.length) next.add((n[seg], up));
        } else if (seg is _Wildcard) {
          if (n is List) next.addAll([for (final e in n) (e, up)]);
          if (n is Map) next.addAll([for (final e in n.values) (e, up)]);
        } else if (seg is _Filter && n is List) {
          next.addAll([
            for (final e in n)
              if (e is Map && _scalar(e[seg.key]) == seg.value) (e, up),
          ]);
        }
      }
      current = next;
    }
    return current;
  }

  /// A scalar as text, or an object's scalar values joined (1Password's
  /// `{"email_address": ...}` and address objects in custom fields).
  static String? _flat(Object? v) {
    if (v is! Map) return _scalar(v);
    final parts = [
      for (final x in v.values)
        if (_scalar(x) case final s? when s.trim().isNotEmpty) s.trim(),
    ];
    return parts.isEmpty ? null : parts.join(', ');
  }

  static String? _scalar(Object? v) {
    if (v == null) return null;
    if (v is String) return v;
    if (v is bool) return v.toString();
    if (v is int) return v.toString();
    if (v is double) {
      return v == v.truncateToDouble() && v.isFinite
          ? v.toInt().toString()
          : v.toString();
    }
    return null;
  }

  // ------------------------------------------------------------ transforms

  static String? _iso(String v) {
    final t = v.trim();
    if (t.isEmpty) return null;
    if (RegExp(r'^\d+$').hasMatch(t)) {
      final n = int.parse(t);
      final ms = t.length >= 12 ? n : n * 1000;
      return DateTime.fromMillisecondsSinceEpoch(
        ms,
        isUtc: true,
      ).toIso8601String();
    }
    final d = DateTime.tryParse(t);
    return d?.toUtc().toIso8601String();
  }

  static String? _monthYear(String v) {
    final t = v.trim();
    RegExpMatch? m;
    String fmt(int month, int year) {
      final y = year < 100 ? 2000 + year : year;
      return '${month.toString().padLeft(2, '0')}/$y';
    }

    if ((m = RegExp(r'^(\d{1,2})\s*[/-]\s*(\d{2}|\d{4})$').firstMatch(t)) !=
        null) {
      final month = int.parse(m!.group(1)!);
      if (month >= 1 && month <= 12) return fmt(month, int.parse(m.group(2)!));
    }
    if ((m = RegExp(r'^(\d{4})\s*[/-]\s*(\d{1,2})$').firstMatch(t)) != null) {
      final month = int.parse(m!.group(2)!);
      if (month >= 1 && month <= 12) return fmt(month, int.parse(m.group(1)!));
    }
    if ((m = RegExp(r'^(\d{4})(\d{2})$').firstMatch(t)) != null) {
      final month = int.parse(m!.group(2)!);
      if (month >= 1 && month <= 12) return fmt(month, int.parse(m.group(1)!));
    }
    if ((m = RegExp(r'^(\d{2})(\d{2})$').firstMatch(t)) != null) {
      final month = int.parse(m!.group(1)!);
      if (month >= 1 && month <= 12) return fmt(month, int.parse(m.group(2)!));
    }
    return t.isEmpty ? null : t;
  }

  static List<String> applyTransforms(
    List<String> values,
    List<Object?>? transforms,
  ) {
    var v = values;
    for (final t in transforms ?? const <Object?>[]) {
      final name = t is String
          ? t
          : (t! as Map<String, Object?>)['name']! as String;
      final arg = t is Map ? t['arg'] as String? ?? '' : '';
      v = switch (name) {
        'trim' => v.map((s) => s.trim()).toList(),
        'lower' => v.map((s) => s.toLowerCase()).toList(),
        'upper' => v.map((s) => s.toUpperCase()).toList(),
        'firstLine' => v.map((s) => s.split(RegExp(r'\r?\n')).first).toList(),
        'nullIfEmpty' => v.where((s) => s.trim().isNotEmpty).toList(),
        'boolean' =>
          v
              .map((s) => _truthy.contains(s.trim().toLowerCase()).toString())
              .toList(),
        'number' =>
          v
              .where((s) => num.tryParse(s.trim()) != null)
              .map((s) => s.trim())
              .toList(),
        'epochSecondsToIso' => [
          for (final s in v)
            if (int.tryParse(s.trim()) case final n?)
              DateTime.fromMillisecondsSinceEpoch(
                n * 1000,
                isUtc: true,
              ).toIso8601String(),
        ],
        'epochMillisToIso' => [
          for (final s in v)
            if (int.tryParse(s.trim()) case final n?)
              DateTime.fromMillisecondsSinceEpoch(
                n,
                isUtc: true,
              ).toIso8601String(),
        ],
        'isoDate' => [for (final s in v) ?_iso(s)],
        'first' => v.isEmpty ? <String>[] : [v.first],
        'join' => v.isEmpty ? <String>[] : [v.join(arg)],
        'split' => [
          for (final s in v)
            for (final part in s.split(arg))
              if (part.trim().isNotEmpty) part.trim(),
        ],
        'lines' => [
          for (final s in v)
            for (final part in s.split(RegExp(r'\r?\n')))
              if (part.trim().isNotEmpty) part,
        ],
        'host' => [
          for (final s in v)
            if (Psl.hostOf(s) case final h?) h else s,
        ],
        'httpsIfMissing' => [
          for (final s in v)
            s.trim().isEmpty || _scheme.hasMatch(s.trim())
                ? s
                : 'https://${s.trim()}',
        ],
        'otpauthSecret' => [
          for (final s in v)
            if (s.startsWith('otpauth://'))
              Uri.tryParse(s)?.queryParameters['secret'] ?? s
            else
              s,
        ],
        'stripPrefix' => [
          for (final s in v) s.startsWith(arg) ? s.substring(arg.length) : s,
        ],
        // Text after the first [arg] (empty when it has none): drops a path's first segment,
        // such as a KeePass database's root group name.
        'afterFirst' => [
          for (final s in v)
            if (arg.isNotEmpty && s.contains(arg))
              s.substring(s.indexOf(arg) + arg.length),
        ],
        'monthYear' => [for (final s in v) ?_monthYear(s)],
        _ => throw ImportFormatException('unknown transform $name'),
      };
    }
    return v;
  }

  // ---------------------------------------------------------------- engine

  /// Runs [importer] (decoded importer JSON) over the export [text].
  ImportResult run(Map<String, Object?> importer, String text) {
    final format = importer['format']! as String;
    final rules = (importer['rules']! as List<Object?>)
        .cast<Map<String, Object?>>();
    final items = <ImportedItem>[];
    final warnings = <String>[];
    var skipped = 0;
    final records = <_Record>[];
    Object? root;
    if (format == 'csv') {
      final csv = importer['csv'] as Map<String, Object?>?;
      final ci = csv?['caseInsensitive'] == true;
      final rows = parseCsv(
        text,
        delimiter: csv?['delimiter'] as String? ?? ',',
      );
      if (rows.isEmpty) return ImportResult(const [], 0, const []);
      final header = [for (final h in rows.first) h.trim()];
      for (var r = 1; r < rows.length; r++) {
        final values = <String, String>{};
        final order = <String>[];
        for (var c = 0; c < header.length; c++) {
          final key = ci ? header[c].toLowerCase() : header[c];
          if (values.containsKey(key)) continue;
          values[key] = c < rows[r].length ? rows[r][c] : '';
          order.add(header[c]);
        }
        records.add(
          _Record.csv(values, order, caseInsensitive: ci, row: r + 1),
        );
      }
    } else {
      try {
        root = jsonDecode(text.startsWith('﻿') ? text.substring(1) : text);
      } on FormatException catch (e) {
        throw ImportFormatException('not JSON: ${e.message}');
      }
      final rootPath =
          (importer['json']! as Map<String, Object?>)['root']! as String;
      var n = 0;
      for (final (r, parents) in selectWithParents(root, rootPath)) {
        n++;
        if (r is Map) {
          records.add(
            _Record.json(
              r.cast<String, Object?>(),
              root,
              parents: parents,
              index: n,
            ),
          );
        }
      }
    }

    for (final rec in records) {
      final rule = rules
          .where((r) => r['when'] == null || _matches(r['when'], rec))
          .firstOrNull;
      if (rule == null) {
        warnings.add('${rec.label}: no rule matched');
        continue;
      }
      if (rule['skip'] == true) {
        skipped++;
        continue;
      }
      final used = <String>{};
      String? one(Object? source) {
        if (source == null) return null;
        final v = _evaluate(source, rec, used);
        final s = v.where((e) => e.isNotEmpty).join('\n');
        return s.isEmpty ? null : s;
      }

      final fields = <String, String>{};
      for (final e in (rule['fields']! as Map<String, Object?>).entries) {
        final v = one(e.value);
        if (v != null) fields[e.key] = v;
      }
      final custom = <ImportedCustomField>[];
      final cf = rule['customFields'] as Map<String, Object?>?;
      if (cf != null) {
        for (final entry in [
          for (final v in rec.select(cf['from']! as String))
            if (v is List) ...v else v,
        ]) {
          if (entry is! Map) continue;
          final sub = _Record.json(
            entry.cast<String, Object?>(),
            rec.root,
            parents: const [],
            index: 0,
          );
          if (cf['when'] != null && !_matches(cf['when'], sub)) continue;
          final name = _scalar(
            select(entry, cf['name']! as String).firstOrNull,
          );
          final value = _flat(
            select(entry, cf['value']! as String).firstOrNull,
          );
          if (name != null && value != null && value.isNotEmpty) {
            custom.add(
              ImportedCustomField(
                name,
                value,
                sensitive:
                    cf['sensitive'] != null && _matches(cf['sensitive'], sub),
              ),
            );
          }
        }
      }
      final tags = rule['tags'] == null
          ? <String>[]
          : _evaluate(
              rule['tags'],
              rec,
              used,
            ).where((t) => t.trim().isNotEmpty).map((t) => t.trim()).toList();
      final favorite = one(rule['favorite']);
      final item = ImportedItem(
        templateId: rule['template']! as String,
        title: one(rule['title']) ?? 'Untitled',
        folder: one(rule['folder']),
        tags: tags,
        favorite: favorite != null && _isTruthy(favorite),
        createdAt: one(rule['createdAt']),
        updatedAt: one(rule['updatedAt']),
        fields: fields,
        customFields: custom,
      );
      if (rec.isCsv && (rule['unmapped'] ?? 'customFields') == 'customFields') {
        for (final col in rec.columns) {
          final key = rec.caseInsensitive ? col.toLowerCase() : col;
          if (used.contains(key)) continue;
          final v = rec.csvValues![key] ?? '';
          if (v.trim().isNotEmpty) {
            item.customFields.add(ImportedCustomField(col, v));
          }
        }
      }
      items.add(item);
    }
    return ImportResult(items, skipped, warnings);
  }

  /// `1`, `true`, `yes`... or any positive number (1Password's `favIndex`).
  static bool _isTruthy(String v) {
    final t = v.trim().toLowerCase();
    return _truthy.contains(t) || (num.tryParse(t) ?? 0) > 0;
  }

  bool _matches(Object? cond, _Record rec) {
    final c = cond! as Map<String, Object?>;
    if (c['and'] case final List<Object?> l) {
      return l.every((x) => _matches(x, rec));
    }
    if (c['or'] case final List<Object?> l) {
      return l.any((x) => _matches(x, rec));
    }
    if (c.containsKey('not')) return !_matches(c['not'], rec);
    if (c['exists'] case final String p) {
      return rec.values(p).any((v) => v.isNotEmpty);
    }
    if (c['eq'] case final Map<String, Object?> m) {
      return rec.values(m['path']! as String).contains(m['value']);
    }
    if (c['in'] case final Map<String, Object?> m) {
      final vals = (m['values']! as List<Object?>).cast<String>();
      return rec.values(m['path']! as String).any(vals.contains);
    }
    if (c['startsWith'] case final Map<String, Object?> m) {
      final prefix = m['value']! as String;
      return rec.values(m['path']! as String).any((v) => v.startsWith(prefix));
    }
    return false;
  }

  List<String> _evaluate(Object? source, _Record rec, Set<String> used) {
    final s = source! as Map<String, Object?>;
    if (s.containsKey('const')) return [s['const']! as String];
    if (s['from'] != null) {
      final paths = s['from'] is String
          ? [s['from']! as String]
          : (s['from']! as List<Object?>).cast<String>();
      var values = <String>[];
      for (final p in paths) {
        used.add(rec.caseInsensitive ? p.toLowerCase() : p);
        final v = rec.values(p);
        if (v.any((x) => x.isNotEmpty)) {
          values = v;
          break;
        }
      }
      values = applyTransforms(values, s['transforms'] as List<Object?>?);
      if (values.where((x) => x.isNotEmpty).isEmpty && s['default'] is String) {
        values = [s['default']! as String];
      }
      return values;
    }
    if (s['concat'] case final List<Object?> parts) {
      final joined = [
        for (final p in parts)
          _evaluate(p, rec, used).where((x) => x.isNotEmpty).join('\n'),
      ].where((x) => x.isNotEmpty).join(s['sep'] as String? ?? ' ');
      return applyTransforms(
        joined.isEmpty ? <String>[] : [joined],
        s['transforms'] as List<Object?>?,
      );
    }
    if (s['lookup'] case final Map<String, Object?> l) {
      final key = rec.values(l['from']! as String).firstOrNull;
      if (key == null || key.isEmpty) return const [];
      for (final entry in rec.selectRoot(l['in']! as String)) {
        if (_scalar(select(entry, l['key']! as String).firstOrNull) == key) {
          final v = _scalar(select(entry, l['value']! as String).firstOrNull);
          return v == null ? const [] : [v];
        }
      }
      return const [];
    }
    throw ImportFormatException('unknown value source');
  }

  /// Picks the importer whose `detect` rules best fit [text] (CSV header columns or JSON paths).
  /// Returns null when none fits.
  static Map<String, Object?>? detect(
    Iterable<Map<String, Object?>> importers,
    String text,
  ) {
    final trimmed = text.trimLeft().replaceFirst('﻿', '');
    final isJson = trimmed.startsWith('{') || trimmed.startsWith('[');
    Object? json;
    Set<String>? header;
    if (isJson) {
      try {
        json = jsonDecode(trimmed);
      } on FormatException {
        return null;
      }
    }
    Map<String, Object?>? best;
    var bestScore = 0;
    for (final imp in importers) {
      final detect = imp['detect'] as Map<String, Object?>?;
      if (detect == null) continue;
      var score = 0;
      if (imp['format'] == 'json') {
        if (!isJson) continue;
        final paths = (detect['paths'] as List<Object?>? ?? const [])
            .cast<String>();
        if (paths.isEmpty || !paths.every((p) => select(json, p).isNotEmpty)) {
          continue;
        }
        score = paths.length * 10;
      } else {
        if (isJson) continue;
        final csv = imp['csv'] as Map<String, Object?>?;
        if (header == null) {
          final first = trimmed.split(RegExp(r'\r?\n')).first;
          final rows = parseCsv(
            first,
            delimiter: csv?['delimiter'] as String? ?? ',',
          );
          header = rows.isEmpty ? {} : rows.first.map((h) => h.trim()).toSet();
        }
        final cols = (detect['columns'] as List<Object?>? ?? const [])
            .cast<String>();
        final lowerHeader = header.map((h) => h.toLowerCase()).toSet();
        final present = csv?['caseInsensitive'] == true
            ? cols.every((c) => lowerHeader.contains(c.toLowerCase()))
            : cols.every(header.contains);
        if (cols.isEmpty || !present) continue;
        score = cols.length;
      }
      if (score > bestScore) {
        best = imp;
        bestScore = score;
      }
    }
    return best;
  }
}

class _Wildcard {
  const _Wildcard();
}

class _Filter {
  const _Filter(this.key, this.value);
  final String key;
  final String value;
}

class _Record {
  _Record.csv(
    this.csvValues,
    this.columns, {
    required this.caseInsensitive,
    required int row,
  }) : json = null,
       root = null,
       parents = const [],
       label = 'row $row';
  _Record.json(
    this.json,
    this.root, {
    required this.parents,
    required int index,
  }) : csvValues = null,
       columns = const [],
       caseInsensitive = false,
       label = 'record $index';

  final Map<String, String>? csvValues;
  final List<String> columns;
  final bool caseInsensitive;
  final Map<String, Object?>? json;
  final Object? root;

  /// Enclosing JSON objects, nearest first (`^` in a path).
  final List<Map<Object?, Object?>> parents;
  final String label;

  bool get isCsv => csvValues != null;

  static final RegExp _cellPath = RegExp(r'^([^.\[]+)([.\[].*)$');

  List<Object?> select(String path) {
    if (isCsv) {
      // A cell that holds JSON (NordPass `additional_urls`, `custom_fields`) is addressed as
      // `column[*]` or `column.key`.
      final m = _cellPath.firstMatch(path);
      if (m == null) return const [];
      final key = caseInsensitive ? m.group(1)!.toLowerCase() : m.group(1)!;
      final cell = csvValues![key]?.trim() ?? '';
      if (!(cell.startsWith('[') || cell.startsWith('{'))) return const [];
      try {
        return ImporterEngine.select(jsonDecode(cell), m.group(2)!);
      } on FormatException {
        return const [];
      }
    }
    if (path.startsWith(r'$')) return ImporterEngine.select(root, path);
    if (path.startsWith('^')) {
      var up = 0;
      while (up < path.length && path[up] == '^') {
        up++;
      }
      if (up > parents.length) return const [];
      return ImporterEngine.select(parents[up - 1], path.substring(up));
    }
    return ImporterEngine.select(json, path);
  }

  List<Object?> selectRoot(String path) =>
      isCsv ? const [] : ImporterEngine.select(root, path);

  List<String> values(String path) {
    if (isCsv) {
      final v = csvValues![caseInsensitive ? path.toLowerCase() : path];
      if (v != null) return [v];
      return [for (final x in select(path)) ?ImporterEngine._scalar(x)];
    }
    return [for (final v in select(path)) ?ImporterEngine._scalar(v)];
  }
}
