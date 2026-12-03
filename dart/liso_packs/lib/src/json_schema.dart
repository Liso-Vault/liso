// SPDX-License-Identifier: Apache-2.0
import 'dart:convert';

import 'generated/shared_data.g.dart';

/// A validator for the JSON Schema subset that zod 4 emits for the pack schemas
/// (`packages/pack-formats/schemas`). Using the exported schemas keeps Dart and TypeScript
/// accepting exactly the same documents.
class JsonSchemaValidator {
  JsonSchemaValidator(this.schema);

  /// The validator for one of the exported schemas (`template`, `domains`, `pack`...).
  factory JsonSchemaValidator.named(String name) => _cache.putIfAbsent(
    name,
    () => JsonSchemaValidator(
      jsonDecode(kSchemasJson[name] ?? (throw ArgumentError('no schema $name')))
          as Map<String, Object?>,
    ),
  );

  static final Map<String, JsonSchemaValidator> _cache = {};

  final Map<String, Object?> schema;
  final Map<String, RegExp> _patterns = {};

  /// Problems found (empty when valid). Each is `path: message`.
  List<String> validate(Object? value) {
    final errors = <String>[];
    _check(schema, value, r'$', errors);
    return errors;
  }

  bool isValid(Object? value) => validate(value).isEmpty;

  Object? _resolve(String ref) {
    if (!ref.startsWith('#')) throw ArgumentError('external \$ref $ref');
    Object? node = schema;
    for (final part in ref.substring(1).split('/').where((p) => p.isNotEmpty)) {
      node =
          (node! as Map<String, Object?>)[part
              .replaceAll('~1', '/')
              .replaceAll('~0', '~')];
    }
    return node;
  }

  static bool _isInteger(Object? v) =>
      v is int || (v is double && v.isFinite && v == v.truncateToDouble());

  static bool _typeMatches(String type, Object? v) => switch (type) {
    'string' => v is String,
    'integer' => _isInteger(v),
    'number' => v is num,
    'boolean' => v is bool,
    'object' => v is Map,
    'array' => v is List,
    'null' => v == null,
    _ => false,
  };

  static bool _deepEquals(Object? a, Object? b) {
    if (a is num && b is num) return a == b;
    if (a is List && b is List) {
      if (a.length != b.length) return false;
      for (var i = 0; i < a.length; i++) {
        if (!_deepEquals(a[i], b[i])) return false;
      }
      return true;
    }
    if (a is Map && b is Map) {
      if (a.length != b.length) return false;
      for (final k in a.keys) {
        if (!b.containsKey(k) || !_deepEquals(a[k], b[k])) return false;
      }
      return true;
    }
    return a == b;
  }

  void _check(Object? s, Object? v, String path, List<String> errors) {
    if (s == true || s == null) return;
    if (s == false) {
      errors.add('$path: not allowed');
      return;
    }
    final sc = s as Map<String, Object?>;
    final start = errors.length;
    final ref = sc[r'$ref'];
    if (ref is String) _check(_resolve(ref), v, path, errors);

    final type = sc['type'];
    if (type is String && !_typeMatches(type, v)) {
      errors.add('$path: expected $type');
      return;
    }
    if (type is List && !type.cast<String>().any((t) => _typeMatches(t, v))) {
      errors.add('$path: expected ${type.join('|')}');
      return;
    }
    if (sc.containsKey('const') && !_deepEquals(sc['const'], v)) {
      errors.add('$path: expected ${jsonEncode(sc['const'])}');
    }
    final en = sc['enum'];
    if (en is List && !en.any((e) => _deepEquals(e, v))) {
      errors.add('$path: not one of ${jsonEncode(en)}');
    }
    if (v is String) {
      final minL = sc['minLength'];
      final maxL = sc['maxLength'];
      if (minL is int && v.length < minL) {
        errors.add('$path: shorter than $minL');
      }
      if (maxL is int && v.length > maxL) {
        errors.add('$path: longer than $maxL');
      }
      final pattern = sc['pattern'];
      if (pattern is String &&
          !_patterns.putIfAbsent(pattern, () => RegExp(pattern)).hasMatch(v)) {
        errors.add('$path: does not match $pattern');
      }
    }
    if (v is num) {
      final min = sc['minimum'];
      final max = sc['maximum'];
      final exMin = sc['exclusiveMinimum'];
      final exMax = sc['exclusiveMaximum'];
      if (min is num && v < min) errors.add('$path: below $min');
      if (max is num && v > max) errors.add('$path: above $max');
      if (exMin is num && v <= exMin) errors.add('$path: must be above $exMin');
      if (exMax is num && v >= exMax) errors.add('$path: must be below $exMax');
    }
    if (v is List) {
      final minI = sc['minItems'];
      final maxI = sc['maxItems'];
      if (minI is int && v.length < minI) {
        errors.add('$path: fewer than $minI items');
      }
      if (maxI is int && v.length > maxI) {
        errors.add('$path: more than $maxI items');
      }
      if (sc.containsKey('items')) {
        for (var i = 0; i < v.length; i++) {
          _check(sc['items'], v[i], '$path[$i]', errors);
        }
      }
    }
    if (v is Map) {
      final props = (sc['properties'] as Map<String, Object?>?) ?? const {};
      final required = (sc['required'] as List<Object?>?) ?? const [];
      for (final r in required) {
        if (!v.containsKey(r)) errors.add('$path: missing $r');
      }
      final names = sc['propertyNames'];
      final extra = sc['additionalProperties'];
      for (final entry in v.entries) {
        final key = entry.key as String;
        if (names != null) _check(names, key, '$path.$key (name)', errors);
        if (props.containsKey(key)) {
          _check(props[key], entry.value, '$path.$key', errors);
        } else if (extra != null) {
          _check(extra, entry.value, '$path.$key', errors);
        }
      }
    }
    final anyOf = sc['anyOf'] ?? sc['oneOf'];
    if (anyOf is List) {
      final branches = sc['oneOf'] is List ? 'oneOf' : 'anyOf';
      var matches = 0;
      for (final b in anyOf) {
        final sub = <String>[];
        _check(b, v, path, sub);
        if (sub.isEmpty) matches++;
      }
      if (matches == 0 || (branches == 'oneOf' && matches > 1)) {
        errors.add('$path: matches none of the allowed shapes');
      }
    }
    final allOf = sc['allOf'];
    if (allOf is List) {
      for (final b in allOf) {
        _check(b, v, path, errors);
      }
    }
    if (errors.length > start + 20) errors.length = start + 20;
  }
}
