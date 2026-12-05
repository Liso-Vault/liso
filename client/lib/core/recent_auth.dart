// SPDX-License-Identifier: AGPL-3.0-only
// When the user last proved who they are on this device: a successful unlock (unlock screen,
// tray quick unlock) or a successful [reauthenticate]. Agent approvals at ReauthLevel.any use
// it to skip a second prompt right after an unlock (plan 2026-12-04 §4.3 step 3: tap the
// notification, Face ID to unlock, approve without a second Face ID). Memory only; never
// persisted, cleared when the vault locks.
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:liso_sdk/liso_sdk.dart' show LisoState;

import '../state/providers.dart';

/// How long after an unlock or re-authentication an `any`-level agent approval skips its own
/// prompt.
const approvalReauthGrace = Duration(seconds: 10);

class RecentAuth {
  RecentAuth({DateTime Function()? clock}) : _clock = clock ?? DateTime.now;

  final DateTime Function() _clock;
  DateTime? _at;

  /// The last successful unlock or re-authentication, if still remembered.
  DateTime? get lastAt => _at;

  /// Records a successful unlock or re-authentication now.
  void mark() => _at = _clock();

  /// Forgets it (the vault locked, or a skip used it up).
  void clear() => _at = null;

  /// True when the last success was less than [window] ago. A clock that went backwards
  /// counts as not recent.
  bool isWithin(Duration window) {
    final at = _at;
    if (at == null) return false;
    final age = _clock().difference(at);
    return !age.isNegative && age < window;
  }

  /// Uses up a recent success: true (and forgotten, so one unlock skips at most one prompt)
  /// when it was less than [window] ago.
  bool consumeWithin(Duration window) {
    final ok = isWithin(window);
    if (ok) _at = null;
    return ok;
  }
}

/// The app's [RecentAuth]. Cleared whenever the vault stops being unlocked.
final recentAuthProvider = Provider<RecentAuth>((ref) {
  final auth = RecentAuth();
  ref.listen<LisoState?>(lisoStateProvider, (_, next) {
    if (next != LisoState.unlocked) auth.clear();
  });
  return auth;
});
