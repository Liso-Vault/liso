// SPDX-License-Identifier: Apache-2.0
import 'domains.dart';

/// What the audit evaluator sees of a vault item (decrypted in memory by the client; never
/// logged or stored by this package).
class AuditItem {
  const AuditItem({
    required this.id,
    required this.templateId,
    required this.title,
    this.fields = const {},
    this.fieldTypes = const {},
    this.folder,
    this.tags = const [],
    this.urls = const [],
    this.favorite = false,
    this.protected = false,
    this.createdAt,
    this.updatedAt,
    this.passwordUpdatedAt,
  });

  final String id;
  final String templateId;
  final String title;

  /// Field key to value.
  final Map<String, String> fields;

  /// Field key to field type (from the item's template).
  final Map<String, String> fieldTypes;
  final String? folder;
  final List<String> tags;
  final List<String> urls;
  final bool favorite;
  final bool protected;
  final DateTime? createdAt;
  final DateTime? updatedAt;
  final DateTime? passwordUpdatedAt;
}

class AuditFinding {
  const AuditFinding({
    required this.auditId,
    required this.itemId,
    required this.severity,
    required this.title,
    required this.description,
    this.fix,
  });
  final String auditId;
  final String itemId;
  final String severity;
  final String title;
  final String description;
  final String? fix;
}

/// Evaluates the safe predicate language (audits and smart views) over items.
///
/// [strength] scores a password 0 (weak) to 4 (strong), e.g. with zxcvbn; it defaults to a
/// length-and-variety heuristic. Reuse counts are computed across the items given to [forItems].
class PredicateEvaluator {
  PredicateEvaluator._(this._items, this.domains, this.now, this.strength) {
    for (final item in _items) {
      for (final e in item.fields.entries) {
        if (e.value.isEmpty) continue;
        final type = item.fieldTypes[e.key] ?? '';
        (_byType[type] ??= {})[e.value] =
            ((_byType[type] ?? {})[e.value] ?? 0) + 1;
        (_byKey[e.key] ??= {})[e.value] =
            ((_byKey[e.key] ?? {})[e.value] ?? 0) + 1;
      }
    }
  }

  /// An evaluator for [items] (reuse is counted across them).
  factory PredicateEvaluator.forItems(
    List<AuditItem> items, {
    DomainMatcher? domains,
    DateTime? now,
    int Function(String password)? strength,
  }) => PredicateEvaluator._(
    items,
    domains,
    now ?? DateTime.now().toUtc(),
    strength ?? defaultStrength,
  );

  final List<AuditItem> _items;
  final DomainMatcher? domains;
  final DateTime now;
  final int Function(String password) strength;
  final Map<String, Map<String, int>> _byType = {};
  final Map<String, Map<String, int>> _byKey = {};

  /// A conservative 0..4 score from length and character variety (use zxcvbn in the app).
  static int defaultStrength(String p) {
    final classes = [
      RegExp('[a-z]'),
      RegExp('[A-Z]'),
      RegExp('[0-9]'),
      RegExp('[^A-Za-z0-9]'),
    ].where((r) => r.hasMatch(p)).length;
    if (p.length < 8) return 0;
    if (p.length < 10) return classes >= 3 ? 1 : 0;
    if (p.length < 14) return classes >= 3 ? 2 : 1;
    if (p.length < 18) return classes >= 3 ? 3 : 2;
    return classes >= 2 ? 4 : 3;
  }

  List<String> _fieldValues(AuditItem item, Map<String, Object?> ref) {
    if (ref['field'] case final String key) {
      final v = item.fields[key];
      return v == null || v.isEmpty ? const [] : [v];
    }
    final type = ref['fieldType']! as String;
    return [
      for (final e in item.fields.entries)
        if (item.fieldTypes[e.key] == type && e.value.isNotEmpty) e.value,
    ];
  }

  int _reuse(Map<String, Object?> ref, String value) {
    final counts = ref['field'] is String
        ? _byKey[ref['field']]
        : _byType[ref['fieldType']];
    return ((counts ?? const {})[value] ?? 1) - 1;
  }

  List<Object> _operand(AuditItem item, Map<String, Object?> o) {
    if (o.containsKey('field') || o.containsKey('fieldType')) {
      return _fieldValues(item, o);
    }
    if (o['value'] case final Object v) return [v];
    if (o['meta'] case final String m) {
      return switch (m) {
        'title' => [item.title],
        'template' => [item.templateId],
        'folder' => [?item.folder],
        'tags' => item.tags,
        'urls' => item.urls,
        'favorite' => [item.favorite],
        'protected' => [item.protected],
        'createdAt' => [?item.createdAt?.toIso8601String()],
        'updatedAt' => [?item.updatedAt?.toIso8601String()],
        'passwordUpdatedAt' => [
          ?(item.passwordUpdatedAt ?? item.updatedAt)?.toIso8601String(),
        ],
        _ => const [],
      };
    }
    if (o['age'] case final String a) {
      final t = switch (a) {
        'createdAt' => item.createdAt,
        'updatedAt' => item.updatedAt,
        _ => item.passwordUpdatedAt ?? item.updatedAt,
      };
      return t == null ? const [] : [now.difference(t).inDays];
    }
    if (o['strength'] case final Map<String, Object?> ref) {
      return [for (final v in _fieldValues(item, ref)) strength(v)];
    }
    if (o['reuseCount'] case final Map<String, Object?> ref) {
      return [for (final v in _fieldValues(item, ref)) _reuse(ref, v)];
    }
    if (o['length'] case final Map<String, Object?> ref) {
      return [for (final v in _fieldValues(item, ref)) v.runes.length];
    }
    if (o['domainFlag'] case final String flag) {
      final d = domains;
      if (d == null) return [false];
      for (final u in item.urls) {
        final methods = d.twoFactorMethods(u);
        final hit = switch (flag) {
          'twoFactor' => methods.isNotEmpty,
          'twoFactor.totp' => methods.contains('totp'),
          'twoFactor.webauthn' => methods.contains('webauthn'),
          'twoFactor.sms' => methods.contains('sms'),
          'passwordChange' => d.hasPasswordChangePage(u),
          _ => false,
        };
        if (hit) return [true];
      }
      return [false];
    }
    return const [];
  }

  static int? _cmp(Object a, Object b) {
    if (a is num && b is num) return a.compareTo(b);
    if (a is String && b is String) return a.compareTo(b);
    if (a is bool && b is bool) return a == b ? 0 : null;
    return null;
  }

  bool _any(AuditItem item, Object? pair, bool Function(Object, Object) test) {
    final l = (pair! as List<Object?>).cast<Map<String, Object?>>();
    final left = _operand(item, l[0]);
    final right = _operand(item, l[1]);
    for (final a in left) {
      for (final b in right) {
        if (test(a, b)) return true;
      }
    }
    return false;
  }

  /// Whether [item] satisfies predicate [p] (decoded JSON).
  bool matches(AuditItem item, Object? p) {
    final m = p! as Map<String, Object?>;
    if (m['and'] case final List<Object?> l) {
      return l.every((x) => matches(item, x));
    }
    if (m['or'] case final List<Object?> l) {
      return l.any((x) => matches(item, x));
    }
    if (m.containsKey('not')) return !matches(item, m['not']);
    if (m['const'] case final bool b) return b;
    if (m['hasTag'] case final String t) {
      return item.tags.any((x) => x.toLowerCase() == t.toLowerCase());
    }
    if (m['template'] case final List<Object?> ids) {
      return ids.contains(item.templateId);
    }
    if (m['exists'] case final Map<String, Object?> o) {
      return _operand(item, o).any((v) => v is! String || v.isNotEmpty);
    }
    if (m['in'] case final Map<String, Object?> spec) {
      final values = (spec['values']! as List<Object?>)
          .map((v) => v.toString())
          .toSet();
      return _operand(
        item,
        spec['left']! as Map<String, Object?>,
      ).any((v) => values.contains(v.toString()));
    }
    String lc(Object v) => v.toString().toLowerCase();
    return switch (m.keys.single) {
      'eq' => _any(item, m['eq'], (a, b) => _cmp(a, b) == 0),
      'neq' => !_any(item, m['neq'], (a, b) => _cmp(a, b) == 0),
      'lt' => _any(item, m['lt'], (a, b) => (_cmp(a, b) ?? 0) < 0),
      'lte' => _any(
        item,
        m['lte'],
        (a, b) => _cmp(a, b) != null && _cmp(a, b)! <= 0,
      ),
      'gt' => _any(item, m['gt'], (a, b) => (_cmp(a, b) ?? 0) > 0),
      'gte' => _any(
        item,
        m['gte'],
        (a, b) => _cmp(a, b) != null && _cmp(a, b)! >= 0,
      ),
      'startsWith' => _any(
        item,
        m['startsWith'],
        (a, b) => lc(a).startsWith(lc(b)),
      ),
      'endsWith' => _any(item, m['endsWith'], (a, b) => lc(a).endsWith(lc(b))),
      'contains' => _any(item, m['contains'], (a, b) => lc(a).contains(lc(b))),
      _ => false,
    };
  }

  /// Runs decoded audit documents over the items and returns every finding.
  List<AuditFinding> runAudits(Iterable<Map<String, Object?>> audits) {
    final findings = <AuditFinding>[];
    for (final audit in audits) {
      final templates = (audit['templates'] as List<Object?>?)?.cast<String>();
      for (final item in _items) {
        if (templates != null && !templates.contains(item.templateId)) continue;
        if (matches(item, audit['where'])) {
          findings.add(
            AuditFinding(
              auditId: audit['id']! as String,
              itemId: item.id,
              severity: audit['severity']! as String,
              title: audit['title']! as String,
              description: audit['description']! as String,
              fix: audit['fix'] as String?,
            ),
          );
        }
      }
    }
    return findings;
  }
}
