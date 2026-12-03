// SPDX-License-Identifier: Apache-2.0
import 'dart:math' as math;

import 'rules.dart';

/// A secret-looking value found in pack data.
class SecretHit {
  const SecretHit(this.path, this.kind);
  final String path;
  final String kind;
}

/// Finds secret-looking literals (same rules as pack-check's secrets.ts).
abstract final class SecretScanner {
  static final PackRules _r = PackRules.instance;
  static final RegExp _split = RegExp(r'[^A-Za-z0-9+/=_-]+');
  static final RegExp _hex = RegExp('^[0-9a-fA-F]{${_r.hexMinLength},}\$');
  static final List<RegExp> _classes = [
    RegExp('[a-z]'),
    RegExp('[A-Z]'),
    RegExp('[0-9]'),
  ];

  /// Shannon entropy in bits per character.
  static double entropy(String s) {
    final counts = <int, int>{};
    for (final r in s.runes) {
      counts[r] = (counts[r] ?? 0) + 1;
    }
    final n = s.runes.length;
    var bits = 0.0;
    for (final c in counts.values) {
      final p = c / n;
      bits -= p * math.log(p) / math.ln2;
    }
    return bits;
  }

  /// The kind of secret [s] looks like, or null.
  static String? scanString(String s) {
    for (final (code, re) in _r.secretPatterns) {
      if (re.hasMatch(s)) return code;
    }
    for (final token in s.split(_split)) {
      if (_hex.hasMatch(token)) return 'hex-secret';
      if (token.length < _r.entropyMinLength ||
          !_r.entropyCharset.hasMatch(token)) {
        continue;
      }
      final classes = _classes.where((c) => c.hasMatch(token)).length;
      if (classes >= 2 && entropy(token) >= _r.entropyMinBits) {
        return 'high-entropy';
      }
    }
    return null;
  }

  /// Every secret-looking string in a decoded JSON document.
  static List<SecretHit> scanJson(Object? doc, [String path = r'$']) {
    final hits = <SecretHit>[];
    if (doc is String) {
      final kind = scanString(doc);
      if (kind != null) hits.add(SecretHit(path, kind));
    } else if (doc is List) {
      for (var i = 0; i < doc.length; i++) {
        hits.addAll(scanJson(doc[i], '$path[$i]'));
      }
    } else if (doc is Map) {
      for (final e in doc.entries) {
        if (_r.secretScanSkipKeys.contains(e.key)) continue;
        hits.addAll(scanJson(e.value, '$path.${e.key}'));
      }
    }
    return hits;
  }
}

/// Validation patterns must compile and avoid catastrophic-backtracking constructs.
abstract final class RegexCheck {
  static final RegExp _nested = RegExp(
    r'\((?:[^()\\]|\\.)*[*+](?:[^()\\]|\\.)*\)[*+{]',
  );
  static final RegExp _backref = RegExp(r'\\[1-9]');
  static final RegExp _lookbehind = RegExp(r'\(\?<');

  /// `regex.invalid`, `regex.unsafe` or null.
  static String? check(String pattern) {
    if (pattern.length > PackRules.instance.maxRegexLength) {
      return 'regex.unsafe';
    }
    try {
      RegExp(pattern);
    } on FormatException {
      return 'regex.invalid';
    }
    if (_nested.hasMatch(pattern) ||
        _backref.hasMatch(pattern) ||
        _lookbehind.hasMatch(pattern)) {
      return 'regex.unsafe';
    }
    return null;
  }
}
