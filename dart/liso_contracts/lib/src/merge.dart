// SPDX-License-Identifier: Apache-2.0
//
// Three-way merge of record payloads: a port of `packages/contracts/src/merge.ts`.
// Both must give identical results for test/fixtures/merge-vectors.json. Rules: RECORDS.md.
import 'dart:math' as math;

import 'models.g.dart';
import 'records.dart';

/// Thrown when two versions cannot be merged (different record types, ids or pack ids).
final class MergeException implements Exception {
  MergeException(this.message);

  final String message;

  @override
  String toString() => 'MergeException: $message';
}

/// Result of [mergeRecordJson].
final class JsonMergeResult {
  const JsonMergeResult(this.record, this.conflicts);

  /// The merged payload JSON.
  final Map<String, Object?> record;

  /// Conflicts found by this merge (also appended to `record['conflicts']`).
  final List<Map<String, Object?>> conflicts;
}

/// Result of [mergeRecord].
final class MergeResult {
  const MergeResult(this.record, this.conflicts);

  final RecordPayload record;
  final List<RecordConflict> conflicts;
}

// ---------------------------------------------------------------------------------------------
// Strategies (same table as MERGE_STRATEGIES in merge.ts)
// ---------------------------------------------------------------------------------------------

sealed class _S {
  const _S();
}

final class _Scalar extends _S {
  const _Scalar();
}

final class _Same extends _S {
  const _Same();
}

final class _Max extends _S {
  const _Max();
}

final class _Min extends _S {
  const _Min();
}

final class _Set extends _S {
  const _Set();
}

final class _Trash extends _S {
  const _Trash();
}

final class _Field extends _S {
  const _Field();
}

final class _Object extends _S {
  const _Object(this.props);
  final Map<String, _S> props;
}

final class _Keyed extends _S {
  const _Keyed(this.key, this.elem);
  final String key;
  final _S elem;
}

final class _History extends _S {
  const _History(this.key, this.sortBy, this.cap);
  final String? key;
  final String sortBy;
  final int cap;
}

const _scalar = _Scalar();
const _same = _Same();
const _set = _Set();

const Map<String, _S> _common = {
  'type': _same,
  'schema': _Max(),
  'id': _same,
  'created_at': _Min(),
  'installed_at': _Min(),
  'updated_at': _Max(),
};

final Map<String, _S> _strategies = {
  'item': _Object({
    ..._common,
    'fields': const _Keyed('id', _Field()),
    'urls': const _Keyed('url', _Object({'url': _same})),
    'app_ids': _set,
    'tags': _set,
    'attachments': _set,
    'trashed_at': const _Trash(),
    'password_history': const _History(null, 'changed_at', maxPasswordHistory),
  }),
  'folder': const _Object(_common),
  'template': const _Object(_common),
  'file_manifest': _Object({..._common, 'file_id': _same}),
  'vault_meta': const _Object(_common),
  'installed_pack': _Object({
    ..._common,
    'pack_id': _same,
    'user_modified_templates': _set,
  }),
  'generator_history': _Object({
    ..._common,
    'entries': const _History('id', 'created_at', maxGeneratorHistory),
  }),
  'settings': _Object({
    ..._common,
    'generator': const _Object({}),
    'prefs': const _Object({}),
  }),
};

// ---------------------------------------------------------------------------------------------
// Engine
// ---------------------------------------------------------------------------------------------

/// Marks a missing key (distinct from JSON `null`).
final class _Absent {
  const _Absent();
}

const Object _absent = _Absent();

bool _isAbsent(Object? v) => identical(v, _absent);

String _canon(Object? v) =>
    _isAbsent(v) ? '\u0000absent' : canonicalRecordJson(v);

bool _eq(Object? a, Object? b) => _canon(a) == _canon(b);

Object? _get(Object? m, String k) =>
    m is Map<String, Object?> && m.containsKey(k) ? m[k] : _absent;

List<Object?> _list(Object? v) => v is List<Object?> ? v : const [];

final class _Ctx {
  final List<Map<String, Object?>> conflicts = [];

  void conflict(List<String> path, Object? b, Object? l, Object? r) {
    final c = <String, Object?>{
      'path': [...path],
    };
    if (!_isAbsent(b) && b != null) c['base'] = b;
    if (!_isAbsent(l) && l != null) c['local'] = l;
    if (!_isAbsent(r) && r != null) c['remote'] = r;
    conflicts.add(c);
  }

  Object? merge(_S s, Object? b, Object? l, Object? r, List<String> path) {
    switch (s) {
      case _Scalar():
        return scalar3(b, l, r, path);
      case _Same():
        if (!_eq(l, r)) {
          throw MergeException(
            '${path.join('.')} differs between local and remote',
          );
        }
        return l;
      case _Max():
      case _Min():
        if (l is! num) return r;
        if (r is! num) return l;
        return s is _Max ? math.max(l, r) : math.min(l, r);
      case _Trash():
        if (_eq(l, r)) return l;
        if (_eq(b, l)) return r;
        if (_eq(b, r)) return l;
        if (l is num && r is num) return math.min(l, r);
        return l is num ? l : r;
      case _Set():
        return set3(b, l, r);
      case _Object(:final props):
        return object3(props, b, l, r, path);
      case _Field():
        final lt = _get(l, 'type');
        final rt = _get(r, 'type');
        if (!_eq(lt, rt)) return scalar3(b, l, r, path);
        return object3(
          {'id': _same, 'value': lt == 'tags' ? _set : _scalar},
          b,
          l,
          r,
          path,
        );
      case _Keyed(:final key, :final elem):
        return keyed3(key, elem, b, l, r, path);
      case _History():
        return history3(s, b, l, r);
    }
  }

  Object? scalar3(Object? b, Object? l, Object? r, List<String> path) {
    if (_eq(l, r)) return l;
    if (_eq(b, l)) return r;
    if (_eq(b, r)) return l;
    conflict(path, b, l, r);
    return l;
  }

  Object? object3(
    Map<String, _S> props,
    Object? b,
    Object? l,
    Object? r,
    List<String> path,
  ) {
    if (l is! Map<String, Object?> || r is! Map<String, Object?>) {
      return scalar3(b, l, r, path);
    }
    final bo = b is Map<String, Object?> ? b : const <String, Object?>{};
    final keys = {...bo.keys, ...l.keys, ...r.keys}.toList()..sort();
    final out = <String, Object?>{};
    for (final k in keys) {
      if (path.isEmpty && k == 'conflicts') continue;
      final v = merge(
        props[k] ?? _scalar,
        _get(bo, k),
        _get(l, k),
        _get(r, k),
        [...path, k],
      );
      if (!_isAbsent(v)) out[k] = v;
    }
    return out;
  }

  Object? set3(Object? b, Object? l, Object? r) {
    if (_isAbsent(l) && _isAbsent(r)) return _absent;
    final bs = _list(b).map(_canon).toSet();
    final ls = _list(l).map(_canon).toSet();
    final rs = _list(r).map(_canon).toSet();
    final out = <Object?>[];
    final seen = <String>{};
    for (final x in _list(l)) {
      final c = _canon(x);
      if (!seen.add(c)) continue;
      if (!bs.contains(c) || rs.contains(c)) out.add(x);
    }
    for (final x in _list(r)) {
      final c = _canon(x);
      if (seen.contains(c) || ls.contains(c)) continue;
      seen.add(c);
      if (!bs.contains(c)) out.add(x);
    }
    return out;
  }

  Object? keyed3(
    String key,
    _S elem,
    Object? b,
    Object? l,
    Object? r,
    List<String> path,
  ) {
    if (_isAbsent(l) && _isAbsent(r)) return _absent;
    (List<String>, Map<String, Map<String, Object?>>) index(Object? v) {
      final order = <String>[];
      final map = <String, Map<String, Object?>>{};
      for (final e in _list(v)) {
        if (e is! Map<String, Object?> || e[key] is! String) {
          throw MergeException(
            '${path.join('.')}: element without string "$key"',
          );
        }
        final k = e[key]! as String;
        if (map.containsKey(k)) continue;
        map[k] = e;
        order.add(k);
      }
      return (order, map);
    }

    final (bk, bm) = index(b);
    final (lk, lm) = index(l);
    final (rk, rm) = index(r);

    final keep = <String>{};
    for (final k in [...lk, ...rk]) {
      final bv = bm[k];
      final lv = lm[k];
      final rv = rm[k];
      if (lv != null && rv != null) {
        keep.add(k);
      } else if (lv != null) {
        if (bv == null || !_eq(bv, lv)) keep.add(k);
      } else if (rv != null) {
        if (bv == null || !_eq(bv, rv)) keep.add(k);
      }
    }

    var sameOrder = lk.length == bk.length;
    for (var i = 0; sameOrder && i < lk.length; i++) {
      if (lk[i] != bk[i]) sameOrder = false;
    }
    final skeleton = sameOrder ? rk : lk;
    final other = sameOrder ? lk : rk;
    final order = [
      for (final k in skeleton)
        if (keep.contains(k)) k,
    ];
    for (var i = 0; i < other.length; i++) {
      final k = other[i];
      if (!keep.contains(k) || order.contains(k)) continue;
      var pos = 0;
      for (var j = i - 1; j >= 0; j--) {
        final idx = order.indexOf(other[j]);
        if (idx >= 0) {
          pos = idx + 1;
          break;
        }
      }
      order.insert(pos, k);
    }

    final out = <Object?>[];
    for (final k in order) {
      final bv = bm[k];
      final lv = lm[k];
      final rv = rm[k];
      final p = [...path, k];
      if (lv != null && rv != null) {
        if (bv != null) {
          out.add(merge(elem, bv, lv, rv, p));
        } else {
          if (!_eq(lv, rv)) conflict(p, _absent, lv, rv);
          out.add(lv);
        }
      } else if (lv != null) {
        if (bv != null) conflict(p, bv, lv, _absent);
        out.add(lv);
      } else if (rv != null) {
        if (bv != null) conflict(p, bv, _absent, rv);
        out.add(rv);
      }
    }
    return out;
  }

  Object? history3(_History s, Object? b, Object? l, Object? r) {
    if (_isAbsent(l) && _isAbsent(r)) return _absent;
    String keyOf(Object? e) {
      final k = s.key != null && e is Map<String, Object?> ? e[s.key] : null;
      return k is String ? k : _canon(e);
    }

    Map<String, Object?> index(Object? v) {
      final m = <String, Object?>{};
      for (final e in _list(v)) {
        m.putIfAbsent(keyOf(e), () => e);
      }
      return m;
    }

    final bm = index(b);
    final lm = index(l);
    final rm = index(r);
    final entries = <(String, Object?)>[];
    for (final k in {...lm.keys, ...rm.keys}) {
      if (bm.containsKey(k) && (!lm.containsKey(k) || !rm.containsKey(k))) {
        continue;
      }
      entries.add((k, lm.containsKey(k) ? lm[k] : rm[k]));
    }
    num at(Object? e) {
      final v = e is Map<String, Object?> ? e[s.sortBy] : null;
      return v is num ? v : 0;
    }

    entries.sort((x, y) {
      final c = at(y.$2).compareTo(at(x.$2));
      return c != 0 ? c : x.$1.compareTo(y.$1);
    });
    return [for (final e in entries.take(s.cap)) e.$2];
  }
}

/// Per record type: optional members where `null` means the same as absent. They are dropped
/// when null before merging, so a schema 1 manifest (no `folder_id`) and a root manifest
/// written with `folder_id: null` compare equal. Mirrors `NULL_IS_ABSENT` in merge.ts.
const Map<String, List<String>> _nullIsAbsent = {
  'file_manifest': ['folder_id'],
  'item': ['icon'],
};

Map<String, Object?> _dropNulls(String type, Map<String, Object?> v) {
  final keys = _nullIsAbsent[type];
  if (keys == null || !keys.any((k) => v.containsKey(k) && v[k] == null)) {
    return v;
  }
  return {
    for (final e in v.entries)
      if (!(keys.contains(e.key) && e.value == null)) e.key: e.value,
  };
}

/// JSON-level three-way merge of record payloads. [base] is the last cleanly synced version
/// (null when there is none), [local] this device's unsynced version, [remote] the server's.
/// Where both changed the same value differently, [local] wins in place and a conflict entry
/// keeps the remote value.
JsonMergeResult mergeRecordJson(
  Map<String, Object?>? base,
  Map<String, Object?> local,
  Map<String, Object?> remote,
) {
  final type = local['type'];
  if (type is! String ||
      type != remote['type'] ||
      (base != null && base['type'] != type)) {
    throw MergeException('record types differ');
  }
  final strategy = _strategies[type];
  if (strategy == null) throw MergeException('unknown record type $type');
  if (base != null) base = _dropNulls(type, base);
  local = _dropNulls(type, local);
  remote = _dropNulls(type, remote);
  final ctx = _Ctx();
  final record = ctx.merge(
    strategy,
    base ?? _absent,
    local,
    remote,
    const [],
  ) as Map<String, Object?>;

  final prior = ctx.set3(
    base == null ? _absent : _get(base, 'conflicts'),
    local['conflicts'] ?? const <Object?>[],
    remote['conflicts'] ?? const <Object?>[],
  ) as List<Object?>;
  final seen = prior.map(_canon).toSet();
  final all = [...prior];
  for (final c in ctx.conflicts) {
    if (seen.add(_canon(c))) all.add(c);
  }
  if (all.isNotEmpty) record['conflicts'] = all;
  return JsonMergeResult(record, ctx.conflicts);
}

/// Typed three-way merge; see [mergeRecordJson].
MergeResult mergeRecord(
  RecordPayload? base,
  RecordPayload local,
  RecordPayload remote,
) {
  final r = mergeRecordJson(base?.toJson(), local.toJson(), remote.toJson());
  return MergeResult(RecordPayload.fromJson(r.record), [
    for (final c in r.conflicts) RecordConflict.fromJson(c),
  ]);
}
