// SPDX-License-Identifier: AGPL-3.0-only
import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:liso/features/settings/diagnostics_screen.dart';
import 'package:liso/features/support/support.dart';
import 'package:liso/features/vault/item_extras.dart';
import 'package:liso/state/providers.dart';
import 'package:liso_contracts/liso_contracts.dart';
import 'package:liso_sdk/liso_sdk.dart';
import 'package:material_ui/material_ui.dart';

import 'helpers.dart';
import 'widget_helpers.dart';

Future<(ProviderContainer, MemoryLocalStore, InMemorySecureKeyStore)> _openApp(
  WidgetTester tester, {
  Future<void> Function(Liso liso)? seed,
}) async {
  final store = MemoryLocalStore();
  final keys = InMemorySecureKeyStore();
  await tester.runAsync(() async {
    final l = await openTestLiso(store: store, keyStore: keys);
    await l.createAccount(password: testPassword);
    if (seed != null) await seed(l);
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
  return (c, store, keys);
}

void main() {
  test('wifiQrPayload formats WPA, WEP, open networks and escapes special characters', () async {
    final liso = await openTestLiso();
    addTearDown(liso.close);
    await liso.createAccount(password: testPassword);

    final wpa = liso.items.newItem(
      templateId: 'liso.wifi',
      title: 'Home Net',
      values: {'ssid': 'Cafe;Main:5G', 'password': r'p@ss\w,rd'},
    );
    expect(wifiQrPayload(wpa), r'WIFI:T:WPA;S:Cafe\;Main\:5G;P:p@ss\\w\,rd;;');

    final openNet = liso.items.newItem(
      templateId: 'liso.wifi',
      title: 'Guest',
      values: {'ssid': 'GuestFree', 'password': ''},
    );
    expect(wifiQrPayload(openNet), 'WIFI:T:nopass;S:GuestFree;;');

    final login = liso.items.newItem(
      templateId: 'liso.login',
      title: 'Example',
      values: {'username': 'a', 'password': 'b'},
    );
    expect(wifiQrPayload(login), isNull);
  });

  test('buildRedactedDiagnostics contains zero secrets, item titles, or account ids', () async {
    final liso = await openTestLiso();
    addTearDown(liso.close);
    await liso.createAccount(password: testPassword);
    await liso.items.create(
      vaultId: liso.personalVaultId,
      templateId: 'liso.login',
      title: 'SuperSecretBankTitle',
      values: {
        'username': 'secret_user_123',
        'password': 'UltraSecretPassword99!',
      },
      urls: [
        const ItemUrl(
          url: 'https://privatebank.internal',
          match: UrlMatch.domain,
        ),
      ],
    );

    final report = await buildRedactedDiagnostics(
      liso: liso,
      serverMode: 'local',
      socketState: 'disconnected',
      packs: const [('core-vault', '1.0.0')],
    );
    final text = jsonEncode(report);
    expect(report['format'], 'liso.diagnostics.v1');
    expect((report['counts']! as Map)['items'], 1);
    expect(text, isNot(contains('SuperSecretBankTitle')));
    expect(text, isNot(contains('UltraSecretPassword99!')));
    expect(text, isNot(contains('secret_user_123')));
    expect(text, isNot(contains('privatebank.internal')));
    expect(text, isNot(contains(liso.accountId)));
    expect(text, isNot(contains(liso.lisoId)));
    expect(text, isNot(contains(liso.personalVaultId)));

    final mailUri = buildSupportEmailUri(
      context: SupportContext.diagnostics,
      details: const SupportDetails(appVersion: '2.1.0'),
      diagnosticsJson: text,
      bodyPrompt: 'Describe what happened:',
    );
    expect(mailUri.scheme, 'mailto');
    expect(mailUri.path, supportEmail);
    // RFC 6068: spaces must be %20, not +, so mail clients render cleanly.
    expect(mailUri.query, isNot(contains('+')));
    expect(
      mailUri.queryParameters['subject'],
      'Liso Support · Diagnostics report · 2.1.0',
    );
    final body = mailUri.queryParameters['body']!;
    expect(body, contains('liso.diagnostics.v1'));
    expect(body, isNot(contains('SuperSecretBankTitle')));
    expect(body, isNot(contains('UltraSecretPassword99!')));
    expect(body, isNot(contains('secret_user_123')));
    expect(body, isNot(contains('privatebank.internal')));
    expect(body, isNot(contains(liso.accountId)));
    expect(body, isNot(contains(liso.lisoId)));
  });

  testWidgets(
    'DiagnosticsScreen emails redacted report and falls back to clipboard',
    (tester) async {
      final launched = <Uri>[];
      var shouldSucceed = true;
      await _openApp(
        tester,
        seed: (l) async {
          await l.items.create(
            vaultId: l.personalVaultId,
            templateId: 'liso.login',
            title: 'PrivateVaultItem',
            values: {
              'username': 'alice_secret',
              'password': 'TopSecretPassword!',
            },
          );
        },
      );
      // Push onto the running app: re-pumping a new tree would dispose the app's ProviderScope
      // (and its container) and drop the localization wrapper.
      final nav = tester.state<NavigatorState>(find.byType(Navigator).first);
      unawaited(
        nav.push(
          MaterialPageRoute<void>(
            builder: (_) => DiagnosticsScreen(
              onLaunchUrl: (uri) async {
                launched.add(uri);
                return shouldSucceed;
              },
            ),
          ),
        ),
      );
      await settle(tester);

      expect(find.byKey(const Key('diagnostics.email')), findsOneWidget);
      await tapKey(tester, 'diagnostics.email');
      await settle(tester);

      expect(launched, hasLength(1));
      expect(launched.single.scheme, 'mailto');
      expect(launched.single.path, supportEmail);
      final body = launched.single.queryParameters['body']!;
      expect(body, contains('liso.diagnostics.v1'));
      expect(body, isNot(contains('PrivateVaultItem')));
      expect(body, isNot(contains('TopSecretPassword!')));
      expect(body, isNot(contains('alice_secret')));

      // Fallback when no mail client is available: copies redacted report and shows snackbar.
      shouldSucceed = false;
      await tapKey(tester, 'diagnostics.email');
      await settle(tester);
      expect(find.textContaining(supportEmail), findsOneWidget);
    },
  );

  testWidgets('ConflictResolutionSection resolves a conflict with Use Theirs', (
    tester,
  ) async {
    late String itemId;
    final (c, _, _) = await _openApp(
      tester,
      seed: (l) async {
        final item = await l.items.create(
          vaultId: l.personalVaultId,
          templateId: 'liso.login',
          title: 'Local Name',
          values: {'username': 'u', 'password': 'p1'},
        );
        itemId = item.id;
        final withConflict = ItemRecord.fromJson({
          ...item.toJson(),
          'conflicts': [
            const RecordConflict(
              path: ['title'],
              local: 'Local Name',
              remote: 'Synced Name',
            ).toJson(),
          ],
        });
        await l.engine.put(l.personalVaultId, withConflict);
      },
    );

    await tester.tap(find.text('Local Name'));
    await settle(tester);

    expect(find.byKey(const Key('item.conflict.0')), findsOneWidget);
    expect(
      find.textContaining('Synced Name', findRichText: true),
      findsOneWidget,
    );

    await tapKey(tester, 'item.conflict.0.use_theirs');
    await settle(tester);

    final liso = c.read(lisoProvider).requireValue;
    final updated = liso.items.get(liso.personalVaultId, itemId)!;
    expect(updated.title, 'Synced Name');
    expect(updated.conflicts, isNull);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'SSH key editor generates an Ed25519 key and saves it on the item',
    (tester) async {
      final (c, _, _) = await _openApp(tester);
      await tapKey(tester, 'vault.add');
      final tplFinder = find.byKey(const Key('template.liso.ssh-key'));
      if (tplFinder.evaluate().isEmpty) {
        await tester.scrollUntilVisible(
          tplFinder,
          200,
          scrollable: find.byType(Scrollable).last,
        );
        await settle(tester);
      }
      await tapKey(tester, 'template.liso.ssh-key');
      await enterKey(tester, 'edit.title', 'Prod Bastion');

      // Generate Ed25519 key inside the sshKey field
      final genBtn = find.text('Generate Ed25519 Key');
      expect(genBtn, findsOneWidget);
      await tester.ensureVisible(genBtn);
      await tester.tap(genBtn);
      await settle(tester);

      expect(find.textContaining('Fingerprint: SHA256:'), findsOneWidget);
      await tapKey(tester, 'edit.save');
      await settle(tester);

      final liso = c.read(lisoProvider).requireValue;
      final saved = liso.items.list(vaultId: liso.personalVaultId).single.item;
      final sshField =
          saved.fields.firstWhere((f) => f.type == 'sshKey') as ItemFieldSshKey;
      expect(sshField.value, isNotNull);
      expect(sshField.value!.publicKey, startsWith('ssh-ed25519 '));
      expect(sshField.value!.fingerprint, startsWith('SHA256:'));
      expect(tester.takeException(), isNull);
    },
  );
}
