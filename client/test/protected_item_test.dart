// SPDX-License-Identifier: AGPL-3.0-only
// Protected items ask for the master password (or biometrics) every time they are opened.
import 'package:flutter_test/flutter_test.dart';
import 'package:liso/app/router.dart';
import 'package:liso/state/vault_repository.dart';
import 'package:liso_sdk/liso_sdk.dart';
import 'package:material_ui/material_ui.dart';

import 'helpers.dart';
import 'widget_helpers.dart';

void main() {
  testWidgets(
    'a protected item opens locked from the editor and from the list',
    (tester) async {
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

      await tapKey(tester, 'vault.add');
      await tapKey(tester, 'template.liso.login');
      await enterKey(tester, 'edit.title', 'Bank');
      await enterKey(tester, 'field.password', 'hunter22');
      await tapKey(tester, 'edit.more_options');
      await tapKey(tester, 'edit.protected');
      await tapKey(tester, 'edit.save');
      await settle(tester, rounds: 8);
      expect(
        find.byKey(const Key('item.reveal')),
        findsOneWidget,
        reason: 'after save',
      );

      c.read(routerProvider).go('/vault');
      await settle(tester);
      await settle(tester, rounds: 20);
      await tester.tap(find.widgetWithText(ListTile, 'Bank'));
      await settle(tester, rounds: 6);
      expect(
        find.byKey(const Key('item.reveal')),
        findsOneWidget,
        reason: 'from list',
      );

      // Unlock it, leave, come back: it asks again.
      await tapKey(tester, 'item.reveal');
      await tester.enterText(find.byType(TextField).last, testPassword);
      await tester.tap(find.widgetWithText(FilledButton, 'Confirm'));
      await settle(tester, rounds: 20);
      expect(
        find.byKey(const Key('item.reveal')),
        findsNothing,
        reason: 'revealed',
      );
      expect(find.text('hunter22'), findsNothing); // still masked until "show"
      c.read(routerProvider).go('/vault');
      await settle(tester);
      await settle(tester, rounds: 20);
      await tester.tap(find.widgetWithText(ListTile, 'Bank'));
      await settle(tester, rounds: 6);
      expect(
        find.byKey(const Key('item.reveal')),
        findsOneWidget,
        reason: 'asks again',
      );

      // A direct link to the editor asks too.
      final vi = c.read(itemsProvider(const ItemFilter())).single;
      c.read(routerProvider).go('/vault/edit/${vi.vaultId}/${vi.item.id}');
      await settle(tester, rounds: 30);
      expect(
        find.byKey(const Key('item.reveal')),
        findsOneWidget,
        reason: 'editor link',
      );
      expect(find.byKey(const Key('edit.save')), findsNothing);
    },
  );
}
