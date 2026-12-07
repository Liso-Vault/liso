// SPDX-License-Identifier: AGPL-3.0-only
// Verifies unified tab AppBars and top areas across Vault, 2FA, Files, and Health on phone and
// wide layouts: small-screen Liso branding on Vault, consistent ShellActions, Files vault chip
// (no shield-lock in AppBar), unified ListMetaBar counters + compact SortMenuButton, Vault tools
// menu, and TrialPremiumTag parity across Premium tabs (hidden once store billing is active).
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:liso/app/router.dart';
import 'package:liso/features/cloud/billing.dart';
import 'package:liso/features/cloud/cloud_plan.dart';
import 'package:liso/state/vault_repository.dart';
import 'package:liso/ui/list_header.dart';
import 'package:liso/ui/segmented.dart';
import 'package:liso/ui/widgets.dart';
import 'package:liso_contracts/liso_contracts.dart';
import 'package:liso_sdk/liso_sdk.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:material_ui/material_ui.dart';

import 'helpers.dart';
import 'widget_helpers.dart';

Future<ProviderContainer> _openSeeded(
  WidgetTester tester, {
  required Size size,
  List<Override> extraOverrides = const [],
}) async {
  final store = MemoryLocalStore();
  final keys = InMemorySecureKeyStore();
  await tester.runAsync(() async {
    final l = await openTestLiso(store: store, keyStore: keys);
    await l.createAccount(password: testPassword);
    final personalId = l.personalVaultId;
    for (final (title, user) in [('GitHub', 'alice'), ('Stripe', 'billing')]) {
      await l.items.create(
        templateId: 'liso.login',
        title: title,
        values: {
          'username': user,
          'password': 'pw-$title',
          'totp': const TotpValue(
            secret: 'JBSWY3DPEHPK3PXP',
            algorithm: OtpAlgorithm.sha1,
            digits: 6,
            period: 30,
          ).toJson(),
        },
      );
    }
    for (final name in ['alpha.txt', 'beta.txt']) {
      await l.files.upload(
        personalId,
        Uint8List.fromList('hello $name'.codeUnits),
        name: name,
        mime: 'text/plain',
      );
    }
    await l.close();
  });

  final c = await pumpLisoApp(tester, [
    ...testOverrides(
      prefs: await testPrefs({'auto_lock_seconds': 0}),
      store: store,
      keyStore: keys,
    ),
    ...extraOverrides,
  ]);
  tester.view
    ..physicalSize = size
    ..devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.binding.setSurfaceSize(size);

  await enterKey(tester, 'unlock.password', testPassword);
  await tapKey(tester, 'unlock.submit');
  await settle(tester, rounds: 15);
  await tester.runAsync(
    () => c.read(vaultRepositoryProvider)!.createVault('Work Vault'),
  );
  await settle(tester, rounds: 4);
  return c;
}

void main() {
  testWidgets(
    'phone tabs share consistent AppBar chrome, counters, compact sort, and Vault brand title',
    (tester) async {
      final c = await _openSeeded(tester, size: const Size(390, 844));
      final router = c.read(routerProvider);

      // 1. Vault on phone: LisoLogo + Liso in AppBar, single Settings action (local-only),
      //    no cluttered AppBar buttons; unified counter + compact sort + tools menu in ListMetaBar.
      expect(find.byKey(const Key('vault.brand_title')), findsOneWidget);
      expect(
        find.descendant(
          of: find.byKey(const Key('vault.brand_title')),
          matching: find.byType(LisoLogo),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byKey(const Key('vault.brand_title')),
          matching: find.text('Liso'),
        ),
        findsOneWidget,
      );
      expect(find.byKey(const Key('shell.settings')), findsOneWidget);
      expect(
        find.descendant(
          of: find.byType(AppBar),
          matching: find.byType(IconButton),
        ),
        findsOneWidget,
      );
      expect(find.byKey(const Key('vault.count')), findsOneWidget);
      expect(find.text('2 items'), findsOneWidget);
      expect(find.byKey(const Key('vault.sort')), findsOneWidget);
      expect(find.byType(SortMenuButton<String>), findsOneWidget);

      // Vault tools menu carries Select, Smart Cleanup, and Command Palette on phone.
      await tapKey(tester, 'vault.more');
      expect(find.byKey(const Key('vault.select')), findsOneWidget);
      expect(find.byKey(const Key('vault.cleanup')), findsOneWidget);
      expect(find.byKey(const Key('vault.palette')), findsOneWidget);
      // Close menu before navigating.
      await tester.tapAt(const Offset(10, 10));
      await settle(tester, rounds: 2);

      // 2. 2FA on phone: same AppBar chrome, live item counter, compact SortMenuButton (no Segmented).
      router.go('/otp');
      await settle(tester, rounds: 4);
      expect(find.byKey(const Key('shell.settings')), findsOneWidget);
      expect(
        find.descendant(
          of: find.byType(AppBar),
          matching: find.byType(IconButton),
        ),
        findsOneWidget,
      );
      expect(find.byType(Segmented<String>), findsNothing);
      expect(find.byKey(const Key('otp.count')), findsOneWidget);
      expect(find.text('2 codes'), findsOneWidget);
      expect(find.byKey(const Key('otp.sort')), findsOneWidget);
      expect(find.byType(SortMenuButton<String>), findsOneWidget);

      // Live counter updates while filtering 2FA codes.
      await enterKey(tester, 'otp.search', 'GitHub');
      await settle(tester, rounds: 2);
      expect(find.text('1 code'), findsOneWidget);

      // 3. Files on phone with 2 vaults: NO shield-lock icon in AppBar, vault chip below search,
      //    consistent counter + compact sort + layout + new folder in ListMetaBar.
      router.go('/files');
      await settle(tester, rounds: 4);
      expect(find.byKey(const Key('shell.settings')), findsOneWidget);
      expect(
        find.descendant(
          of: find.byType(AppBar),
          matching: find.byIcon(Symbols.shield_lock_rounded),
        ),
        findsNothing,
      );
      expect(
        find.descendant(
          of: find.byType(AppBar),
          matching: find.byType(IconButton),
        ),
        findsOneWidget,
      );
      expect(find.byKey(const Key('files.vault_filter')), findsOneWidget);
      expect(find.byKey(const Key('files.count')), findsOneWidget);
      expect(find.text('2 items'), findsOneWidget);
      expect(find.byKey(const Key('files.sort')), findsOneWidget);
      expect(find.byType(SortMenuButton<String>), findsOneWidget);
      expect(find.byKey(const Key('files.layout')), findsOneWidget);
      expect(find.byKey(const Key('files.new_folder')), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'wide desktop layout keeps brand in sidebar, consistent lock action, and omits phone palette',
    (tester) async {
      final c = await _openSeeded(tester, size: const Size(1280, 900));
      final router = c.read(routerProvider);

      // Vault on desktop: sidebar owns Liso logo/name, AppBar shows "Vault" + Lock only.
      expect(find.byKey(const Key('vault.brand_title')), findsNothing);
      expect(find.byKey(const Key('shell.lock')), findsOneWidget);
      expect(
        find.descendant(
          of: find.byType(AppBar),
          matching: find.byType(IconButton),
        ),
        findsOneWidget,
      );
      await tapKey(tester, 'vault.more');
      expect(find.byKey(const Key('vault.select')), findsOneWidget);
      expect(find.byKey(const Key('vault.cleanup')), findsOneWidget);
      expect(find.byKey(const Key('vault.palette')), findsNothing);
      await tester.tapAt(const Offset(10, 10));
      await settle(tester, rounds: 2);

      // Files on desktop with 2 vaults: still no shield-lock in AppBar.
      router.go('/files');
      await settle(tester, rounds: 4);
      expect(find.byKey(const Key('shell.lock')), findsOneWidget);
      expect(
        find.descendant(
          of: find.byType(AppBar),
          matching: find.byIcon(Symbols.shield_lock_rounded),
        ),
        findsNothing,
      );
      expect(find.byKey(const Key('files.vault_filter')), findsOneWidget);
      // Lock button in ShellActions returns cleanly to UnlockScreen.
      await tapKey(tester, 'shell.lock');
      expect(find.byKey(const Key('unlock.password')), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'trial Premium tag shows consistently on 2FA, Files, and Health, and hides once billing is active',
    (tester) async {
      final trialPlan = CloudPlanInfo.fromJson({
        'plan': 'trial',
        'premium': true,
        'trial_ends_at': DateTime.now()
            .add(const Duration(days: 10))
            .millisecondsSinceEpoch,
      });

      final c = await _openSeeded(
        tester,
        size: const Size(1280, 900),
        extraOverrides: [
          cloudPlanProvider.overrideWith((_) async => trialPlan),
          billingStatusProvider.overrideWith(
            (_) async => const BillingStatus(active: false),
          ),
        ],
      );
      final router = c.read(routerProvider);

      // Vault is free: no trial tag.
      expect(find.byKey(const Key('upsell.trial_tag')), findsNothing);

      // 2FA, Files, and Health are Premium: all three show the trial tag consistently.
      for (final route in ['/otp', '/files', '/health']) {
        router.go(route);
        await settle(tester, rounds: 4);
        expect(
          find.byKey(const Key('upsell.trial_tag')),
          findsOneWidget,
          reason: '$route should show TrialPremiumTag during trial',
        );
      }
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'trial Premium tag hides immediately when store billing reports an active purchase',
    (tester) async {
      final trialPlan = CloudPlanInfo.fromJson({
        'plan': 'trial',
        'premium': true,
        'trial_ends_at': DateTime.now()
            .add(const Duration(days: 10))
            .millisecondsSinceEpoch,
      });

      final c = await _openSeeded(
        tester,
        size: const Size(1280, 900),
        extraOverrides: [
          cloudPlanProvider.overrideWith((_) async => trialPlan),
          billingStatusProvider.overrideWith(
            (_) async =>
                const BillingStatus(active: true, period: PlanPeriod.annual),
          ),
        ],
      );
      final router = c.read(routerProvider);

      for (final route in ['/otp', '/files', '/health']) {
        router.go(route);
        await settle(tester, rounds: 4);
        expect(
          find.byKey(const Key('upsell.trial_tag')),
          findsNothing,
          reason: '$route should hide TrialPremiumTag once store purchase is active',
        );
      }
      expect(tester.takeException(), isNull);
    },
  );
}
