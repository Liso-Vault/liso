// SPDX-License-Identifier: AGPL-3.0-only
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:liso/app/router.dart';
import 'package:liso/features/onboarding/create_account_screens.dart';
import 'package:liso/features/onboarding/onboarding_layout.dart';
import 'package:liso/features/onboarding/welcome_screen.dart';
import 'package:liso/features/unlock/unlock_screen.dart';
import 'package:liso/features/vault/vault_screen.dart';
import 'package:liso/state/providers.dart';
import 'package:liso/ui/adaptive_sheet.dart';
import 'package:liso_contracts/liso_contracts.dart';
import 'package:liso_sdk/liso_sdk.dart';
import 'package:material_ui/material_ui.dart';

import 'helpers.dart';
import 'widget_helpers.dart';

class _FailingPasskeyAuthenticator implements PasskeyAuthenticator {
  @override
  String get rpId => 'lisovault.com';

  @override
  Future<bool> get isAvailable async => true;

  @override
  Future<PasskeyCreation?> create({
    required String rpId,
    required Uint8List challenge,
    required Uint8List userHandle,
    required String userName,
    required String userDisplayName,
    required Uint8List prfSalt,
    required List<Uint8List> excludeCredentialIds,
  }) async => PasskeyCreation(
    credentialId: Uint8List.fromList([1, 2, 3, 4]),
    prfEnabled: false,
  );

  @override
  Future<PasskeyAssertion?> assertion({
    required String rpId,
    required Uint8List challenge,
    required List<PasskeyCredentialRequest> allow,
  }) async => null;
}

void main() {
  testWidgets(
    'fast-start onboarding: 1-tap screen lock creates passwordless vault and defers phrase backup',
    (tester) async {
      final prefs = await testPrefs({'auto_lock_seconds': 0});
      final keyStore = InMemorySecureKeyStore();
      final c = await pumpLisoApp(
        tester,
        testOverrides(prefs: prefs, keyStore: keyStore),
      );
      expect(find.byKey(const Key('welcome.create')), findsOneWidget);

      await tapKey(tester, 'welcome.create');
      await tapKey(tester, 'server.localOnly');
      await tapKey(tester, 'server.continue');

      // Fast-start screen offers 1-tap Screen Lock + Master Password option.
      expect(find.byKey(const Key('fast_start.screen_lock')), findsOneWidget);
      expect(find.byKey(const Key('fast_start.password')), findsOneWidget);

      await tapKey(tester, 'fast_start.screen_lock');
      await settle(tester, rounds: 20);

      expect(find.byType(VaultScreen), findsOneWidget);
      expect(c.read(lisoStateProvider), LisoState.unlocked);
      final liso = c.read(lisoProvider).requireValue;
      expect(liso.hasPassword, isFalse);
      expect(liso.biometricEnabled, isTrue);
      expect(liso.biometricAllowsDeviceCredential, isTrue);
      expect(prefs.phraseUnconfirmedFor(liso.lisoId), isTrue);
      expect(c.read(sessionBackupPhraseProvider), isNotNull);
      expect(find.byKey(const Key('vault_setup_card')), findsOneWidget);

      // Lock with cancelled auto-biometric prompt so we can inspect the passwordless unlock UI.
      keyStore.biometricApproves = false;
      await tester.runAsync(liso.lock);
      await settle(tester, rounds: 10);
      expect(find.byType(UnlockScreen), findsOneWidget);
      expect(find.byKey(const Key('unlock.password')), findsNothing);
      expect(find.byKey(const Key('unlock.biometric')), findsOneWidget);
      // Session phrase is wiped on lock.
      expect(c.read(sessionBackupPhraseProvider), isNull);

      // Re-enable biometrics and tap Unlock with Screen Lock.
      keyStore.biometricApproves = true;
      await tapKey(tester, 'unlock.biometric');
      await settle(tester, rounds: 10);
      expect(find.byType(VaultScreen), findsOneWidget);
      expect(c.read(lisoStateProvider), LisoState.unlocked);
    },
  );

  testWidgets(
    'create a local-only account with master password lands directly in vault with deferred backup',
    (tester) async {
      final prefs = await testPrefs({'auto_lock_seconds': 0});
      final c = await pumpLisoApp(tester, testOverrides(prefs: prefs));

      await tapKey(tester, 'welcome.create');
      await tapKey(tester, 'server.localOnly');
      await tapKey(tester, 'server.continue');
      await tapKey(tester, 'fast_start.password');

      await enterKey(tester, 'create.password', testPassword);
      await enterKey(tester, 'create.confirm', testPassword);
      await tapKey(tester, 'create.submit');
      await settle(tester, rounds: 20);

      expect(find.byType(VaultScreen), findsOneWidget);
      expect(c.read(lisoStateProvider), LisoState.unlocked);
      final liso = c.read(lisoProvider).requireValue;
      expect(liso.hasPassword, isTrue);
      expect(prefs.phraseUnconfirmedFor(liso.lisoId), isTrue);
      expect(c.read(sessionBackupPhraseProvider)?.split(' '), hasLength(24));
      expect(find.byKey(const Key('vault_setup_card')), findsOneWidget);
    },
  );

  testWidgets('restore and pair need a server: local-only is not offered', (
    tester,
  ) async {
    await pumpLisoApp(
      tester,
      testOverrides(prefs: await testPrefs({'auto_lock_seconds': 0})),
    );
    // Phone layout: the existing-vault options open in a sheet.
    await tapKey(tester, 'welcome.existing');
    await tapKey(tester, 'welcome.restore');
    final local = tester.widget<Widget>(
      find.byKey(const Key('server.localOnly')),
    );
    expect(local, isNotNull);
    await tapKey(tester, 'server.localOnly');
    await tapKey(tester, 'server.continue');
    // Still on the server screen: restore cannot continue without a server.
    expect(find.byKey(const Key('restore.phrase')), findsNothing);
  });

  testWidgets('wide: brand panel, existing-vault options inline, fast-start works', (
    tester,
  ) async {
    final c = await pumpLisoApp(
      tester,
      testOverrides(prefs: await testPrefs({'auto_lock_seconds': 0})),
    );
    tester.view
      ..physicalSize = const Size(1400, 900)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.binding.setSurfaceSize(const Size(1400, 900));
    await settle(tester);
    expect(find.byType(BrandPanel), findsOneWidget);
    // No sheet on wide screens: both ways back in are on the page.
    expect(find.byKey(const Key('welcome.existing')), findsNothing);
    expect(find.byKey(const Key('welcome.pair')), findsOneWidget);
    expect(find.byKey(const Key('welcome.restore')), findsOneWidget);

    await tapKey(tester, 'welcome.create');
    expect(find.byType(StepBar), findsOneWidget);
    await tapKey(tester, 'server.localOnly');
    await tapKey(tester, 'server.continue');
    await tapKey(tester, 'fast_start.screen_lock');
    await settle(tester, rounds: 20);
    expect(find.byType(VaultScreen), findsOneWidget);
    expect(c.read(lisoStateProvider), LisoState.unlocked);
  });

  testWidgets(
    'setup starts on Liso Cloud even if device-only was saved before',
    (tester) async {
      await pumpLisoApp(
        tester,
        testOverrides(
          prefs: await testPrefs({
            'auto_lock_seconds': 0,
            'server_mode': 'localOnly',
          }),
        ),
      );
      await tapKey(tester, 'welcome.create');
      final cloud = tester.widget<ChoiceCard>(
        find.byKey(const Key('server.cloud')),
      );
      final local = tester.widget<ChoiceCard>(
        find.byKey(const Key('server.localOnly')),
      );
      expect(cloud.selected, isTrue);
      expect(local.selected, isFalse);
    },
  );

  test(
    'guard resumes onboarding route and enforces device-unlock setup when passwordless has no local slot',
    () {
      expect(
        guard(
          LisoState.unlocked,
          true,
          '/unlock',
          onboardingResume: '/onboarding/confirm',
        ),
        '/onboarding/confirm',
      );
      expect(
        guard(
          LisoState.unlocked,
          false,
          '/vault',
          needsDeviceUnlock: true,
        ),
        '/onboarding/device-unlock',
      );
      expect(
        guard(
          LisoState.unlocked,
          false,
          '/onboarding/device-unlock',
          needsDeviceUnlock: true,
        ),
        isNull,
      );
      expect(guard(LisoState.unlocked, true, '/unlock'), '/vault');
      expect(guard(LisoState.unlocked, false, '/unlock'), '/vault');
      for (final loc in const [
        '/onboarding/device-unlock',
        '/onboarding/phrase',
        '/onboarding/confirm',
        '/onboarding/kit',
        '/onboarding/migrate',
      ]) {
        expect(guard(LisoState.noAccount, false, loc), '/welcome');
      }
      for (final loc in const [
        '/welcome',
        '/onboarding/server',
        '/onboarding/create',
        '/onboarding/password',
        '/onboarding/restore',
        '/onboarding/pair',
      ]) {
        expect(guard(LisoState.noAccount, false, loc), isNull);
      }
    },
  );

  testWidgets(
    'passkey failure during passwordless creation rolls back without stranding on device-unlock',
    (tester) async {
      final prefs = await testPrefs({'auto_lock_seconds': 0});
      final keyStore = InMemorySecureKeyStore(
        biometricAvailable: false,
        deviceCredentialAvailable: false,
      );
      final c = await pumpLisoApp(
        tester,
        testOverrides(
          prefs: prefs,
          keyStore: keyStore,
          platform: DevicePlatform.windows,
          passkeyAuthenticator: _FailingPasskeyAuthenticator(),
        ),
      );

      await tapKey(tester, 'welcome.create');
      await tapKey(tester, 'server.localOnly');
      await tapKey(tester, 'server.continue');
      await settle(tester, rounds: 10);

      // Without hardware screen lock, SecureVaultScreen renders CreatePasswordScreen with passkey.
      expect(find.byType(CreatePasswordScreen), findsOneWidget);
      expect(find.byKey(const Key('fast_start.passkey')), findsOneWidget);

      await tapKey(tester, 'fast_start.passkey');
      await settle(tester, rounds: 20);

      // Rollback finished cleanly: still on CreatePasswordScreen with no account, not stranded on
      // DeviceUnlockSetupScreen.
      expect(find.byType(DeviceUnlockSetupScreen), findsNothing);
      expect(find.byType(CreatePasswordScreen), findsOneWidget);
      expect(c.read(lisoStateProvider), LisoState.noAccount);
      expect(c.read(onboardingProvider).inProgress, isFalse);

      // Wait for the passkey error snackbar to dismiss, then immediately fall back to creating
      // the vault with a master password.
      await tester.pump(const Duration(seconds: 6));
      await settle(tester, rounds: 5);
      await enterKey(tester, 'create.password', testPassword);
      await enterKey(tester, 'create.confirm', testPassword);
      await tapKey(tester, 'create.submit');
      await settle(tester, rounds: 20);

      expect(find.byType(VaultScreen), findsOneWidget);
      expect(c.read(lisoStateProvider), LisoState.unlocked);
      expect(c.read(lisoProvider).requireValue.hasPassword, isTrue);
    },
  );

  testWidgets('sign out from DeviceUnlockSetupScreen returns to welcome', (
    tester,
  ) async {
    final prefs = await testPrefs({'auto_lock_seconds': 0});
    final store = MemoryLocalStore();
    final keyStore = InMemorySecureKeyStore(
      biometricAvailable: false,
      deviceCredentialAvailable: false,
    );
    final liso = (await tester.runAsync(() async {
      final l = await openTestLiso(
        store: store,
        keyStore: keyStore,
        platform: DevicePlatform.windows,
      );
      await l.createAccount(vaultName: 'Personal');
      return l;
    }))!;

    final c = await pumpLisoApp(
      tester,
      testOverrides(
        prefs: prefs,
        opener: (_) async => liso,
      ),
    );
    await settle(tester, rounds: 10);

    expect(find.byType(DeviceUnlockSetupScreen), findsOneWidget);
    await tapKey(tester, 'device_unlock.sign_out');
    await settle(tester, rounds: 5);
    // Confirm the sign-out dialog.
    await tester.tap(find.descendant(
      of: find.byType(AdaptiveDialogSurface),
      matching: find.byType(FilledButton),
    ));
    await settle(tester, rounds: 15);

    expect(c.read(lisoStateProvider), LisoState.noAccount);
    expect(find.byType(WelcomeScreen), findsOneWidget);
    expect(find.byType(DeviceUnlockSetupScreen), findsNothing);
  });

  testWidgets(
    'vault setup card can be dismissed when only optional master password remains',
    (tester) async {
      final prefs = await testPrefs({'auto_lock_seconds': 0});
      final keyStore = InMemorySecureKeyStore();
      final c = await pumpLisoApp(
        tester,
        testOverrides(prefs: prefs, keyStore: keyStore),
      );
      await tapKey(tester, 'welcome.create');
      await tapKey(tester, 'server.localOnly');
      await tapKey(tester, 'server.continue');
      await tapKey(tester, 'fast_start.screen_lock');
      await settle(tester, rounds: 20);

      // While recovery phrase backup is still pending, card is not dismissible.
      expect(find.byKey(const Key('vault_setup_card')), findsOneWidget);
      expect(find.byKey(const Key('vault_setup.dismiss')), findsNothing);

      // Once recovery phrase is confirmed, only the optional master password row remains
      // and the card can be dismissed.
      c.read(phraseUnconfirmedProvider.notifier).confirm();
      await settle(tester, rounds: 5);
      expect(find.byKey(const Key('vault_setup.add_password')), findsOneWidget);
      expect(find.byKey(const Key('vault_setup.dismiss')), findsOneWidget);

      await tapKey(tester, 'vault_setup.dismiss');
      await settle(tester, rounds: 5);
      expect(find.byKey(const Key('vault_setup_card')), findsNothing);
    },
  );
}
