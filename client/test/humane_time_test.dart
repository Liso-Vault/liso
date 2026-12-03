// SPDX-License-Identifier: AGPL-3.0-only
// Humane dates: stored formats, card expiry parsing and the relative-time buckets.
import 'package:flutter_test/flutter_test.dart';
import 'package:liso/l10n/l10n.dart';
import 'package:liso/ui/humane_time.dart';

import 'helpers.dart';
import 'widget_helpers.dart';

void main() {
  final now = DateTime(2026, 12, 2, 15, 0);
  int ago(Duration d) => now.subtract(d).millisecondsSinceEpoch;

  testWidgets('relative time buckets, in English', (tester) async {
    await pumpLisoApp(tester, testOverrides(prefs: await testPrefs({})));
    expect(timeAgo(ago(const Duration(seconds: 20)), now: now), 'Just now');
    expect(timeAgo(ago(const Duration(minutes: 5)), now: now), '5 minutes ago');
    expect(timeAgo(ago(const Duration(minutes: 61)), now: now), '1 hour ago');
    expect(timeAgo(ago(const Duration(hours: 20)), now: now), 'Yesterday');
    expect(timeAgo(ago(const Duration(days: 4)), now: now), '4 days ago');
    expect(
      humaneDateTime(ago(const Duration(hours: 2)), now: now),
      'Today at 1:00\u202fPM',
    );
    expect(
      humaneDateTime(ago(const Duration(days: 1)), now: now),
      'Yesterday at 3:00\u202fPM',
    );
    expect(
      timeAgo(DateTime(2026, 3, 12).millisecondsSinceEpoch, now: now),
      'Mar 12',
    );
    expect(
      timeAgo(DateTime(2025, 3, 12).millisecondsSinceEpoch, now: now),
      'Mar 12, 2025',
    );
    expect(
      timeAgo(
        now.add(const Duration(minutes: 3)).millisecondsSinceEpoch,
        now: now,
      ),
      'Just now',
      reason: 'clock skew from another device',
    );
  });

  test('stored dates', () {
    expect(isoDate(DateTime(2026, 3, 7)), '2026-03-07');
    expect(parseIsoDate('2026-03-07'), DateTime(2026, 3, 7));
    expect(parseIsoDate('07/03/2026'), isNull);
    expect(displayDateValue('2026-03-07'), 'March 7, 2026');
    expect(
      displayDateValue('07/03/2026'),
      '07/03/2026',
      reason: 'older data shown as stored',
    );
  });

  test('card expiry in every stored shape', () {
    expect(parseMonthYear('2027-03'), (year: 2027, month: 3));
    expect(parseMonthYear('03/2027'), (year: 2027, month: 3));
    expect(parseMonthYear('3/27'), (year: 2027, month: 3));
    expect(parseMonthYear('13/27'), isNull);
    expect(isoMonthYear(2027, 3), '2027-03');
    expect(displayMonthYear('2027-03'), '03/27');
    expect(displayMonthYear('03/2027'), '03/27');
  });

  test('counts use the app language digit grouping (breach counts)', () {
    addTearDown(() => setDateLocale('en-US'));
    setDateLocale('en-US');
    expect(formatCount(2266677), '2,266,677');
    expect(formatCount(12), '12');
    setDateLocale('de');
    expect(formatCount(2266677), '2.266.677');
    setDateLocale('pt-BR');
    expect(formatCount(2266677), '2.266.677');
    setDateLocale('xx-YY');
    expect(formatCount(2266677), '2,266,677', reason: 'unknown: US English');
  });

  testWidgets('breach count line is grouped', (tester) async {
    await pumpLisoApp(tester, testOverrides(prefs: await testPrefs({})));
    expect(
      t('breach_count', args: {'n': formatCount(2266677)}),
      'Found in 2,266,677 breaches',
    );
    expect(tp('breached_items', 1200), '1,200 breached passwords');
  });
}
