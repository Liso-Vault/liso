// SPDX-License-Identifier: AGPL-3.0-only
// Unlock/lock, item CRUD through the UI, live TOTP display, generator and restore validation.
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:liso/app/router.dart';
import 'package:liso/features/generator/generator_screen.dart';
import 'package:liso/features/unlock/unlock_screen.dart';
import 'package:liso/features/vault/field_views.dart';
import 'package:liso/features/vault/item_detail_screen.dart';
import 'package:liso/features/vault/vault_screen.dart';
import 'package:liso/state/providers.dart';
import 'package:liso/state/vault_repository.dart';
import 'package:liso_contracts/liso_contracts.dart';
import 'package:liso_sdk/liso_sdk.dart';
import 'package:material_ui/material_ui.dart';

import 'helpers.dart';
import 'widget_helpers.dart';

/// App with an account created on the shared store (unlocked, local-only).
Future<(ProviderContainer, Liso)> _appWithAccount(WidgetTester tester) async {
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
  return (c, c.read(lisoProvider).requireValue);
}

Future<void> _unlock(WidgetTester tester, String password) async {
  await enterKey(tester, 'unlock.password', password);
  await tapKey(tester, 'unlock.submit');
  await settle(tester, rounds: 15);
}

void main() {
  testWidgets(
    'unlock with the master password, lock returns to the unlock screen',
    (tester) async {
      final (c, liso) = await _appWithAccount(tester);
      expect(find.byType(UnlockScreen), findsOneWidget);
      expect(liso.isUnlocked, isFalse);

      await _unlock(tester, 'not the password');
      expect(find.byType(UnlockScreen), findsOneWidget);
      expect(liso.isUnlocked, isFalse);

      await _unlock(tester, testPassword);
      expect(find.byType(VaultScreen), findsOneWidget);
      expect(c.read(lisoStateProvider), LisoState.unlocked);

      await tester.runAsync(liso.lock);
      await settle(tester);
      expect(find.byType(UnlockScreen), findsOneWidget);
      expect(() => liso.keys, throwsA(isA<LisoLockedException>()));
    },
  );

  testWidgets('add, view, edit and trash an item through the UI', (
    tester,
  ) async {
    final (c, liso) = await _appWithAccount(tester);
    await _unlock(tester, testPassword);

    await tapKey(tester, 'vault.add');
    await tapKey(tester, 'template.liso.login');
    await enterKey(tester, 'edit.title', 'Example');
    await enterKey(tester, 'field.username', 'alice');
    await enterKey(tester, 'field.password', 'hunter2-hunter2');
    await tapKey(tester, 'edit.save');
    await settle(tester);

    expect(find.byType(ItemDetailScreen), findsOneWidget);
    expect(find.text('Example'), findsWidgets);
    expect(find.text('alice'), findsOneWidget);
    expect(
      find.text('hunter2-hunter2'),
      findsNothing,
      reason: 'secrets are masked',
    );
    final repo = c.read(vaultRepositoryProvider)!;
    final item = repo.items(const ItemFilter()).single.item;
    expect(item.fields.map(fieldValue), contains('hunter2-hunter2'));

    await tapKey(tester, 'item.edit');
    await enterKey(tester, 'edit.title', 'Example 2');
    await tapKey(tester, 'edit.save');
    await settle(tester);
    expect(repo.find(liso.personalVaultId, item.id)!.item.title, 'Example 2');

    await tester.tap(find.byType(PopupMenuButton<String>).first);
    await settle(tester);
    await tapKey(tester, 'item.trash');
    await settle(tester);
    expect(repo.items(const ItemFilter()), isEmpty);
    expect(repo.items(const ItemFilter(trashed: true)), hasLength(1));
  });

  testWidgets('TOTP tile shows the live code and countdown', (tester) async {
    const v = TotpValue(
      secret: 'JBSWY3DPEHPK3PXP',
      algorithm: OtpAlgorithm.sha1,
      digits: 6,
      period: 30,
    );
    final before = Otp.totp(v);
    await tester.pumpWidget(
      ProviderScope(
        overrides: testOverrides(prefs: await testPrefs()),
        child: const MaterialApp(
          home: Scaffold(
            body: TotpTile(label: 'Example', value: v),
          ),
        ),
      ),
    );
    await tester.pump();
    final after = Otp.totp(v);
    final shown = {TotpTile.group(before), TotpTile.group(after)};
    expect(
      find.byWidgetPredicate((w) => w is Text && shown.contains(w.data)),
      findsOneWidget,
    );
    expect(TotpTile.group('123456'), '123 456');
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('generator creates a value and regenerates', (tester) async {
    final (c, liso) = await _appWithAccount(tester);
    await _unlock(tester, testPassword);
    c.read(routerProvider).go('/settings/generator');
    await settle(tester);
    expect(find.byType(GeneratorPanel), findsOneWidget);
    String value() => tester
        .widget<SelectableText>(find.byKey(const Key('generator.value')))
        .data!;
    final first = value();
    expect(first.length, greaterThanOrEqualTo(12));
    await tapKey(tester, 'generator.regenerate');
    expect(value(), isNot(first));
    expect(liso.isUnlocked, isTrue);
  });

  testWidgets('restore rejects an invalid recovery phrase', (tester) async {
    final c = await pumpLisoApp(
      tester,
      testOverrides(prefs: await testPrefs({'auto_lock_seconds': 0})),
    );
    c.read(routerProvider).go('/onboarding/restore');
    await settle(tester);
    await enterKey(tester, 'restore.phrase', 'not a valid phrase at all');
    await tapKey(tester, 'restore.submit');
    expect(find.text('Invalid Seed Phrase'), findsOneWidget);
    expect(c.read(lisoStateProvider), LisoState.noAccount);
  });
}
