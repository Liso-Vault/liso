// SPDX-License-Identifier: AGPL-3.0-only
// Optional strings on screen: a missing value from the server or an older record shows a
// placeholder, never the word "null" or an empty gap. Not for secret values or for what a
// user is editing: those are shown exactly as stored.

/// The placeholder for a missing value: an em dash, which needs no translation.
const String missingValue = '—';

extension DisplayText on String? {
  /// Whether this holds something worth showing: not null, not blank, and not the literal
  /// "null" that some serializers write for a missing value.
  bool get isUsable {
    final s = this?.trim();
    return s != null && s.isNotEmpty && s != 'null';
  }

  /// This string, or [placeholder] when it is not [isUsable].
  String orPlaceholder([String placeholder = missingValue]) =>
      isUsable ? this! : placeholder;
}
