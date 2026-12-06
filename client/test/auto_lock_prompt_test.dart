// SPDX-License-Identifier: AGPL-3.0-only
// Cold launch auto-prompts biometric / passkey unlock once, whereas locking during a session
// (idle auto-lock or manual lock) stays on the locked screen until the user initiates unlock.
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:liso/features/tray/quick_panel.dart';
import 'package:liso/features/tray/quick_unlock_view.dart';
import 'package:liso/features/unlock/unlock_screen.dart';
import 'package:liso/features/vault/vault_screen.dart';
import 'package:liso/state/providers.dart';
import 'package:liso_contracts/liso_contracts.dart' show DevicePlatform;
import 'package:liso_crypto/liso_crypto.dart' as cr;
import 'package:liso_sdk/liso_sdk.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'helpers.dart';
import 'widget_helpers.dart';

class _CountingKeyStore extends InMemorySecureKeyStore {
  _CountingKeyStore({super.biometricAvailable = true});

  int biometricReads = 0;

  @override
  Future<Uint8List?> readBiometric(
    String key, {
    String? reason,
    bool allowDeviceCredential = false,
  }) {
    biometricReads++;
    return super.readBiometric(
      key,
      reason: reason,
      allowDeviceCredential: allowDeviceCredential,
    );
  }
}

class _CountingPasskeys implements PasskeyAuthenticator {
  final Map<String, Uint8List> _secrets = {};
  int assertions = 0;
  bool cancel = false;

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
  }) async {
    final id = cr.randomBytes(16);
    _secrets[cr.toBase64Url(id)] = cr.randomBytes(32);
    return PasskeyCreation(credentialId: id, prfEnabled: true);
  }

  @override
  Future<PasskeyAssertion?> assertion({
    required String rpId,
    required Uint8List challenge,
    required List<PasskeyCredentialRequest> allow,
  }) async {
    assertions++;
    if (cancel) return null;
    final r = allow.first;
    final s = _secrets[cr.toBase64Url(r.credentialId)]!;
    return PasskeyAssertion(
      credentialId: r.credentialId,
      prfOutput: cr.hmacSha256(s, r.prfSalt),
    );
  }
}

void main() {
  testWidgets(
    'idle auto-lock shows UnlockScreen without auto-prompting biometrics',
    (tester) async {
      final store = MemoryLocalStore();
      final keys = _CountingKeyStore(biometricAvailable: true);
      await tester.runAsync(() async {
        final l = await openTestLiso(store: store, keyStore: keys);
        await l.createAccount(password: testPassword);
        await l.enableBiometric(allowDeviceCredential: true);
        await l.close();
      });

      // Cold launch: biometric auto-prompt runs once and unlocks the vault.
      final c = await pumpLisoApp(
        tester,
        testOverrides(
          prefs: await testPrefs({
            'auto_lock_seconds': 2,
            'lock_on_background': false,
          }),
          store: store,
          keyStore: keys,
        ),
      );
      await settle(tester, rounds: 15);
      final liso = c.read(lisoProvider).requireValue;
      expect(liso.isUnlocked, isTrue);
      expect(keys.biometricReads, 1);
      expect(find.byType(VaultScreen), findsOneWidget);

      // Arm the idle timer in the test's FakeAsync zone and let the duration expire.
      c.read(lockPrefsRevisionProvider.notifier).bump();
      await tester.pump(const Duration(seconds: 3));
      await settle(tester, rounds: 15);
      // Wait well past UnlockScreen's 450 ms auto-prompt delay.
      await tester.pump(const Duration(seconds: 1));
      await settle(tester, rounds: 10);

      expect(liso.isUnlocked, isFalse);
      expect(find.byType(UnlockScreen), findsOneWidget);
      // No second biometric prompt popped up automatically after auto-lock.
      expect(keys.biometricReads, 1);

      // User initiates unlock manually whenever they want.
      await tapKey(tester, 'unlock.biometric');
      await settle(tester, rounds: 15);
      expect(keys.biometricReads, 2);
      expect(liso.isUnlocked, isTrue);
      expect(find.byType(VaultScreen), findsOneWidget);
    },
  );

  testWidgets(
    'manual lock shows UnlockScreen without auto-prompting passkey',
    (tester) async {
      final store = MemoryLocalStore();
      final keys = _CountingKeyStore(biometricAvailable: false);
      final passkeys = _CountingPasskeys();
      await tester.runAsync(() async {
        final l = await openTestLiso(
          store: store,
          keyStore: keys,
          passkeyAuthenticator: passkeys,
          platform: DevicePlatform.macos,
        );
        await l.createAccount(password: testPassword);
        await l.addPasskey(label: 'Laptop');
        await l.close();
      });

      final c = await pumpLisoApp(
        tester,
        testOverrides(
          prefs: await testPrefs({'auto_lock_seconds': 0}),
          store: store,
          keyStore: keys,
          passkeyAuthenticator: passkeys,
          platform: DevicePlatform.macos,
        ),
      );
      await settle(tester, rounds: 15);
      final liso = c.read(lisoProvider).requireValue;
      expect(liso.isUnlocked, isTrue);
      // 1 during enrolment + 1 on cold launch.
      expect(passkeys.assertions, 2);

      // Lock manually.
      await tester.runAsync(liso.lock);
      await settle(tester, rounds: 15);
      await tester.pump(const Duration(seconds: 1));
      await settle(tester, rounds: 10);

      expect(liso.isUnlocked, isFalse);
      expect(find.byType(UnlockScreen), findsOneWidget);
      expect(passkeys.assertions, 2);

      // User taps "Unlock with Passkey" manually.
      await tapKey(tester, 'unlock.passkey');
      await settle(tester, rounds: 15);
      expect(passkeys.assertions, 3);
      expect(liso.isUnlocked, isTrue);
      expect(find.byType(VaultScreen), findsOneWidget);
    },
  );

  testWidgets(
    'QuickPanel locking while open does not auto-prompt biometrics',
    (tester) async {
      final store = MemoryLocalStore();
      final keys = _CountingKeyStore(biometricAvailable: true);
      late Liso liso;
      await tester.runAsync(() async {
        liso = await openTestLiso(store: store, keyStore: keys);
        await liso.createAccount(password: testPassword);
        await liso.enableBiometric();
      });
      final prefs = await testPrefs({'auto_lock_seconds': 0});
      await tester.pumpWidget(
        ProviderScope(
          overrides: testOverrides(
            prefs: prefs,
            opener: (_) async => liso,
            store: store,
            keyStore: keys,
          ),
          child: const MaterialApp(home: QuickPanel()),
        ),
      );
      await settle(tester, rounds: 10);
      expect(liso.isUnlocked, isTrue);
      expect(keys.biometricReads, 0);

      // Vault locks while QuickPanel is already open.
      await tester.runAsync(liso.lock);
      await settle(tester, rounds: 10);
      expect(liso.isUnlocked, isFalse);
      expect(find.byType(QuickUnlockView), findsOneWidget);
      expect(keys.biometricReads, 0);

      // User taps biometric unlock manually.
      await tapKey(tester, 'quick.unlock.biometric');
      await settle(tester, rounds: 10);
      expect(keys.biometricReads, 1);
      expect(liso.isUnlocked, isTrue);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.runAsync(liso.close);
    },
  );
}
