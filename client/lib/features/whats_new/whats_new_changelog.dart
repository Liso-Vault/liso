// SPDX-License-Identifier: AGPL-3.0-only
// The in-app changelog behind "What's new": one entry per released version, each line a
// translation key with an icon. Add the next version at the top when it ships; keep lines
// short (one line on a phone) and in plain words.
import 'package:material_ui/material_ui.dart' show IconData;
import 'package:material_symbols_icons/symbols.dart';

import '../../core/prefs.dart';

/// One "What's new" row: an icon and the translation key of its text.
typedef WhatsNewLine = (IconData icon, String key);

/// Version (`major.minor.patch`) → what changed in it.
const Map<String, List<WhatsNewLine>> whatsNewChangelog = {
  '2.2.0': [
    (Symbols.notifications_active_rounded, 'whats_new_2_2_0_requests'),
    (Symbols.schedule_rounded, 'whats_new_2_2_0_trust'),
    (Symbols.fingerprint_rounded, 'whats_new_2_2_0_biometrics'),
    (Symbols.bolt_rounded, 'whats_new_2_2_0_quick_panel'),
    (Symbols.visibility_off_rounded, 'whats_new_2_2_0_privacy_cover'),
    (Symbols.upload_file_rounded, 'whats_new_2_2_0_keepass'),
  ],
};

/// `major.minor.patch` as ints, ignoring a `-pre` or `+build` suffix; null when unparsable.
(int, int, int)? parseVersion(String v) {
  final core = v.trim().split(RegExp('[-+]')).first;
  final parts = core.split('.');
  if (parts.isEmpty || parts.length > 3) return null;
  final n = [for (final p in parts) int.tryParse(p)];
  if (n.any((x) => x == null || x < 0)) return null;
  return (n[0]!, n.length > 1 ? n[1]! : 0, n.length > 2 ? n[2]! : 0);
}

/// Negative when [a] < [b], zero when equal, positive when [a] > [b]. Unparsable sorts first.
int compareVersions(String a, String b) {
  final x = parseVersion(a), y = parseVersion(b);
  if (x == null || y == null) return (x == null ? 0 : 1) - (y == null ? 0 : 1);
  if (x.$1 != y.$1) return x.$1 - y.$1;
  if (x.$2 != y.$2) return x.$2 - y.$2;
  return x.$3 - y.$3;
}

/// Every line from versions after [lastSeen] up to and including [current], newest first,
/// so a jump from 2.1.0 to 2.4.0 shows 2.2.0, 2.3.0 and 2.4.0.
List<WhatsNewLine> unseenChanges({
  required String lastSeen,
  required String current,
  Map<String, List<WhatsNewLine>> changelog = whatsNewChangelog,
}) {
  final versions =
      changelog.keys
          .where(
            (v) =>
                compareVersions(v, lastSeen) > 0 &&
                compareVersions(v, current) <= 0,
          )
          .toList()
        ..sort((a, b) => compareVersions(b, a));
  return [for (final v in versions) ...changelog[v]!];
}

/// What to show for [current]: the unseen lines, newest first. Nothing (and the version
/// recorded) when nothing new is listed or after a downgrade.
///
/// No record at all means a vault set up before this feature existed (accounts created from
/// now on are recorded at creation, see [markWhatsNewFreshAccount]): show this version's own
/// entry once. The version is recorded only once the lines are dismissed
/// ([markWhatsNewSeen]), so a lock or crash before then shows them again.
List<WhatsNewLine> pendingWhatsNew(
  AppPrefs prefs,
  String current, {
  Map<String, List<WhatsNewLine>> changelog = whatsNewChangelog,
}) {
  final now = parseVersion(current);
  if (now == null) return const [];
  final lastSeen = prefs.lastSeenWhatsNewVersion;
  final List<WhatsNewLine> lines;
  if (lastSeen == null || parseVersion(lastSeen) == null) {
    lines = [
      for (final e in changelog.entries)
        if (compareVersions(e.key, current) == 0) ...e.value,
    ];
  } else if (compareVersions(current, lastSeen) <= 0) {
    return const [];
  } else {
    lines = unseenChanges(
      lastSeen: lastSeen,
      current: current,
      changelog: changelog,
    );
  }
  if (lines.isEmpty) prefs.lastSeenWhatsNewVersion = current;
  return lines;
}

/// A vault created, restored or paired on this device: it starts on [current], so there is
/// nothing to catch up on.
void markWhatsNewFreshAccount(AppPrefs prefs, String current) =>
    prefs.lastSeenWhatsNewVersion ??= current;

void markWhatsNewSeen(AppPrefs prefs, String current) =>
    prefs.lastSeenWhatsNewVersion = current;
