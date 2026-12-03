// SPDX-License-Identifier: AGPL-3.0-only
// Every route renders without exceptions on phone and desktop widths (local-only account).
import 'package:flutter_test/flutter_test.dart';
import 'package:liso/app/router.dart';
import 'package:liso_sdk/liso_sdk.dart';
import 'package:material_ui/material_ui.dart';

import 'helpers.dart';
import 'widget_helpers.dart';

const List<String> _routes = [
  '/vault',
  '/vault/new?template=liso.login',
  '/otp',
  '/files',
  '/health',
  '/settings',
  '/settings/generator',
  '/settings/trash',
  '/settings/vaults',
  '/settings/folders',
  '/settings/templates',
  '/settings/templates/edit',
  '/settings/devices',
  '/settings/cipher',
  '/settings/import',
  '/settings/export',
  '/settings/migration',
  '/settings/packs',
  '/settings/appearance',
  '/settings/security',
  '/settings/sends',
  '/settings/aliases',
  '/settings/diagnostics',
  '/settings/autofill',
  '/settings/account',
  '/settings/cloud',
  '/settings/emergency',
  '/settings/family',
  '/settings/paywall',
];

void main() {
  for (final size in [const Size(420, 900), const Size(1400, 900)]) {
    testWidgets('all routes render at ${size.width.toInt()}px', (tester) async {
      final store = MemoryLocalStore();
      final keys = InMemorySecureKeyStore();
      await tester.runAsync(() async {
        final l = await openTestLiso(store: store, keyStore: keys);
        await l.createAccount(password: testPassword);
        await l.items.create(
          templateId: 'liso.login',
          title: 'Seeded',
          values: {'password': 'abc'},
        );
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
      // MediaQuery follows the view, not the surface size: set both or the app lays out narrow.
      tester.view
        ..physicalSize = size
        ..devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.binding.setSurfaceSize(size);
      await enterKey(tester, 'unlock.password', testPassword);
      await tapKey(tester, 'unlock.submit');
      await settle(tester, rounds: 15);
      final router = c.read(routerProvider);
      for (final r in _routes) {
        router.go(r);
        await settle(tester, rounds: 4);
        expect(tester.takeException(), isNull, reason: r);
        expect(find.byType(Scaffold), findsWidgets, reason: r);
      }
    });
  }
}
