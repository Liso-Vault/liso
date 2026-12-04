// SPDX-License-Identifier: AGPL-3.0-only
// End-to-end widget tests for the guided Liso v1 → v2 upgrade UX:
// - Upgrade-first Welcome screen (narrow & wide) when local v1 files are detected,
// - 6-step onboarding ending on OnboardingMigrateScreen (auto-read & phrase fallback),
// - Populated Vault + persistent account-scoped cleanup/import banner,
// - Welcome "Migrate from Liso v1" & RestoreScreen v1 phrase rescue with back navigation.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:liso/app/config.dart';
import 'package:liso/app/router.dart';
import 'package:liso/features/migration/legacy_detect.dart';
import 'package:liso/features/onboarding/onboarding_layout.dart';
import 'package:liso/features/vault/vault_screen.dart';
import 'package:liso/state/providers.dart';
import 'package:material_ui/material_ui.dart';

import 'helpers.dart';
import 'widget_helpers.dart';

const String _fixtures = '../dart/liso_legacy_v1/test/fixtures';

Map<String, Object?> get _vectors =>
    jsonDecode(File('$_fixtures/vectors.json').readAsStringSync())
        as Map<String, Object?>;

void _copyDir(String from, String to) {
  Directory(to).createSync(recursive: true);
  for (final f in Directory(from).listSync().whereType<File>()) {
    f.copySync('$to/${f.uri.pathSegments.last}');
  }
}

Future<void> _completeLocalSteps1To5(
  WidgetTester tester,
  ProviderContainer c, {
  required bool expectUpgradeContext,
}) async {
  if (expectUpgradeContext) {
    expect(find.byKey(const Key('server.v1_context')), findsOneWidget);
  }
  await tapKey(tester, 'server.localOnly');
  await tapKey(tester, 'server.continue');
  if (expectUpgradeContext) {
    expect(find.byKey(const Key('create.v1_context')), findsOneWidget);
  }
  await enterKey(tester, 'create.password', testPassword);
  await enterKey(tester, 'create.confirm', testPassword);
  await tapKey(tester, 'create.submit');
  await settle(tester, rounds: 20);

  final words = c.read(onboardingProvider).phrase!.split(' ');
  await tapKey(tester, 'phrase.written');
  await tapKey(tester, 'phrase.next');
  for (var i = 0; i < 3; i++) {
    final field = tester.widget<TextField>(find.byKey(Key('confirm.word.$i')));
    final n = int.parse(
      RegExp(r'\d+').firstMatch(field.decoration!.labelText!)!.group(0)!,
    );
    await enterKey(tester, 'confirm.word.$i', words[n - 1]);
  }
  await tapKey(tester, 'confirm.submit');
  expect(find.byKey(const Key('kit.done')), findsOneWidget);
  await tapKey(tester, 'kit.done');
}

Future<void> _waitForKey(WidgetTester tester, String key) async {
  await tester.runAsync(() async {
    for (var i = 0; i < 60; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 50));
      await tester.pump();
      if (find.byKey(Key(key)).evaluate().isNotEmpty) break;
    }
  });
  await settle(tester);
}

void main() {
  late Directory tmp;

  setUp(
    () => tmp = Directory.systemTemp.createTempSync('liso-v1-upgrade-ux-'),
  );
  tearDown(() => tmp.deleteSync(recursive: true));

  testWidgets(
    'in-place v1 upgrade: Welcome -> 6-step onboarding -> auto-read -> populated Vault',
    (tester) async {
      final hive = _vectors['hive']! as Map<String, Object?>;
      final config = AppConfig(
        apiUrl: testConfig.apiUrl,
        officialBuild: false,
        revenueCatApple: '',
        revenueCatAndroid: '',
        legacyHiveBox: hive['persistence_box_name']! as String,
        legacyHiveKey: hive['fake_static_key_base64']! as String,
      );
      final support = Directory('${tmp.path}/support');
      final docs = Directory('${tmp.path}/documents');
      _copyDir('$_fixtures/hive/app_support/hive', '${support.path}/hive');
      _copyDir('$_fixtures/hive/app_documents', docs.path);
      final install = await detectLegacyInstall(
        config,
        supportDir: support,
        documentsDir: docs,
      );
      expect(install.found, isTrue);

      final prefs = await testPrefs({'auto_lock_seconds': 0});
      final c = await pumpLisoApp(tester, [
        ...testOverrides(prefs: prefs, config: config),
        legacyInstallProvider.overrideWith((_) async => install),
      ]);

      // Welcome screen transforms into Upgrade-first mode.
      expect(find.byKey(const Key('welcome.upgrade_v1')), findsOneWidget);
      expect(find.byKey(const Key('welcome.start_fresh')), findsOneWidget);
      expect(find.byKey(const Key('welcome.create')), findsNothing);

      await tapKey(tester, 'welcome.upgrade_v1');
      expect(
        c.read(onboardingProvider).legacyMode,
        OnboardingLegacyMode.inPlace,
      );

      await _completeLocalSteps1To5(tester, c, expectUpgradeContext: true);
      await _waitForKey(tester, 'onboarding.migrate.import');

      expect(find.byKey(const Key('onboarding.migrate.preview')), findsOneWidget);
      expect(find.byKey(const Key('onboarding.migrate.import')), findsOneWidget);

      await tapKey(tester, 'onboarding.migrate.import');
      await settle(tester, rounds: 10);
      expect(find.byKey(const Key('onboarding.migrate.open')), findsOneWidget);
      expect(
        find.byKey(const Key('onboarding.migrate.kept_note')),
        findsOneWidget,
      );
      final accountId = c.read(lisoProvider).requireValue.account!.accountId;
      expect(prefs.legacyInPlaceImportedFor(accountId), isTrue);

      await tapKey(tester, 'onboarding.migrate.open');
      await settle(tester);

      // Lands directly in a populated Vault with the cleanup banner ready.
      expect(find.byType(VaultScreen), findsOneWidget);
      expect(c.read(lisoProvider).requireValue.items.list(), isNotEmpty);
      expect(find.byKey(const Key('legacy_banner')), findsOneWidget);
      expect(c.read(onboardingProvider).phrase, isNull);
    },
  );

  testWidgets(
    'Step 6 falls back to inline v1 recovery phrase when Persistence box is absent',
    (tester) async {
      final hive = _vectors['hive']! as Map<String, Object?>;
      final wallets = (_vectors['wallets']! as List<Object?>)
          .cast<Map<String, Object?>>();
      final v1Mnemonic = wallets.first['mnemonic']! as String;
      final config = AppConfig(
        apiUrl: testConfig.apiUrl,
        officialBuild: false,
        revenueCatApple: '',
        revenueCatAndroid: '',
        legacyHiveBox: hive['persistence_box_name']! as String,
        legacyHiveKey: hive['fake_static_key_base64']! as String,
      );
      // Copy ONLY the vault boxes (no Persistence box) to exercise phrase fallback.
      final support = Directory('${tmp.path}/support-nopersist');
      final docs = Directory('${tmp.path}/docs-nopersist')..createSync();
      _copyDir('$_fixtures/hive/app_support/hive', '${support.path}/hive');
      final install = await detectLegacyInstall(
        config,
        supportDir: support,
        documentsDir: docs,
      );
      expect(install.found, isTrue);
      expect(install.hasPersistence, isFalse);

      final prefs = await testPrefs({'auto_lock_seconds': 0});
      final c = await pumpLisoApp(tester, [
        ...testOverrides(prefs: prefs, config: config),
        legacyInstallProvider.overrideWith((_) async => install),
      ]);

      await tapKey(tester, 'welcome.upgrade_v1');
      await _completeLocalSteps1To5(tester, c, expectUpgradeContext: true);
      await _waitForKey(tester, 'onboarding.migrate.v1_phrase');

      await enterKey(tester, 'onboarding.migrate.v1_phrase', v1Mnemonic);
      await tapKey(tester, 'onboarding.migrate.unlock_local');
      await _waitForKey(tester, 'onboarding.migrate.import');

      await tapKey(tester, 'onboarding.migrate.import');
      await settle(tester, rounds: 10);
      await tapKey(tester, 'onboarding.migrate.open');
      await settle(tester);

      expect(find.byType(VaultScreen), findsOneWidget);
      expect(c.read(lisoProvider).requireValue.items.list(), isNotEmpty);
    },
  );

  testWidgets(
    'unlocked empty Vault shows v1 banner and empty-state CTA; state is account-scoped',
    (tester) async {
      final liso = (await tester.runAsync(() async {
        final l = await openTestLiso();
        await l.createAccount(password: testPassword);
        return l;
      }))!;
      final accountA = liso.account!.accountId;

      final prefs = await testPrefs({'auto_lock_seconds': 0});
      const fakeInstall = LegacyInstall(
        found: true,
        hiveDirectory: '/nonexistent/hive',
        persistenceBox: '/nonexistent/box.hive',
      );
      await pumpLisoApp(tester, [
        ...testOverrides(prefs: prefs, opener: (_) async => liso),
        legacyInstallProvider.overrideWith((_) async => fakeInstall),
      ]);

      expect(find.byType(VaultScreen), findsOneWidget);
      expect(find.byKey(const Key('legacy_banner')), findsOneWidget);
      expect(find.byKey(const Key('vault.empty_import_v1')), findsOneWidget);

      await tapKey(tester, 'legacy_banner.dismiss');
      expect(prefs.legacyPromptDismissedFor(accountA), isTrue);
      expect(find.byKey(const Key('legacy_banner')), findsNothing);

      // A different account on the same device must NOT inherit account A's dismissed or
      // imported state.
      prefs.markLegacyInPlaceImported(accountA);
      expect(prefs.legacyInPlaceImportedFor(accountA), isTrue);
      expect(prefs.legacyInPlaceImportedFor('other-account-id'), isFalse);
      expect(prefs.legacyPromptDismissedFor('other-account-id'), isFalse);
    },
  );

  testWidgets(
    'fresh install offers Migrate from Liso v1 and RestoreScreen rescues v1 phrases with back nav',
    (tester) async {
      final c = await pumpLisoApp(
        tester,
        testOverrides(prefs: await testPrefs({'auto_lock_seconds': 0})),
      );

      await tapKey(tester, 'welcome.existing');
      expect(find.byKey(const Key('welcome.migrate_v1')), findsOneWidget);
      await tapKey(tester, 'welcome.migrate_v1');

      expect(
        c.read(onboardingProvider).legacyMode,
        OnboardingLegacyMode.cloudOrFile,
      );
      expect(find.byKey(const Key('server.v1_context')), findsOneWidget);

      // Navigate to RestoreScreen directly and verify v1 phrase carry-over + push navigation.
      c.read(onboardingProvider.notifier).clearMigration();
      unawaited(c.read(routerProvider).push('/onboarding/restore'));
      await settle(tester);

      const samplePhrase =
          'abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon about';
      await enterKey(tester, 'restore.phrase', samplePhrase);
      expect(find.byKey(const Key('restore.v1_link')), findsOneWidget);
      await tapKey(tester, 'restore.v1_link');

      expect(
        c.read(onboardingProvider).legacyMode,
        OnboardingLegacyMode.cloudOrFile,
      );
      expect(c.read(onboardingProvider).v1PhraseHint, samplePhrase);
      expect(find.byKey(const Key('server.v1_context')), findsOneWidget);
      // Back navigation to RestoreScreen is preserved.
      expect(c.read(routerProvider).canPop(), isTrue);
    },
  );

  testWidgets('wide WelcomeScreen shows upgrade-first layout cleanly', (
    tester,
  ) async {
    const fakeInstall = LegacyInstall(
      found: true,
      hiveDirectory: '/nonexistent/hive',
      persistenceBox: '/nonexistent/box.hive',
    );
    await pumpLisoApp(tester, [
      ...testOverrides(prefs: await testPrefs({'auto_lock_seconds': 0})),
      legacyInstallProvider.overrideWith((_) async => fakeInstall),
    ]);
    tester.view
      ..physicalSize = const Size(1400, 900)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.binding.setSurfaceSize(const Size(1400, 900));
    await settle(tester);

    expect(find.byType(BrandPanel), findsOneWidget);
    expect(find.byKey(const Key('welcome.upgrade_v1')), findsOneWidget);
    expect(find.byKey(const Key('welcome.start_fresh')), findsOneWidget);
    expect(find.byKey(const Key('welcome.pair')), findsOneWidget);
    expect(find.byKey(const Key('welcome.restore')), findsOneWidget);
    expect(find.byKey(const Key('welcome.migrate_v1')), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
