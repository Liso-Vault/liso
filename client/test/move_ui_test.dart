// SPDX-License-Identifier: AGPL-3.0-only
// Move to Liso Cloud: entry points, the wizard's check step and the follow banner.
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:liso/app/router.dart';
import 'package:liso/features/move/move_screen.dart';
import 'package:liso/l10n/l10n.dart';
import 'package:liso/state/providers.dart';
import 'package:liso_contracts/liso_contracts.dart';
import 'package:liso_sdk/liso_sdk.dart';
import 'package:material_ui/material_ui.dart';

import 'helpers.dart';
import 'widget_helpers.dart';

void main() {
  Future<ProviderContainer> open(WidgetTester tester) async {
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
    await enterKey(tester, 'unlock.password', testPassword);
    await tapKey(tester, 'unlock.submit');
    await settle(tester, rounds: 15);
    return c;
  }

  testWidgets('This Device Only: Account offers the move and the check runs', (
    tester,
  ) async {
    final c = await open(tester);
    c.read(routerProvider).go('/account');
    await settle(tester, rounds: 6);
    expect(find.byKey(const Key('account.move')), findsOneWidget);
    await tapKey(tester, 'account.move');
    await settle(tester, rounds: 10);
    expect(find.byType(MoveScreen), findsOneWidget);
    expect(find.text(t('move_intro_title')), findsWidgets);

    await tapKey(tester, 'move.check');
    await settle(tester, rounds: 20);
    // Liso Cloud isn't reachable in tests: the check says so and Continue stays disabled.
    expect(find.text(t('move_cloud_unreachable')), findsOneWidget);
    final cont = tester.widget<FilledButton>(
      find.byKey(const Key('move.check_continue')),
    );
    expect(cont.onPressed, isNull);
    expect(tester.takeException(), isNull);
  });

  testWidgets('screens that need sync offer the move', (tester) async {
    final c = await open(tester);
    c.read(routerProvider).go('/settings/devices');
    await settle(tester, rounds: 8);
    expect(find.byKey(const Key('move.wall_button')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a moved notice shows the follow banner on the vault list', (
    tester,
  ) async {
    final c = await open(tester);
    final liso = c.read(lisoProvider).requireValue;
    await tester.runAsync(() async {
      final cur = liso.engine
          .get(liso.personalVaultId, LisoSingletonRecordIds.settings)
          ?.payload;
      final s = cur is SettingsRecord ? cur : null;
      await liso.engine.put(
        liso.personalVaultId,
        SettingsRecord(
          schema: LisoRecordSchemas.settings,
          generator:
              s?.generator ??
              const GeneratorSettings(
                mode: GeneratorMode.password,
                length: 20,
                uppercase: true,
                lowercase: true,
                digits: true,
                symbols: true,
                avoidAmbiguous: true,
                words: 5,
                separator: '-',
              ),
          autolockSeconds: 300,
          clipboardClearSeconds: 30,
          prefs: {
            ...?s?.prefs,
            movedPrefKey: {
              'to_server': 'http://127.0.0.1:1',
              'moved_at': 1764806400000,
              'from_device': 'MacBook',
            },
          },
          updatedAt: DateTime.now().millisecondsSinceEpoch,
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 600));
    });
    c.read(routerProvider).go('/');
    await settle(tester, rounds: 12);
    expect(find.byKey(const Key('move.banner')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
