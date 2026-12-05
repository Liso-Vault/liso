// SPDX-License-Identifier: AGPL-3.0-only
import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:zxcvbnm/languages/en.dart' deferred as en;
import 'package:zxcvbnm/zxcvbnm.dart' deferred as zx;

/// zxcvbn-equivalent strength (0 very weak … 4 strong), used by the password fields, the
/// generator and the health report (as the SDK's `PasswordStrengthEstimator`).
///
/// The zxcvbn dictionaries are about a megabyte of code, so they are a deferred library: on the
/// web they download after the app starts ([load], called from `main`). Until then [score]
/// returns a conservative estimate that never rates a password above "weak".
abstract final class Strength {
  static int Function(String password)? _zxcvbn;
  static Future<void>? _loading;

  /// Loads the dictionaries (idempotent). Native builds load them at once.
  /// A failed load is not cached, so the next call retries (on web a deferred chunk can fail
  /// once, e.g. right after a deploy; caching it would cap every score at 1 until reload).
  static Future<void> load() => _loading ??= () async {
    try {
      await Future.wait([zx.loadLibrary(), en.loadLibrary()]);
      final z = zx.Zxcvbnm(dictionaries: en.dictionaries);
      _zxcvbn = (p) => z(p).score;
    } on Object {
      _loading = null;
      rethrow;
    }
  }();

  static bool get isLoaded => _zxcvbn != null;

  static int score(String password) {
    if (password.isEmpty) return 0;
    final z = _zxcvbn;
    if (z == null) return password.length >= 8 ? 1 : 0;
    // zxcvbn's cost grows with length; past 100 characters the score is 4 anyway.
    if (password.length > 100) return 4;
    return z(password);
  }

  /// en.json key for a score.
  static String labelKey(int score) => switch (score) {
    0 => 'very_weak',
    1 => 'weak',
    2 => 'fair',
    3 => 'good',
    _ => 'strong',
  };
}

/// Completes once [Strength] has its dictionaries; watch it to recompute scores.
final strengthReadyProvider = FutureProvider<void>((ref) => Strength.load());
