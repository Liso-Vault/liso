// SPDX-License-Identifier: AGPL-3.0-only
// Settings is list + detail on wide screens (three columns with the rail), a plain list on phones.
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:liso/app/router.dart';
import 'package:liso/features/settings/account_screen.dart';
import 'package:liso/features/settings/settings_screen.dart';
import 'package:liso/features/settings/settings_tiles.dart';
import 'package:liso_sdk/liso_sdk.dart';
import 'package:material_ui/material_ui.dart';

import 'helpers.dart';
import 'widget_helpers.dart';

void main() {
  Future<ProviderContainer> open(WidgetTester tester, Size size) async {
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

  testWidgets('wide: list pane stays beside the open screen, no back arrow', (
    tester,
  ) async {
    final c = await open(tester, const Size(1400, 900));
    final router = c.read(routerProvider);
    router.go('/settings');
    await settle(tester, rounds: 4);
    expect(find.byType(SettingsList), findsOneWidget);
    await tapKey(tester, 'settings.vaults');
    await settle(tester, rounds: 4);
    expect(find.byType(SettingsList), findsOneWidget);
    expect(find.byType(BackButton), findsNothing);
    final tile = tester.widget<ListTile>(
      find.byKey(const Key('settings.vaults')),
    );
    expect(tile.selected, isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('phone: list only, sub-screen has a back arrow', (tester) async {
    final c = await open(tester, const Size(420, 900));
    final router = c.read(routerProvider);
    router.go('/settings');
    await settle(tester, rounds: 4);
    await tapKey(tester, 'settings.vaults');
    await settle(tester, rounds: 4);
    expect(find.byType(SettingsList), findsNothing);
    // Settings sub-screens use the circular back button of SettingsAppBar.
    expect(find.byType(SettingsCircleBackButton), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'wide: Account is list + detail, Settings does not repeat sidebar pages',
    (tester) async {
      final c = await open(tester, const Size(1400, 900));
      final router = c.read(routerProvider);
      router.go('/settings');
      await settle(tester, rounds: 4);
      for (final k in ['settings.generator', 'settings.health']) {
        expect(find.byKey(Key(k)), findsNothing);
      }
      await tapKey(tester, 'nav.account');
      await settle(tester, rounds: 4);
      expect(find.byType(AccountScreen), findsOneWidget);
      expect(find.byType(AccountList), findsOneWidget);
      expect(find.byType(SettingsList), findsNothing);
      // A page opens beside the list, without a back arrow to the overview.
      router.go('/account/emergency');
      await settle(tester, rounds: 4);
      expect(find.byType(AccountList), findsOneWidget);
      expect(find.byType(BackButton), findsNothing);
      // Old links land on the sidebar page.
      router.go('/settings/generator');
      await settle(tester, rounds: 4);
      expect(router.state.uri.path, '/generator');
      expect(find.byType(SettingsList), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('advanced section is collapsed by default and expands on tap', (
    tester,
  ) async {
    final c = await open(tester, const Size(420, 900));
    c.read(routerProvider).go('/settings');
    await settle(tester, rounds: 4);

    expect(find.byKey(const Key('settings.advanced')), findsOneWidget);
    expect(find.byKey(const Key('settings.web3')), findsNothing);
    expect(find.byKey(const Key('settings.aliases')), findsNothing);
    expect(find.byKey(const Key('settings.diagnostics')), findsNothing);

    await tester.ensureVisible(find.byKey(const Key('settings.advanced')));
    await tapKey(tester, 'settings.advanced');
    await settle(tester, rounds: 4);

    expect(find.byKey(const Key('settings.web3')), findsOneWidget);
    expect(find.byKey(const Key('settings.aliases')), findsOneWidget);
    expect(find.byKey(const Key('settings.diagnostics')), findsOneWidget);

    await tester.ensureVisible(find.byKey(const Key('settings.advanced')));
    await tapKey(tester, 'settings.advanced');
    await settle(tester, rounds: 4);
    expect(find.byKey(const Key('settings.web3')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('search filters settings including hidden advanced items', (
    tester,
  ) async {
    final c = await open(tester, const Size(420, 900));
    c.read(routerProvider).go('/settings');
    await settle(tester, rounds: 4);

    expect(find.byKey(const Key('settings.web3')), findsNothing);
    await enterKey(tester, 'settings.search', 'web3');
    await settle(tester, rounds: 3);

    expect(find.byKey(const Key('settings.web3')), findsOneWidget);
    expect(find.byKey(const Key('settings.vaults')), findsNothing);

    // Matches by keyword as well as title.
    await enterKey(tester, 'settings.search', 'simplelogin');
    await settle(tester, rounds: 3);
    expect(find.byKey(const Key('settings.aliases')), findsOneWidget);
    expect(find.byKey(const Key('settings.web3')), findsNothing);

    // Empty state for unmatched queries.
    await enterKey(tester, 'settings.search', 'zzzz_nothing_matches');
    await settle(tester, rounds: 3);
    expect(find.byKey(const Key('settings.aliases')), findsNothing);
    expect(find.byKey(const Key('settings.vaults')), findsNothing);

    // Clearing restores the default list with Advanced collapsed.
    await tapKey(tester, 'settings.search.clear');
    await settle(tester, rounds: 3);
    expect(find.byKey(const Key('settings.vaults')), findsOneWidget);
    expect(find.byKey(const Key('settings.web3')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('wide: opening an advanced route auto-expands Advanced', (
    tester,
  ) async {
    final c = await open(tester, const Size(1400, 900));
    final router = c.read(routerProvider);
    router.go('/settings');
    await settle(tester, rounds: 4);
    expect(find.byKey(const Key('settings.web3')), findsNothing);

    router.go('/settings/web3');
    await settle(tester, rounds: 4);
    final tile = tester.widget<ListTile>(
      find.byKey(const Key('settings.web3')),
    );
    expect(tile.selected, isTrue);
    expect(tester.takeException(), isNull);
  });
}
