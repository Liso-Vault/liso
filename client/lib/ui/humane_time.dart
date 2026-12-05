// SPDX-License-Identifier: AGPL-3.0-only
// Dates people read at a glance: "Just now", "5 minutes ago", "Yesterday at 09:12", "12 Mar",
// "12 Mar 2025". Month names and time formats follow the app language (intl date symbols are
// loaded by the Material localizations delegate); the relative phrases are translation keys.
import 'package:intl/intl.dart';

import '../l10n/l10n.dart';

/// The app language for date formats, set by the app root ([setDateLocale]).
String _locale = 'en_US';

/// Called by the app root whenever the app language changes. Only stored here: the date data
/// for it is loaded later by the Material localizations delegate.
void setDateLocale(String languageTag) =>
    _locale = languageTag.replaceAll('-', '_');

/// A format in the app language, falling back to the bare language and then to US English
/// (always available) while date data is not loaded yet or for a language intl lacks.
DateFormat _fmt(DateFormat Function(String locale) make) {
  for (final l in [_locale, _locale.split('_').first, 'en_US']) {
    try {
      return make(l);
    } on Object {
      continue;
    }
  }
  return make('en_US');
}

/// [n] with the app language's digit grouping: "2,266,677" in English, "2.266.677" in German,
/// "22,66,677" in Hindi-style grouping locales. Number symbols ship with intl, so no data
/// needs loading; falls back like [_fmt].
String formatCount(num n) {
  for (final l in [_locale, _locale.split('_').first]) {
    try {
      return NumberFormat.decimalPattern(l).format(n);
    } on Object {
      continue;
    }
  }
  return NumberFormat.decimalPattern('en_US').format(n);
}

/// [n] with exactly [digits] fraction digits and the app language's separators: "1.5" in
/// English, "1,5" in German. Used for sizes ("1,5 MB"); falls back like [formatCount].
String formatDecimal(num n, {int digits = 1}) {
  for (final l in [_locale, _locale.split('_').first]) {
    try {
      return NumberFormat.decimalPatternDigits(
        locale: l,
        decimalDigits: digits,
      ).format(n);
    } on Object {
      continue;
    }
  }
  return NumberFormat.decimalPatternDigits(
    locale: 'en_US',
    decimalDigits: digits,
  ).format(n);
}

bool _sameDay(DateTime a, DateTime b) =>
    a.year == b.year && a.month == b.month && a.day == b.day;

/// "12 Mar" this year, "12 Mar 2025" otherwise.
String humaneDate(DateTime d, {DateTime? now}) {
  final n = now ?? DateTime.now();
  return d.year == n.year
      ? _fmt(DateFormat.MMMd).format(d)
      : _fmt(DateFormat.yMMMd).format(d);
}

/// Always with the year ("4 Mar 2027"): end dates of plans and gifts, which can be a year out.
String dateWithYear(DateTime d) => _fmt(DateFormat.yMMMd).format(d);

/// Clock time in the language's style ("14:05" or "2:05 PM").
String humaneClock(DateTime d) => _fmt(DateFormat.jm).format(d);

/// How long ago [ms] (epoch milliseconds) was: "Just now", "5 minutes ago", "3 hours ago",
/// "Yesterday", "4 days ago", then the date.
String timeAgo(int ms, {DateTime? now}) {
  final n = now ?? DateTime.now();
  final d = DateTime.fromMillisecondsSinceEpoch(ms);
  final diff = n.difference(d);
  if (diff.isNegative || diff.inSeconds < 60) return t('time_just_now');
  if (diff.inMinutes < 60) return tp('time_minutes_ago', diff.inMinutes);
  if (_sameDay(d, n) || diff.inHours < 6) {
    return tp('time_hours_ago', diff.inHours);
  }
  final yesterday = n.subtract(const Duration(days: 1));
  if (_sameDay(d, yesterday)) return t('time_yesterday');
  final days = DateTime(
    n.year,
    n.month,
    n.day,
  ).difference(DateTime(d.year, d.month, d.day)).inDays;
  if (days < 7) return tp('time_days_ago', days);
  return humaneDate(d, now: n);
}

/// A moment with its time of day: "Today at 14:05", "Yesterday at 09:12", "12 Mar at 14:05",
/// and only the date for earlier years.
String humaneDateTime(int ms, {DateTime? now}) {
  final n = now ?? DateTime.now();
  final d = DateTime.fromMillisecondsSinceEpoch(ms);
  final time = humaneClock(d);
  if (_sameDay(d, n)) return t('time_today_at', args: {'time': time});
  if (_sameDay(d, n.subtract(const Duration(days: 1)))) {
    return t('time_yesterday_at', args: {'time': time});
  }
  if (d.year != n.year) return humaneDate(d, now: n);
  return t(
    'time_date_at',
    args: {
      'date': humaneDate(d, now: n),
      'time': time,
    },
  );
}

/// The full, unambiguous form for tooltips: "12 Mar 2026, 14:05".
String fullDateTime(int ms) {
  final d = DateTime.fromMillisecondsSinceEpoch(ms);
  return '${_fmt(DateFormat.yMMMd).format(d)}, ${humaneClock(d)}';
}

/// Parses a stored `YYYY-MM-DD` date field value.
DateTime? parseIsoDate(String? v) {
  if (v == null || v.isEmpty) return null;
  final m = RegExp(r'^(\d{4})-(\d{2})-(\d{2})$').firstMatch(v.trim());
  if (m == null) return null;
  return DateTime(
    int.parse(m.group(1)!),
    int.parse(m.group(2)!),
    int.parse(m.group(3)!),
  );
}

String isoDate(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-'
    '${d.day.toString().padLeft(2, '0')}';

/// A date field value for display: "12 March 2026"; anything that is not `YYYY-MM-DD` (older
/// or imported data) is shown as stored.
String displayDateValue(String v) {
  final d = parseIsoDate(v);
  return d == null ? v : _fmt(DateFormat.yMMMMd).format(d);
}

/// Parses a card expiry (`YYYY-MM`, or `MM/YYYY` and `MM/YY` from older imports).
({int year, int month})? parseMonthYear(String? v) {
  if (v == null) return null;
  final s = v.trim();
  var m = RegExp(r'^(\d{4})-(\d{1,2})$').firstMatch(s);
  if (m != null) return _my(int.parse(m.group(1)!), int.parse(m.group(2)!));
  m = RegExp(r'^(\d{1,2})\s*/\s*(\d{2}|\d{4})$').firstMatch(s);
  if (m != null) {
    final y = int.parse(m.group(2)!);
    return _my(y < 100 ? 2000 + y : y, int.parse(m.group(1)!));
  }
  return null;
}

({int year, int month})? _my(int year, int month) =>
    month >= 1 && month <= 12 ? (year: year, month: month) : null;

/// Stored form of a card expiry: `YYYY-MM`.
String isoMonthYear(int year, int month) =>
    '${year.toString().padLeft(4, '0')}-${month.toString().padLeft(2, '0')}';

/// A card expiry as printed on cards: "03/27".
String displayMonthYear(String v) {
  final p = parseMonthYear(v);
  if (p == null) return v;
  return '${p.month.toString().padLeft(2, '0')}/${(p.year % 100).toString().padLeft(2, '0')}';
}

/// Short month name in the app language ("Mar").
String shortMonthName(int month) =>
    _fmt(DateFormat.MMM).format(DateTime(2000, month));
