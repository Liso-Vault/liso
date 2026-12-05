// SPDX-License-Identifier: AGPL-3.0-only
// The engine failing to open shows an error with Retry instead of the logo forever.
import 'package:flutter_test/flutter_test.dart';
import 'package:liso/features/onboarding/welcome_screen.dart';
import 'package:liso_sdk/liso_sdk.dart';
import 'package:material_ui/material_ui.dart';

import 'helpers.dart';
import 'widget_helpers.dart';

void main() {
  testWidgets('engine open failure shows an error and Retry reopens', (
    tester,
  ) async {
    var fail = true;
    final c = await pumpLisoApp(
      tester,
      testOverrides(
        prefs: await testPrefs(),
        opener: (url) async {
          if (fail) throw const LisoStateException('store is corrupt');
          return openTestLiso(serverUrl: url);
        },
      ),
    );
    expect(c, isNotNull);
    expect(find.byKey(const Key('splash.error')), findsOneWidget);

    fail = false;
    await tapKey(tester, 'splash.retry');
    await settle(tester, rounds: 20);
    expect(find.byKey(const Key('splash.error')), findsNothing);
    expect(find.byType(WelcomeScreen), findsOneWidget);
  });
}
