// SPDX-License-Identifier: AGPL-3.0-only
import 'package:flutter_test/flutter_test.dart';
import 'package:liso/app/route_title.dart';

void main() {
  test('browser tab titles name the section, never an item', () {
    expect(pageTitleKey(Uri.parse('/vault')), 'vault');
    expect(pageTitleKey(Uri.parse('/vault/item/v1/i1')), 'vault');
    expect(pageTitleKey(Uri.parse('/settings/devices')), 'settings');
    expect(pageTitleKey(Uri.parse('/otp')), 'two_factor');
    expect(pageTitleKey(Uri.parse('/unlock')), 'unlock');
    expect(pageTitleKey(Uri.parse('/')), isNull);
    expect(pageTitleKey(Uri.parse('/onboarding/create')), isNull);
  });
}
