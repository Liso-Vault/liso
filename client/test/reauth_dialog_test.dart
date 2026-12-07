// SPDX-License-Identifier: AGPL-3.0-only
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:liso/features/vault/vault_screen.dart';
import 'package:liso/l10n/l10n.dart';
import 'package:liso/state/providers.dart';
import 'package:liso/ui/adaptive_sheet.dart';
import 'package:liso/ui/dialogs.dart';
import 'package:liso_sdk/liso_sdk.dart';
import 'package:material_ui/material_ui.dart';

import 'helpers.dart';
import 'widget_helpers.dart';

/// Controllable biometric store so tests can simulate cancel -> retry.
class _ControllableKeyStore extends InMemorySecureKeyStore {
  _ControllableKeyStore()
    : super(biometricAvailable: true, deviceCredentialAvailable: true);

  bool failNextBiometric = false;
  int biometricReads = 0;

  @override
  Future<Uint8List?> readBiometric(
    String key, {
    String? reason,
    bool allowDeviceCredential = false,
  }) async {
    biometricReads++;
    if (failNextBiometric) {
      failNextBiometric = false;
      return null;
    }
    return super.readBiometric(
      key,
      reason: reason,
      allowDeviceCredential: allowDeviceCredential,
    );
  }
}

Future<(ProviderContainer, Liso, _ControllableKeyStore)> _unlockedApp(
  WidgetTester tester, {
  bool withDevicePasscode = true,
  bool withPin = false,
}) async {
  final store = MemoryLocalStore();
  final keys = _ControllableKeyStore();
  await tester.runAsync(() async {
    final l = await openTestLiso(store: store, keyStore: keys);
    await l.createAccount(password: testPassword);
    await l.enableBiometric(allowDeviceCredential: withDevicePasscode);
    if (withPin) await l.enablePin('482915');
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
  await settle(tester, rounds: 10);
  final liso = c.read(lisoProvider).requireValue;
  if (!liso.isUnlocked) {
    await enterKey(tester, 'unlock.password', testPassword);
    await tapKey(tester, 'unlock.submit');
    await settle(tester, rounds: 15);
  }
  expect(liso.isUnlocked, isTrue);
  return (c, liso, keys);
}

void main() {
  testWidgets(
    'ReauthLevel.strong accepts biometrics even when Allow Device Passcode is enabled',
    (tester) async {
      final (_, liso, keys) = await _unlockedApp(tester);
      expect(liso.biometricAllowsDeviceCredential, isTrue);

      final ctx = tester.element(find.byType(VaultScreen));
      final ref = ctx as WidgetRef;
      final before = keys.biometricReads;

      final ok = await tester.runAsync(
        () => reauthenticate(
          ctx,
          ref,
          reason: 'Export vault',
          level: ReauthLevel.strong,
        ),
      );
      expect(ok, isTrue);
      expect(keys.biometricReads, before + 1);
      expect(find.byType(AdaptiveDialogSurface), findsNothing);
    },
  );

  testWidgets(
    'cancelled biometrics opens chooser dialog with inline password error and retry chip',
    (tester) async {
      final (_, _, keys) = await _unlockedApp(tester, withPin: true);
      final ctx = tester.element(find.byType(VaultScreen));
      final ref = ctx as WidgetRef;

      keys.failNextBiometric = true;
      final pending = reauthenticate(
        ctx,
        ref,
        reason: 'View protected item',
        level: ReauthLevel.any,
      );
      await settle(tester, rounds: 6);

      // Chooser dialog is open with reason, password input, and allowed method chips.
      expect(find.byType(AdaptiveDialogSurface), findsOneWidget);
      expect(find.text('View protected item'), findsOneWidget);
      expect(find.byKey(const Key('reauth.method.biometric')), findsOneWidget);
      expect(find.byKey(const Key('reauth.method.pin')), findsOneWidget);

      // Wrong password stays inside the dialog and shows inline error.
      await enterKey(tester, 'reauth.password', 'wrong-password');
      await tapKey(tester, 'reauth.confirm');
      await settle(tester, rounds: 10);
      expect(find.byType(AdaptiveDialogSurface), findsOneWidget);
      expect(find.text(t('incorrect_master_password')), findsOneWidget);

      // Tapping the Biometrics chip retries biometrics and closes the dialog with true.
      await tapKey(tester, 'reauth.method.biometric');
      await settle(tester, rounds: 6);
      expect(await pending, isTrue);
      expect(find.byType(AdaptiveDialogSurface), findsNothing);
    },
  );

  testWidgets(
    'ReauthLevel.password skips biometrics/PIN and hides alternative chips',
    (tester) async {
      final (_, _, keys) = await _unlockedApp(tester, withPin: true);
      final ctx = tester.element(find.byType(VaultScreen));
      final ref = ctx as WidgetRef;
      final before = keys.biometricReads;

      final pending = reauthenticate(
        ctx,
        ref,
        reason: 'Turn off Travel Mode',
        level: ReauthLevel.password,
      );
      await settle(tester, rounds: 6);

      expect(keys.biometricReads, before);
      expect(find.byType(AdaptiveDialogSurface), findsOneWidget);
      expect(find.byKey(const Key('reauth.method.biometric')), findsNothing);
      expect(find.byKey(const Key('reauth.method.pin')), findsNothing);

      await enterKey(tester, 'reauth.password', testPassword);
      await tapKey(tester, 'reauth.confirm');
      await settle(tester, rounds: 15);
      expect(await pending, isTrue);
    },
  );
}
