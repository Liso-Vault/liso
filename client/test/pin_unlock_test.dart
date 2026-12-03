// SPDX-License-Identifier: AGPL-3.0-only
// PIN unlock on the unlock screen: wrong PIN countdown, success, switching to the password and
// the 14-day master-password rule.
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:liso/features/unlock/unlock_screen.dart';
import 'package:liso/features/vault/vault_screen.dart';
import 'package:liso/l10n/l10n.dart';
import 'package:liso/state/providers.dart';
import 'package:liso_sdk/liso_sdk.dart';
import 'package:material_ui/material_ui.dart';

import 'helpers.dart';
import 'widget_helpers.dart';

const _pin = '482915';

/// A locked account with a PIN on the shared stores; [passwordAtMs] overrides the time of the
/// last master-password use.
Future<(ProviderContainer, Liso)> _appWithPin(
  WidgetTester tester, {
  int? passwordAtMs,
}) async {
  final store = MemoryLocalStore();
  final keys = InMemorySecureKeyStore(biometricAvailable: false);
  await tester.runAsync(() async {
    final l = await openTestLiso(store: store, keyStore: keys);
    await l.createAccount(password: testPassword);
    await l.enablePin(_pin);
    if (passwordAtMs != null) {
      final b = ByteData(8)
        ..setUint32(0, passwordAtMs ~/ 0x100000000)
        ..setUint32(4, passwordAtMs % 0x100000000);
      await keys.write(
        'liso.quick.pw_at.${l.accountId}',
        b.buffer.asUint8List(),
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
  return (c, c.read(lisoProvider).requireValue);
}

Future<void> _typePin(WidgetTester tester, String pin) async {
  for (final d in pin.split('')) {
    await tester.tap(find.byKey(Key('pin.key.$d')));
    await tester.pump();
  }
  await tapKey(tester, 'pin.submit');
  await settle(tester, rounds: 20);
}

void main() {
  testWidgets('PIN unlock: wrong PIN shows attempts left, right PIN unlocks', (
    tester,
  ) async {
    final (_, liso) = await _appWithPin(tester);
    expect(find.byType(UnlockScreen), findsOneWidget);
    expect(find.byKey(const Key('unlock.pin')), findsOneWidget);
    expect(find.byKey(const Key('unlock.password')), findsNothing);

    await _typePin(tester, '197352');
    expect(liso.isUnlocked, isFalse);
    expect(
      find.text(t('wrong_pin_attempts_left', args: {'n': '4'})),
      findsOneWidget,
    );

    await _typePin(tester, _pin);
    expect(liso.isUnlocked, isTrue);
    expect(find.byType(VaultScreen), findsOneWidget);
    expect(liso.pinAttemptsLeft, PinPolicy.maxAttempts);
  });

  testWidgets('"Use Master Password" switches to the password field', (
    tester,
  ) async {
    final (_, liso) = await _appWithPin(tester);
    await tapKey(tester, 'unlock.use_password');
    expect(find.byKey(const Key('unlock.password')), findsOneWidget);
    expect(find.byKey(const Key('unlock.use_pin')), findsOneWidget);
    await enterKey(tester, 'unlock.password', testPassword);
    await tapKey(tester, 'unlock.submit');
    await settle(tester, rounds: 15);
    expect(liso.isUnlocked, isTrue);
  });

  testWidgets('after 14 days the master password is required', (tester) async {
    final old = DateTime.now()
        .subtract(const Duration(days: 15))
        .millisecondsSinceEpoch;
    final (_, liso) = await _appWithPin(tester, passwordAtMs: old);
    expect(liso.pinEnabled, isTrue);
    expect(liso.pinUsable, isFalse);
    expect(find.byKey(const Key('unlock.pin')), findsNothing);
    expect(find.byKey(const Key('unlock.use_pin')), findsNothing);
    expect(find.text(t('quick_unlock_needs_password')), findsOneWidget);
    await enterKey(tester, 'unlock.password', testPassword);
    await tapKey(tester, 'unlock.submit');
    await settle(tester, rounds: 15);
    expect(liso.isUnlocked, isTrue);
    expect(liso.pinUsable, isTrue);
  });
}
