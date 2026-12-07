// SPDX-License-Identifier: AGPL-3.0-only
// Passkey unlock (SPEC §4.6) with a fake authenticator: enrolment in Settings → Security, the
// unlock screen, PRF missing, the 14-day rule, sign-out, re-authentication, and quick unlock
// being turned off by a password change. Also the Windows/Linux PIN note.
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:liso/app/router.dart';
import 'package:liso/features/unlock/unlock_screen.dart';
import 'package:liso/features/vault/vault_screen.dart';
import 'package:liso/l10n/l10n.dart';
import 'package:liso/state/providers.dart';
import 'package:liso/ui/adaptive_sheet.dart';
import 'package:liso/ui/dialogs.dart';
import 'package:liso_contracts/liso_contracts.dart' show DevicePlatform;
import 'package:liso_crypto/liso_crypto.dart' as cr;
import 'package:liso_sdk/liso_sdk.dart';
import 'package:material_ui/material_ui.dart';

import 'helpers.dart';
import 'widget_helpers.dart';

/// PRF output = HMAC-SHA256(credential secret, salt), like CTAP2 hmac-secret.
class FakePasskeys implements PasskeyAuthenticator {
  final Map<String, Uint8List> secrets = {};
  bool available = true;
  bool prf = true;
  bool cancel = false;
  int assertions = 0;

  @override
  String get rpId => 'lisovault.com';

  @override
  Future<bool> get isAvailable async => available;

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
    if (cancel) return null;
    final id = cr.randomBytes(16);
    secrets[cr.toBase64Url(id)] = cr.randomBytes(32);
    return PasskeyCreation(credentialId: id, prfEnabled: prf ? null : false);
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
    final s = secrets[cr.toBase64Url(r.credentialId)]!;
    return PasskeyAssertion(
      credentialId: r.credentialId,
      prfOutput: prf ? cr.hmacSha256(s, r.prfSalt) : null,
    );
  }
}

Uint8List _u64(int v) {
  final b = ByteData(8)
    ..setUint32(0, v ~/ 0x100000000)
    ..setUint32(4, v % 0x100000000);
  return b.buffer.asUint8List();
}

/// A locked account with one passkey on shared stores.
Future<(ProviderContainer, Liso)> _app(
  WidgetTester tester,
  FakePasskeys fake, {
  bool withPasskey = true,
  bool withPin = false,
  int? passwordAtMs,
  bool cancelOnOpen = true,
  DevicePlatform platform = DevicePlatform.macos,
}) async {
  final store = MemoryLocalStore();
  final keys = InMemorySecureKeyStore(biometricAvailable: false);
  await tester.runAsync(() async {
    final l = await openTestLiso(
      store: store,
      keyStore: keys,
      passkeyAuthenticator: fake,
      platform: platform,
    );
    await l.createAccount(password: testPassword);
    if (withPasskey) await l.addPasskey(label: 'Laptop');
    if (withPin) await l.enablePin('482915');
    if (passwordAtMs != null) {
      await keys.write('liso.quick.pw_at.${l.accountId}', _u64(passwordAtMs));
    }
    await l.close();
  });
  // The unlock screen tries the passkey once on open; a cancelled prompt leaves the button.
  fake.cancel = cancelOnOpen;
  final c = await pumpLisoApp(
    tester,
    testOverrides(
      prefs: await testPrefs({'auto_lock_seconds': 0}),
      store: store,
      keyStore: keys,
      passkeyAuthenticator: fake,
      platform: platform,
    ),
  );
  await settle(tester, rounds: 10);
  fake.cancel = false;
  return (c, c.read(lisoProvider).requireValue);
}

Future<void> _passwordUnlock(WidgetTester tester) async {
  await enterKey(tester, 'unlock.password', testPassword);
  await tapKey(tester, 'unlock.submit');
  await settle(tester, rounds: 15);
}

/// Answers the master-password dialog of [reauthenticate] / text inputs.
Future<void> _answerDialog(
  WidgetTester tester,
  String text,
  String button,
) async {
  await tester.enterText(
    find.descendant(
      of: find.byType(AdaptiveDialogSurface),
      matching: find.byType(TextField),
    ),
    text,
  );
  await tester.pump();
  await tester.tap(
    find.descendant(
      of: find.byType(AdaptiveDialogSurface),
      matching: find.text(button),
    ),
  );
  await settle(tester, rounds: 15);
}

Future<void> _openSecurity(WidgetTester tester, ProviderContainer c) async {
  c.read(routerProvider).go('/settings/security');
  await settle(tester, rounds: 6);
}

/// Scrolls the Security list (the scrollable that contains [target]'s list) to [target].
Future<void> _scrollTo(WidgetTester tester, Finder target) async {
  final list = find.ancestor(
    of: find.text(t('auto_lock')),
    matching: find.byType(Scrollable),
  );
  // Resolve it once: the anchor text scrolls out of the lazy list on the way down.
  final scrollable = find.byWidget(tester.widget(list.first));
  await tester.scrollUntilVisible(target, 200, scrollable: scrollable);
  await tester.pump();
}

void main() {
  testWidgets('passkey is the primary unlock; tapping it unlocks', (
    tester,
  ) async {
    final fake = FakePasskeys();
    final (_, liso) = await _app(tester, fake, withPin: true);
    expect(find.byType(UnlockScreen), findsOneWidget);
    expect(liso.isUnlocked, isFalse);
    expect(find.byKey(const Key('unlock.passkey')), findsOneWidget);
    expect(find.byKey(const Key('unlock.use_pin')), findsOneWidget);
    expect(find.byKey(const Key('unlock.use_password')), findsOneWidget);
    expect(find.byKey(const Key('unlock.password')), findsNothing);
    await tapKey(tester, 'unlock.passkey');
    await settle(tester, rounds: 15);
    expect(liso.isUnlocked, isTrue);
    expect(find.byType(VaultScreen), findsOneWidget);
  });

  testWidgets('the passkey is tried once on open', (tester) async {
    final fake = FakePasskeys();
    final (_, liso) = await _app(tester, fake, cancelOnOpen: false);
    expect(liso.isUnlocked, isTrue);
    expect(fake.assertions, 2); // enrolment + the automatic unlock
  });

  testWidgets(
    '"Use Master Password" leaves passkey mode; passkey stays offered',
    (tester) async {
      final fake = FakePasskeys();
      final (_, liso) = await _app(tester, fake);
      await tapKey(tester, 'unlock.use_password');
      expect(find.byKey(const Key('unlock.password')), findsOneWidget);
      expect(find.byKey(const Key('unlock.use_passkey')), findsOneWidget);
      await _passwordUnlock(tester);
      expect(liso.isUnlocked, isTrue);
    },
  );

  testWidgets('no PRF output at unlock: clear message, password field', (
    tester,
  ) async {
    final fake = FakePasskeys();
    final (_, liso) = await _app(tester, fake);
    fake.prf = false;
    await tapKey(tester, 'unlock.passkey');
    await settle(tester, rounds: 10);
    expect(liso.isUnlocked, isFalse);
    expect(find.text(t('passkey_cannot_unlock')), findsOneWidget);
    expect(find.byKey(const Key('unlock.password')), findsOneWidget);
  });

  testWidgets('after 14 days the master password is required', (tester) async {
    final fake = FakePasskeys();
    final old = DateTime.now()
        .subtract(const Duration(days: 15))
        .millisecondsSinceEpoch;
    final (_, liso) = await _app(tester, fake, passwordAtMs: old);
    expect(liso.passkeyEnabled, isTrue);
    expect(liso.passkeyUsable, isFalse);
    expect(find.byKey(const Key('unlock.passkey')), findsNothing);
    expect(find.byKey(const Key('unlock.use_passkey')), findsNothing);
    expect(find.text(t('quick_unlock_needs_password')), findsOneWidget);
    expect(fake.assertions, 1); // enrolment only: no prompt while stale
    await _passwordUnlock(tester);
    expect(liso.isUnlocked, isTrue);
    expect(liso.passkeyUsable, isTrue);
  });

  testWidgets('enrol in Settings → Security after the master password', (
    tester,
  ) async {
    final fake = FakePasskeys();
    final (c, liso) = await _app(tester, fake, withPasskey: false);
    await _passwordUnlock(tester);
    await _openSecurity(tester, c);
    final add = find.byKey(const Key('security.add_passkey'));
    await _scrollTo(tester, add);
    await tester.tap(add);
    await settle(tester, rounds: 6);
    await _answerDialog(tester, testPassword, t('confirm'));
    expect(liso.passkeys, hasLength(1));
    expect(find.text(t('passkey_added')), findsOneWidget);
    expect(
      find.byKey(Key('security.passkey.${liso.passkeys.single.id}')),
      findsOneWidget,
    );

    // Rename it. The list grew under the add button, so bring the row back into view.
    final rename = find.byKey(
      Key('security.passkey_rename.${liso.passkeys.single.id}'),
    );
    await tester.ensureVisible(rename);
    await tester.pump();
    await tester.tap(rename);
    await settle(tester, rounds: 6);
    await tester.enterText(
      find.byKey(const Key('security.passkey_rename.input')),
      'Work MacBook',
    );
    await tester.tap(find.byKey(const Key('security.passkey_rename.save')));
    await settle(tester, rounds: 8);
    expect(liso.passkeys.single.label, 'Work MacBook');
    expect(find.text('Work MacBook'), findsOneWidget);
    expect(find.text(t('passkey_renamed')), findsOneWidget);

    // Remove it again.
    final remove = find.byKey(
      Key('security.passkey_remove.${liso.passkeys.single.id}'),
    );
    await tester.ensureVisible(remove);
    await tester.pump();
    await tester.tap(remove);
    await settle(tester, rounds: 6);
    await tester.tap(
      find.descendant(
        of: find.byType(AdaptiveDialogSurface),
        matching: find.text(t('remove')),
      ),
    );
    await settle(tester, rounds: 10);
    expect(liso.passkeys, isEmpty);
  });

  testWidgets('enrolment with a passkey without PRF stores nothing', (
    tester,
  ) async {
    final fake = FakePasskeys();
    final (c, liso) = await _app(tester, fake, withPasskey: false);
    await _passwordUnlock(tester);
    fake.prf = false;
    await _openSecurity(tester, c);
    final add = find.byKey(const Key('security.add_passkey'));
    await _scrollTo(tester, add);
    await tester.tap(add);
    await settle(tester, rounds: 6);
    await _answerDialog(tester, testPassword, t('confirm'));
    expect(liso.passkeys, isEmpty);
    expect(find.text(t('passkey_cannot_unlock')), findsOneWidget);
  });

  testWidgets('no authenticator support: no passkey section', (tester) async {
    final fake = FakePasskeys()..available = false;
    final (c, _) = await _app(tester, fake, withPasskey: false);
    await _passwordUnlock(tester);
    await _openSecurity(tester, c);
    expect(find.byKey(const Key('security.add_passkey')), findsNothing);
    expect(find.text(t('unlock_with_passkey')), findsNothing);
  });

  testWidgets(
    'reauthenticate accepts a passkey unless the password is required',
    (tester) async {
      final fake = FakePasskeys();
      final (c, liso) = await _app(tester, fake);
      await tapKey(tester, 'unlock.passkey');
      await settle(tester, rounds: 15);
      expect(liso.isUnlocked, isTrue);
      final ctx = tester.element(find.byType(VaultScreen));
      final ref = ctx as WidgetRef; // a Consumer element
      final before = fake.assertions;
      final ok = await tester.runAsync(
        () => reauthenticate(ctx, ref, reason: 'test'),
      );
      expect(ok, isTrue);
      expect(fake.assertions, before + 1);

      // A passkey counts as a strong factor.
      final strong = await tester.runAsync(
        () => reauthenticate(
          ctx,
          ref,
          reason: 'test',
          level: ReauthLevel.strong,
        ),
      );
      expect(strong, isTrue);
      expect(fake.assertions, before + 2);

      // The password level skips the passkey and asks for the master password.
      final pending = reauthenticate(
        ctx,
        ref,
        reason: 'test',
        level: ReauthLevel.password,
      );
      await settle(tester, rounds: 4);
      expect(fake.assertions, before + 2);
      expect(find.byType(AdaptiveDialogSurface), findsOneWidget);
      await _answerDialog(tester, testPassword, t('confirm'));
      expect(await pending, isTrue);
    },
  );

  testWidgets('a password change turns quick unlock off and says so', (
    tester,
  ) async {
    final fake = FakePasskeys();
    final (c, liso) = await _app(tester, fake, withPin: true);
    await tapKey(tester, 'unlock.passkey');
    await settle(tester, rounds: 15);
    await _openSecurity(tester, c);
    final change = find.text(t('change_password'));
    await _scrollTo(tester, change);
    await tester.tap(change);
    await settle(tester, rounds: 6);
    await _answerDialog(tester, testPassword, t('confirm'));
    await _answerDialog(tester, 'a brand new password 42', t('next'));
    await _answerDialog(tester, 'a brand new password 42', t('change'));
    expect(liso.passkeyEnabled, isFalse);
    expect(liso.pinEnabled, isFalse);
    expect(find.text(t('quick_unlock_reset_after_change')), findsOneWidget);
  });

  testWidgets('sign-out wipes the passkey slots', (tester) async {
    final fake = FakePasskeys();
    final keys = InMemorySecureKeyStore(biometricAvailable: false);
    late String id;
    await tester.runAsync(() async {
      final l = await openTestLiso(keyStore: keys, passkeyAuthenticator: fake);
      await l.createAccount(password: testPassword);
      await l.addPasskey();
      id = l.accountId;
      expect(keys.plainKeys, contains('liso.quick.passkeys.$id'));
      await l.signOut();
      await l.close();
    });
    expect(keys.plainKeys, isNot(contains('liso.quick.passkeys.$id')));
  });

  testWidgets('Windows: PIN note and a 4-digit minimum', (tester) async {
    final fake = FakePasskeys()..available = false;
    final (c, liso) = await _app(
      tester,
      fake,
      withPasskey: false,
      platform: DevicePlatform.windows,
    );
    await _passwordUnlock(tester);
    expect(liso.pinMinLength, 4);
    await _openSecurity(tester, c);
    final note = find.byKey(const Key('security.pin_note'));
    expect(note, findsOneWidget);
    expect(
      (tester.widget(note) as Text).data,
      contains(t('pin_software_store_note')),
    );
  });

  testWidgets('macOS: the usual PIN description', (tester) async {
    final fake = FakePasskeys()..available = false;
    final (c, _) = await _app(tester, fake, withPasskey: false);
    await _passwordUnlock(tester);
    await _openSecurity(tester, c);
    expect(find.text(t('unlock_with_pin_desc')), findsOneWidget);
    expect(find.textContaining(t('pin_software_store_note')), findsNothing);
  });
}
