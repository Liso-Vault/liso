// SPDX-License-Identifier: AGPL-3.0-only
// Verifies CustomScrollView / Sliver behavior across Vault, Files, 2FA, and Template Builder:
// scrolling, header geometry (no overlap), lazy building, and sliver drag-to-reorder.
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:liso/app/router.dart';
import 'package:liso/features/shell/adaptive_shell.dart';
import 'package:liso/features/vault/vault_screen.dart';
import 'package:liso_contracts/liso_contracts.dart';
import 'package:liso_sdk/liso_sdk.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:material_ui/material_ui.dart';

import 'helpers.dart';
import 'widget_helpers.dart';

void main() {
  testWidgets(
    'Vault, Files, OTP, and Template Builder slivers scroll, stay lazy, and reorder cleanly',
    (tester) async {
      final store = MemoryLocalStore();
      final keys = InMemorySecureKeyStore();
      await tester.runAsync(() async {
        final l = await openTestLiso(store: store, keyStore: keys);
        await l.createAccount(password: testPassword);
        final vaultId = l.personalVaultId;
        for (var i = 0; i < 30; i++) {
          await l.items.create(
            templateId: 'liso.login',
            title: 'Item ${i.toString().padLeft(2, '0')}',
            values: {
              'username': 'user$i',
              'password': 'pw$i',
              'totp': const TotpValue(
                secret: 'JBSWY3DPEHPK3PXP',
                algorithm: OtpAlgorithm.sha1,
                digits: 6,
                period: 30,
              ).toJson(),
            },
          );
        }
        for (var i = 0; i < 30; i++) {
          await l.files.upload(
            vaultId,
            Uint8List.fromList('hello $i'.codeUnits),
            name: 'file_${i.toString().padLeft(2, '0')}.txt',
            mime: 'text/plain',
          );
        }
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
      const size = Size(420, 700);
      tester.view
        ..physicalSize = size
        ..devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.binding.setSurfaceSize(size);

      await enterKey(tester, 'unlock.password', testPassword);
      await tapKey(tester, 'unlock.submit');
      await settle(tester, rounds: 15);
      final router = c.read(routerProvider);

      // 1. Vault: lazy building + pinned meta/sort bar + scroll down hides floating search,
      //    scroll up brings it back without overlapping the pinned sort bar.
      router.go('/vault');
      await settle(tester, rounds: 4);
      expect(find.byType(CustomScrollView), findsOneWidget);
      expect(
        find.byType(ItemTile).evaluate().length,
        lessThan(30),
        reason: 'Vault SliverList.builder should build lazily',
      );
      final vaultScrollTop = tester.getTopLeft(find.byType(CustomScrollView)).dy;
      await tester.drag(find.byType(CustomScrollView), const Offset(0, -400));
      await settle(tester, rounds: 10);
      final pinnedVaultSortRect = tester.getRect(
        find.byKey(const Key('vault.sort')),
      );
      expect(
        pinnedVaultSortRect.top,
        greaterThanOrEqualTo(vaultScrollTop - 1),
        reason: 'Vault sort/meta bar should stay pinned when scrolled down',
      );
      await tester.drag(find.byType(CustomScrollView), const Offset(0, 200));
      await settle(tester, rounds: 10);
      final vaultSearchRect = tester.getRect(
        find.byKey(const Key('vault.search')),
      );
      final vaultSortRect = tester.getRect(
        find.byKey(const Key('vault.sort')),
      );
      expect(
        vaultSearchRect.top,
        greaterThanOrEqualTo(vaultScrollTop - 1),
        reason:
            'Vault floating search ($vaultSearchRect, scrollTop=$vaultScrollTop) should reappear on upward scroll',
      );
      expect(
        vaultSearchRect.bottom,
        lessThanOrEqualTo(vaultSortRect.top + 0.5),
        reason:
            'Vault floating search ($vaultSearchRect) must not overlap pinned meta bar ($vaultSortRect)',
      );
      expect(tester.takeException(), isNull);

      // 2. Files: scroll down keeps breadcrumbs pinned while search scrolls away;
      //    scroll up floats search back WITHOUT overlapping breadcrumbs; layout toggle works.
      router.go('/files');
      await settle(tester, rounds: 4);
      expect(find.byType(CustomScrollView), findsOneWidget);
      final filesScrollTop = tester.getTopLeft(find.byType(CustomScrollView)).dy;
      await tester.drag(find.byType(CustomScrollView), const Offset(0, -400));
      await settle(tester, rounds: 10);
      final pinnedSortRect = tester.getRect(find.byKey(const Key('files.sort')));
      expect(
        pinnedSortRect.top,
        greaterThanOrEqualTo(filesScrollTop - 1),
        reason: 'Breadcrumbs bar should stay pinned when scrolled down',
      );
      await tester.drag(find.byType(CustomScrollView), const Offset(0, 200));
      await settle(tester, rounds: 10);
      final searchRect = tester.getRect(find.byKey(const Key('files.search')));
      final sortRect = tester.getRect(find.byKey(const Key('files.sort')));
      expect(
        searchRect.top,
        greaterThanOrEqualTo(filesScrollTop - 1),
        reason: 'Files floating search ($searchRect) should be visible on upward scroll',
      );
      expect(
        searchRect.bottom,
        lessThanOrEqualTo(sortRect.top + 0.5),
        reason:
            'Floating search bar ($searchRect) must not overlap pinned breadcrumbs bar ($sortRect)',
      );
      await tester.tap(find.byKey(const Key('files.layout')));
      await settle(tester, rounds: 3);
      // Verify floating search is hit-testable and empty state doesn't double-attach PrimaryScrollController.
      await enterKey(tester, 'files.search', '__no_match__');
      await settle(tester, rounds: 3);
      expect(
        TabReselect.controllerFor(ShellBranch.files).positions.length,
        1,
        reason: 'EmptyState inside CustomScrollView must not double-attach to PrimaryScrollController',
      );
      expect(tester.takeException(), isNull);

      // 3. OTP: lazy building + pinned meta/sort bar + floating search + query clear button.
      router.go('/otp');
      await settle(tester, rounds: 4);
      expect(find.byType(CustomScrollView), findsOneWidget);
      final otpScrollTop = tester.getTopLeft(find.byType(CustomScrollView)).dy;
      await tester.drag(find.byType(CustomScrollView), const Offset(0, -400));
      await settle(tester, rounds: 10);
      final pinnedOtpSortRect = tester.getRect(
        find.byKey(const Key('otp.sort')),
      );
      expect(
        pinnedOtpSortRect.top,
        greaterThanOrEqualTo(otpScrollTop - 1),
        reason: 'OTP sort/meta bar should stay pinned when scrolled down',
      );
      await tester.drag(find.byType(CustomScrollView), const Offset(0, 120));
      await settle(tester, rounds: 10);
      final otpSearchRect = tester.getRect(find.byKey(const Key('otp.search')));
      final otpSortRect = tester.getRect(find.byKey(const Key('otp.sort')));
      expect(
        otpSearchRect.top,
        greaterThanOrEqualTo(otpScrollTop - 1),
        reason: 'OTP floating search should reappear on upward scroll',
      );
      expect(
        otpSearchRect.bottom,
        lessThanOrEqualTo(otpSortRect.top + 0.5),
        reason:
            'OTP floating search ($otpSearchRect) must not overlap pinned meta bar ($otpSortRect)',
      );
      await enterKey(tester, 'otp.search', 'Item 00');
      await settle(tester, rounds: 3);
      expect(find.text('Item 00'), findsWidgets);
      expect(tester.takeException(), isNull);

      // 4. Template Builder: SliverReorderableList renders and actually reorders fields.
      router.go('/settings/templates/edit');
      await settle(tester, rounds: 4);
      expect(find.byType(CustomScrollView), findsOneWidget);
      expect(find.byType(SliverReorderableList), findsOneWidget);
      // Add a second field via the add-field FAB so we can test drag-to-reorder.
      await tester.tap(find.byIcon(Symbols.add_rounded));
      await settle(tester, rounds: 3);
      await tester.tap(find.byType(ListTile).first);
      await settle(tester, rounds: 3);
      final dragHandles = find.byIcon(Symbols.drag_indicator_rounded);
      expect(dragHandles.evaluate().length, greaterThanOrEqualTo(2));
      final fieldCards = find.descendant(
        of: find.byType(SliverReorderableList),
        matching: find.byType(Card),
      );
      final firstKeyBefore = (tester.widget<Card>(fieldCards.first)).key;
      final first = tester.getCenter(dragHandles.first);
      final second = tester.getCenter(dragHandles.at(1));
      final dy = (second.dy - first.dy) + 60;
      final gesture = await tester.startGesture(first);
      await tester.pump(const Duration(milliseconds: 50));
      for (var step = 1; step <= 6; step++) {
        await gesture.moveTo(Offset(first.dx, first.dy + dy * step / 6));
        await tester.pump(const Duration(milliseconds: 50));
      }
      await gesture.up();
      await settle(tester, rounds: 4);
      final firstKeyAfter = (tester.widget<Card>(fieldCards.first)).key;
      expect(
        firstKeyAfter,
        isNot(equals(firstKeyBefore)),
        reason: 'Dragging field 0 below field 1 should reorder the fields',
      );
      expect(tester.takeException(), isNull);
    },
  );
}
