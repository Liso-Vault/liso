// SPDX-License-Identifier: AGPL-3.0-only
// Phones: floating tab bar (Vault, 2FA, Files) with the FAB beside it, Settings from the gear,
// Health inside Settings, and no bar on screens opened from a tab.
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:liso/app/router.dart';
import 'package:liso/ui/floating_tab_bar.dart';
import 'package:liso_sdk/liso_sdk.dart';
import 'package:material_ui/material_ui.dart';

import 'helpers.dart';
import 'widget_helpers.dart';

void main() {
  Future<ProviderContainer> open(WidgetTester tester) async {
    const size = Size(390, 844);
    final store = MemoryLocalStore();
    final keys = InMemorySecureKeyStore();
    await tester.runAsync(() async {
      final l = await openTestLiso(store: store, keyStore: keys);
      await l.createAccount(password: testPassword);
      await l.close();
    });
    final c = await pumpLisoApp(
      tester,
      testOverrides(
        prefs: await testPrefs({'auto_lock_seconds': 0}),
        store: store,
        keyStore: keys,
      ),
    );
    tester.view
      ..physicalSize = size
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.binding.setSurfaceSize(size);
    await enterKey(tester, 'unlock.password', testPassword);
    await tapKey(tester, 'unlock.submit');
    await settle(tester, rounds: 15);
    return c;
  }

  String loc(ProviderContainer c) =>
      c.read(routerProvider).routerDelegate.currentConfiguration.uri.path;

  testWidgets(
    'three tabs, FAB beside the bar, gear opens Settings and back returns',
    (tester) async {
      final c = await open(tester);
      expect(loc(c), '/vault');
      expect(find.byType(FloatingTabBar), findsOneWidget);
      expect(find.byKey(const Key('tab.health')), findsNothing);
      expect(find.byKey(const Key('tab.settings')), findsNothing);

      final bar = tester.getRect(find.byType(FloatingTabBar));
      final fab = tester.getRect(find.byKey(const Key('vault.add')));
      expect(fab.width, FloatingTabBarMetrics.height);
      // Centered on the pill (the bar is 8 px top padding, the 64 px pill, a 12 px bottom gap).
      expect(
        fab.center.dy,
        moreOrLessEquals(bar.bottom - 12 - 32, epsilon: 0.5),
      );
      expect(fab.right, lessThanOrEqualTo(390 - 16 + 0.5));

      await tapKey(tester, 'tab.two_factor');
      await settle(tester, rounds: 4);
      expect(loc(c), '/otp');

      await tapKey(tester, 'shell.settings');
      await settle(tester, rounds: 4);
      expect(loc(c), '/settings');
      expect(find.byType(FloatingTabBar), findsNothing);

      await tapKey(tester, 'settings.health');
      await settle(tester, rounds: 4);
      expect(loc(c), '/settings/health');
      expect(find.byType(BackButton), findsOneWidget);

      c.read(routerProvider).go('/settings');
      await settle(tester, rounds: 4);
      await tapKey(tester, 'settings.back');
      await settle(tester, rounds: 4);
      expect(loc(c), '/otp');
      expect(find.byType(FloatingTabBar), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('no bar on a screen opened from a tab', (tester) async {
    final c = await open(tester);
    c.read(routerProvider).go('/vault/new?template=liso.login');
    await settle(tester, rounds: 6);
    expect(find.byType(FloatingTabBar), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
