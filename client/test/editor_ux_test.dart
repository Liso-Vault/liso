// SPDX-License-Identifier: AGPL-3.0-only
// The simpler editor: essentials first, the rest folded away, one website and one notes box,
// a confirmation before throwing edits away, and 2FA set up like an authenticator app.
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:liso/app/router.dart';
import 'package:liso/features/otp/otp_setup.dart';
import 'package:liso/ui/segmented.dart';
import 'package:liso/state/vault_repository.dart';
import 'package:liso_contracts/liso_contracts.dart';
import 'package:liso_sdk/liso_sdk.dart';
import 'package:material_ui/material_ui.dart';

import 'helpers.dart';
import 'widget_helpers.dart';

Future<ProviderContainer> _open(WidgetTester tester) async {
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
  await enterKey(tester, 'unlock.password', testPassword);
  await tapKey(tester, 'unlock.submit');
  await settle(tester, rounds: 15);
  return c;
}

const _secret = 'JBSWY3DPEHPK3PXP';

void main() {
  testWidgets('a new login shows the essentials; the rest is one tap away', (
    tester,
  ) async {
    final c = await _open(tester);
    await tapKey(tester, 'vault.add');
    await tapKey(tester, 'template.liso.login');

    for (final k in [
      'edit.title',
      'field.username',
      'field.password',
      'field.website',
    ]) {
      expect(find.byKey(Key(k)), findsOneWidget, reason: k);
    }
    expect(find.byKey(const Key('field.totp')), findsOneWidget);
    expect(find.text('Set Up 2FA'), findsOneWidget);
    expect(
      find.byKey(const Key('field.email')),
      findsNothing,
      reason: 'folded under More',
    );
    // One Notes box: the template's notes field, not a second item-level one.
    expect(find.byKey(const Key('field.note')), findsOneWidget);
    expect(find.byKey(const Key('edit.notes')), findsNothing);

    await tapKey(tester, 'edit.more_fields');
    expect(find.byKey(const Key('field.email')), findsOneWidget);

    await enterKey(tester, 'edit.title', 'Example');
    await enterKey(tester, 'field.website', 'example.com');
    await tapKey(tester, 'edit.save');
    await settle(tester);

    final item = c
        .read(vaultRepositoryProvider)!
        .items(const ItemFilter())
        .single
        .item;
    // The website field is the item's first website, the one the browser extension matches.
    expect(item.urls.map((u) => u.url), ['https://example.com']);
    final website = item.fields.firstWhere((f) => f.id == 'website');
    expect(fieldValue(website), 'https://example.com');
    expect(tester.takeException(), isNull);
  });

  testWidgets('closing with unsaved changes asks first', (tester) async {
    await _open(tester);
    await tapKey(tester, 'vault.add');
    await tapKey(tester, 'template.liso.login');
    await enterKey(tester, 'edit.title', 'Draft');
    await tester.tap(find.byType(CloseButton));
    await settle(tester);
    expect(find.text('Discard Changes?'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await settle(tester);
    expect(
      find.byKey(const Key('edit.title')),
      findsOneWidget,
      reason: 'still editing',
    );
  });

  testWidgets('2FA in a login: enter the setup key, see the live code, save', (
    tester,
  ) async {
    final c = await _open(tester);
    await tapKey(tester, 'vault.add');
    await tapKey(tester, 'template.liso.login');
    await enterKey(tester, 'edit.title', 'GitHub');
    await tapKey(tester, 'field.totp');
    if (find.byKey(const Key('otp.choice.key')).evaluate().isNotEmpty) {
      await tapKey(tester, 'otp.choice.key');
    }
    expect(
      find.byKey(const Key('otp.issuer')),
      findsNothing,
      reason: 'the login has a title',
    );
    await enterKey(tester, 'otp.secret', 'jbsw y3dp ehpk 3pxp');
    expect(
      find.text('Current code: check that it matches the website'),
      findsOneWidget,
    );
    await tapKey(tester, 'otp.save');
    await settle(tester);
    expect(find.byKey(const Key('field.totp.remove')), findsOneWidget);
    await tapKey(tester, 'edit.save');
    await settle(tester);

    final item = c
        .read(vaultRepositoryProvider)!
        .items(const ItemFilter())
        .single
        .item;
    final totp = item.fields.whereType<ItemFieldTotp>().single.value!;
    expect(totp.secret, _secret);
    expect(totp.period, 30);
    expect(tester.takeException(), isNull);
  });

  testWidgets('2FA tab: add a code by typing the setup key', (tester) async {
    final c = await _open(tester);
    c.read(routerProvider).go('/otp');
    await settle(tester, rounds: 4);
    await tapKey(tester, 'otp.empty_add');
    if (find.byKey(const Key('otp.choice.key')).evaluate().isNotEmpty) {
      await tapKey(tester, 'otp.choice.key');
    }
    await enterKey(tester, 'otp.issuer', 'GitHub');
    await enterKey(tester, 'otp.account', 'alice@example.com');
    await enterKey(tester, 'otp.secret', _secret);
    await tapKey(tester, 'otp.advanced');
    // The digits segment, not the countdown ring (which can also read "8").
    await tester.tap(
      find.descendant(
        of: find.byWidgetPredicate((w) => w is Segmented),
        matching: find.text('8'),
      ),
    );
    await settle(tester);
    await tapKey(tester, 'otp.save');
    await settle(tester, rounds: 8);

    final entries = c.read(otpEntriesProvider);
    expect(entries, hasLength(1));
    expect(entries.single.item.title, 'GitHub');
    expect(entries.single.totp!.digits, 8);
    expect(find.textContaining('GitHub', findRichText: true), findsWidgets);
    expect(tester.takeException(), isNull);
  });

  test('setup input: links, bare keys and junk', () {
    expect(parseOtpInput('jbsw y3dp ehpk 3pxp').totp!.secret, _secret);
    final a = parseOtpInput(
      'otpauth://totp/ACME:bob?secret=$_secret&issuer=ACME&digits=8',
    );
    expect((a.issuer, a.label, a.totp!.digits), ('ACME', 'bob', 8));
    expect(() => parseOtpInput('not a key!'), throwsA(anything));
  });
}
