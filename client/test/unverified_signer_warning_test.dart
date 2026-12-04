// SPDX-License-Identifier: AGPL-3.0-only
// Audit C6d (D3: warn, don't refuse): a shared vault's new key epoch signed by an owner/admin
// the user never verified shows a non-blocking warning until that signer is verified.
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:liso/app/router.dart';
import 'package:liso/core/prefs.dart';
import 'package:liso/features/vault/vaults_screen.dart';
import 'package:liso/l10n/l10n.dart';
import 'package:liso/state/providers.dart';
import 'package:liso/ui/theme.dart';
import 'package:liso_sdk/liso_sdk.dart';
import 'package:material_ui/material_ui.dart';

import 'helpers.dart';
import 'widget_helpers.dart';

const _vault = '0190a5b0-0000-7000-8000-00000000aaaa';
const _other = '0190a5b0-0000-7000-8000-00000000bbbb';
const _alice = '0190a5b0-0000-7000-8000-000000000001';
const _bob = '0190a5b0-0000-7000-8000-000000000002';

/// Trust per account, changeable during a test.
final _trust = NotifierProvider<_Trust, Map<String, IdentityTrust>>(_Trust.new);

class _Trust extends Notifier<Map<String, IdentityTrust>> {
  @override
  Map<String, IdentityTrust> build() => const {};
  void set(String id, IdentityTrust t) => state = {...state, id: t};
}

List<Override> _overrides(AppPrefs prefs) => [
  prefsProvider.overrideWithValue(prefs),
  lisoOrNullProvider.overrideWithValue(null),
  memberTrustProvider.overrideWith((ref, id) => ref.watch(_trust)[id]),
];

void main() {
  group('unverifiedSignersProvider', () {
    test('records per vault, persists, and reloads from prefs', () async {
      final prefs = await testPrefs();
      final c = ProviderContainer(overrides: _overrides(prefs));
      addTearDown(c.dispose);
      final n = c.read(unverifiedSignersProvider.notifier);
      expect(c.read(unverifiedSignersProvider), isEmpty);

      n.record(_vault, _alice);
      n.record(_vault, _alice); // same epoch reported twice: no duplicate
      n.record(_vault, _bob);
      n.record(_other, _alice);
      expect(c.read(unverifiedSignersProvider), {
        _vault: {_alice, _bob},
        _other: {_alice},
      });
      expect(
        prefs.unverifiedEpochSigners,
        ['$_vault $_alice', '$_vault $_bob', '$_other $_alice']..sort(),
      );

      // A restart (fresh container, same prefs) keeps the warnings: the SDK reports each
      // epoch only once.
      final c2 = ProviderContainer(overrides: _overrides(prefs));
      addTearDown(c2.dispose);
      expect(c2.read(unverifiedSignersProvider), {
        _vault: {_alice, _bob},
        _other: {_alice},
      });
    });

    test('resolveSigner clears that signer in every vault', () async {
      final prefs = await testPrefs({
        'unverified_epoch_signers': [
          '$_vault $_alice',
          '$_vault $_bob',
          '$_other $_alice',
          'malformed',
        ],
      });
      final c = ProviderContainer(overrides: _overrides(prefs));
      addTearDown(c.dispose);
      expect(c.read(unverifiedSignersProvider), {
        _vault: {_alice, _bob},
        _other: {_alice},
      });
      c.read(unverifiedSignersProvider.notifier).resolveSigner(_alice);
      expect(c.read(unverifiedSignersProvider), {
        _vault: {_bob},
      });
      expect(prefs.unverifiedEpochSigners, ['$_vault $_bob']);
    });
  });

  group('vaultUnverifiedSignersProvider', () {
    test('drops signers verified anywhere', () async {
      final prefs = await testPrefs({
        'unverified_epoch_signers': ['$_vault $_alice', '$_vault $_bob'],
      });
      final c = ProviderContainer(overrides: _overrides(prefs));
      addTearDown(c.dispose);
      c.listen(vaultUnverifiedSignersProvider(_vault), (_, _) {});
      expect(c.read(vaultUnverifiedSignersProvider(_vault)), [_alice, _bob]);
      expect(c.read(vaultUnverifiedSignersProvider(_other)), isEmpty);

      c.read(_trust.notifier).set(_alice, IdentityTrust.unverified);
      c.read(_trust.notifier).set(_bob, IdentityTrust.verified);
      expect(c.read(vaultUnverifiedSignersProvider(_vault)), [_alice]);

      // A changed key is not "verified": the warning stays.
      c.read(_trust.notifier).set(_alice, IdentityTrust.changed);
      expect(c.read(vaultUnverifiedSignersProvider(_vault)), [_alice]);
    });
  });

  group('warning UI', () {
    Future<ProviderContainer> pump(WidgetTester tester, AppPrefs prefs) async {
      await initLocalization(quiet: true);
      final key = GlobalKey();
      await tester.runAsync(() async {
        await tester.pumpWidget(
          LisoLocalization(
            child: ProviderScope(
              overrides: _overrides(prefs),
              child: Builder(
                builder: (context) => MaterialApp(
                  theme: buildTheme(null, brightness: Brightness.light),
                  localizationsDelegates: context.l10nDelegates,
                  supportedLocales: supportedLocales,
                  locale: context.l10nLocale,
                  home: Scaffold(
                    body: Consumer(
                      key: key,
                      builder: (context, ref, _) => ListView(
                        children: [
                          for (final s in ref.watch(
                            vaultUnverifiedSignersProvider(_vault),
                          ))
                            UnverifiedSignerCallout(
                              key: Key('vault.unverified_signer.$s'),
                              name: memberLabel(accountId: s).title,
                              onCompare: () {
                                // Stands in for the Safety Number dialog's "Mark as Verified".
                                ref
                                    .read(unverifiedSignersProvider.notifier)
                                    .resolveSigner(s);
                              },
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        for (var i = 0; i < 10; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 20));
          await tester.pump();
        }
      });
      return ProviderScope.containerOf(key.currentContext!);
    }

    testWidgets('shows the callout and clears it once the signer is verified', (
      tester,
    ) async {
      final prefs = await testPrefs();
      final c = await pump(tester, prefs);
      expect(find.byType(UnverifiedSignerCallout), findsNothing);

      // What the SDK's SyncUnverifiedEpochSigner turns into.
      c.read(unverifiedSignersProvider.notifier).record(_vault, _alice);
      await tester.pump();
      expect(
        find.byKey(const Key('vault.unverified_signer.$_alice')),
        findsOneWidget,
      );
      expect(find.text(t('unverified_signer_title')), findsOneWidget);
      expect(
        find.text(t('unverified_signer_desc', args: {'name': '0190a5b0…'})),
        findsOneWidget,
      );
      expect(find.text(t('compare_safety_number')), findsOneWidget);

      // Verified elsewhere (trust flips): gone without touching the list.
      c.read(_trust.notifier).set(_alice, IdentityTrust.verified);
      await tester.pump();
      expect(find.byType(UnverifiedSignerCallout), findsNothing);
      expect(prefs.unverifiedEpochSigners, ['$_vault $_alice']);
    });

    testWidgets('compare action resolves and removes the warning', (
      tester,
    ) async {
      final prefs = await testPrefs({
        'unverified_epoch_signers': ['$_vault $_bob'],
      });
      await pump(tester, prefs);
      expect(find.byType(UnverifiedSignerCallout), findsOneWidget);
      await tester.tap(
        find.byKey(const Key('vault.unverified_signer.compare')),
      );
      await tester.pump();
      expect(find.byType(UnverifiedSignerCallout), findsNothing);
      expect(prefs.unverifiedEpochSigners, isEmpty);
    });
  });

  testWidgets('vaults list marks a vault with an unverified new key', (
    tester,
  ) async {
    final store = MemoryLocalStore();
    final keys = InMemorySecureKeyStore();
    late String vaultId;
    await tester.runAsync(() async {
      final l = await openTestLiso(store: store, keyStore: keys);
      await l.createAccount(password: testPassword);
      vaultId = l.personalVaultId;
      await l.close();
    });
    final prefs = await testPrefs({'auto_lock_seconds': 0});
    final c = await pumpLisoApp(
      tester,
      testOverrides(prefs: prefs, store: store, keyStore: keys),
    );
    await enterKey(tester, 'unlock.password', testPassword);
    await tapKey(tester, 'unlock.submit');
    await settle(tester, rounds: 15);
    c.read(routerProvider).go('/settings/vaults');
    await settle(tester, rounds: 4);
    expect(find.byKey(Key('vaults.unverified_signer.$vaultId')), findsNothing);

    c.read(unverifiedSignersProvider.notifier).record(vaultId, _alice);
    await settle(tester, rounds: 2);
    expect(
      find.byKey(Key('vaults.unverified_signer.$vaultId')),
      findsOneWidget,
    );
    expect(find.textContaining(t('unverified_signer_short')), findsOneWidget);

    c.read(unverifiedSignersProvider.notifier).resolveSigner(_alice);
    await settle(tester, rounds: 2);
    expect(find.byKey(Key('vaults.unverified_signer.$vaultId')), findsNothing);
  });
}
