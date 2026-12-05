// SPDX-License-Identifier: AGPL-3.0-only
import 'package:flutter_test/flutter_test.dart';
import 'package:liso/ui/phone_format.dart';

void main() {
  test('bare international numbers are grouped for reading', () {
    expect(formatPhoneForDisplay('+14155550132'), '+1 415 555 0132');
    expect(formatPhoneForDisplay('+447911123456'), '+44 791 112 3456');
    expect(formatPhoneForDisplay('+994501234567'), '+994 501 234 567');
    expect(formatPhoneForDisplay('+35312345678'), '+353 1234 5678');
  });

  test('anything ambiguous is shown exactly as typed', () {
    for (final s in [
      '+44 20 7946 0958', // the user's own grouping
      '4155550132', // national, no country code
      '+1 (415) 555-0132',
      '+14155550132 ext 12',
      '+1415555',
      '',
    ]) {
      expect(formatPhoneForDisplay(s), s);
    }
  });
}
