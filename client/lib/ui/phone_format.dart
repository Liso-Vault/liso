// SPDX-License-Identifier: AGPL-3.0-only
// Phone numbers for reading: "+14155550132" shows as "+1 415 555 0132". Display only: the
// stored value and what Copy puts on the clipboard stay exactly as the user typed them.

/// ITU-T E.164 country codes with two digits. Codes are prefix-free: "1" and "7" are the only
/// one-digit codes, these are the two-digit ones, and every other code has three digits.
const _twoDigitCodes = {
  '20', '27', '30', '31', '32', '33', '34', '36', '39', '40', '41', '43', //
  '44', '45', '46', '47', '48', '49', '51', '52', '53', '54', '55', '56', //
  '57', '58', '60', '61', '62', '63', '64', '65', '66', '81', '82', '84', //
  '86', '90', '91', '92', '93', '94', '95', '98', //
};

/// [raw] grouped for reading, or [raw] unchanged when the grouping would be a guess.
///
/// Only a bare international number is regrouped: a leading "+" followed by 8 to 15 digits
/// and nothing else. A value the user already spaced or punctuated, a national number
/// without "+", an extension or any letters is shown as typed. The country code is split off
/// by the E.164 prefix rules; NANP numbers (+1, 11 digits) read "+1 415 555 0132"; other
/// national numbers are split into even blocks of 2 to 4 digits ("+44 791 112 3456").
String formatPhoneForDisplay(String raw) {
  final s = raw.trim();
  if (!RegExp(r'^\+\d{8,15}$').hasMatch(s)) return raw;
  final digits = s.substring(1);
  final ccLength = switch (digits[0]) {
    '1' || '7' => 1,
    _ when _twoDigitCodes.contains(digits.substring(0, 2)) => 2,
    _ => 3,
  };
  final national = digits.substring(ccLength);
  if (national.length < 4) return raw;
  return '+${digits.substring(0, ccLength)} ${_blocks(national).join(' ')}';
}

/// Splits [d] into the fewest blocks of at most 4 digits, as even as possible, shorter blocks
/// first: 7 → 3 4, 8 → 4 4, 9 → 3 3 3, 10 → 3 3 4.
List<String> _blocks(String d) {
  final count = (d.length + 3) ~/ 4;
  final base = d.length ~/ count;
  final longer = d.length % count;
  final out = <String>[];
  var i = 0;
  for (var g = 0; g < count; g++) {
    final len = base + (g >= count - longer ? 1 : 0);
    out.add(d.substring(i, i + len));
    i += len;
  }
  return out;
}
