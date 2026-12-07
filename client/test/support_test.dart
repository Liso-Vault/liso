// SPDX-License-Identifier: AGPL-3.0-only
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:liso/core/prefs.dart';
import 'package:liso/features/support/support.dart';
import 'package:liso/features/support/support_chat_screen.dart';
import 'package:liso_sdk/liso_sdk.dart';
import 'package:material_ui/material_ui.dart';

import 'helpers.dart';
import 'widget_helpers.dart';

void main() {
  group('SupportContext.fromLocation', () {
    SupportContext at(String loc) =>
        SupportContext.fromLocation(Uri.parse(loc));

    test('maps sign-in routes to topics', () {
      expect(at('/unlock').topic, "Can't unlock");
      expect(at('/welcome').topic, 'Getting started');
      expect(at('/welcome').showServer, isFalse);
      expect(at('/onboarding/server?next=create').topic, 'Creating a vault');
      expect(at('/onboarding/server?next=pair').topic, 'Pairing a device');
      expect(at('/onboarding/server?next=restore').topic, 'Restoring a vault');
      expect(at('/onboarding/pair').topic, 'Pairing a device');
      expect(at('/onboarding/restore').topic, 'Restoring a vault');
      expect(at('/onboarding/migrate').topic, 'Migrating from Liso 1');
      expect(at('/onboarding/phrase').topic, 'Creating a vault');
      expect(at('/onboarding/phrase').screen, 'Create vault: phrase');
    });

    test('anything else is a general request', () {
      expect(at('/settings').topic, 'Support');
      expect(SupportContext.fromLocation(null).topic, 'Support');
    });
  });

  group('buildSupportEmailUri', () {
    test('labels the subject and adds a details block', () {
      final uri = buildSupportEmailUri(
        context: SupportContext.fromLocation(Uri.parse('/unlock')),
        details: const SupportDetails(
          appVersion: '2.2.0 (76)',
          build: 'official build',
          platform: 'iOS 26.1',
          platformShort: 'iOS',
          server: 'Liso Cloud',
          language: 'en',
        ),
        bodyPrompt: 'Describe what happened:',
        tryingPrompt: 'What were you trying to do?',
        detailsNote: 'Please keep the lines below',
      );
      expect(uri.scheme, 'mailto');
      expect(uri.path, supportEmail);
      expect(uri.query, isNot(contains('+')));
      expect(
        uri.queryParameters['subject'],
        "Liso Support · Can't unlock · 2.2.0 (76) · iOS",
      );
      final body = uri.queryParameters['body']!;
      expect(body, startsWith('Describe what happened:'));
      expect(body, contains('What were you trying to do?'));
      expect(body, contains('— Please keep the lines below —'));
      expect(body, contains('App:       Liso 2.2.0 (76), official build'));
      expect(body, contains('Platform:  iOS 26.1'));
      expect(body, contains('Screen:    Unlock'));
      expect(body, contains('Server:    Liso Cloud'));
      expect(body, contains('Language:  en'));
      expect(body, isNot(contains('Redacted Diagnostics')));
    });

    test('welcome leaves out the server (not chosen yet)', () {
      final body = buildSupportEmailUri(
        context: SupportContext.fromLocation(Uri.parse('/welcome')),
        details: const SupportDetails(server: 'Liso Cloud'),
      ).queryParameters['body']!;
      expect(body, isNot(contains('Server:')));
      expect(body, contains('Screen:    Welcome'));
    });

    test('server label never carries an address', () {
      expect(serverModeLabel(ServerMode.selfHosted), 'Self-hosted');
      expect(serverModeLabel(ServerMode.localOnly), 'This device only');
    });
  });

  test('describePlatform keeps only the OS (and browser on the web)', () {
    final mac = describePlatform(
      const DeviceDetails(
        os: 'macOS',
        osVersion: '26.1',
        model: 'MacBook Pro',
        hostname: 'alice-mbp',
        formFactor: 'desktop',
      ),
    );
    expect(mac.platform, 'macOS 26.1');
    expect(mac.short, 'macOS');
    final win = describePlatform(
      const DeviceDetails(os: 'Windows 11 Pro', osVersion: '24H2 (26100)'),
    );
    expect(win.short, 'Windows');
    final web = describePlatform(
      const DeviceDetails(
        os: 'macOS',
        osVersion: '15',
        browser: 'Chrome',
        browserVersion: '131',
        formFactor: 'browser',
      ),
    );
    expect(web.platform, 'Web: Chrome 131 on macOS 15');
    expect(web.short, 'Web');
  });

  testWidgets('welcome shows help and the version; help has no Diagnostics', (
    tester,
  ) async {
    await pumpLisoApp(tester, testOverrides(prefs: await testPrefs()));
    expect(find.byKey(const Key('welcome.create')), findsOneWidget);
    expect(find.byKey(const Key('support.help')), findsOneWidget);
    expect(find.byKey(const Key('support.version')), findsOneWidget);

    await tapKey(tester, 'support.help');
    await settle(tester);
    expect(find.byKey(const Key('support.email')), findsOneWidget);
    expect(find.byKey(const Key('support.website')), findsOneWidget);
    expect(find.byKey(const Key('support.diagnostics')), findsNothing);
  });

  testWidgets('chat sends only after Send and keeps email available', (
    tester,
  ) async {
    var requests = 0;
    await pumpLisoApp(tester, [
      ...testOverrides(prefs: await testPrefs()),
      supportHttpClientProvider.overrideWithValue(
        () => MockClient((request) async {
          requests++;
          final body = jsonDecode(request.body) as Map<String, Object?>;
          expect(body.keys, unorderedEquals(['messages', 'clientContext']));
          return http.Response(
            '{"reply":"Fixture answer","sources":[],"suggestEmail":true}',
            200,
          );
        }),
      ),
    ]);
    await tapKey(tester, 'support.help');
    await tapKey(tester, 'support.chat');
    expect(requests, 0);
    await enterKey(tester, 'support.question', 'la1synthetic_test_fixture');
    await tester.tap(find.byTooltip('Send'));
    await settle(tester);
    expect(requests, 0);
    expect(
      find.text('Remove the possible secret before sending.'),
      findsOneWidget,
    );
    await enterKey(tester, 'support.question', 'How do I restore a vault?');
    await tester.tap(find.byTooltip('Send'));
    await settle(tester);
    expect(requests, 1);
    expect(find.text('Fixture answer', findRichText: true), findsOneWidget);
    expect(find.byTooltip('Email Support'), findsOneWidget);
  });

  testWidgets('unlock screen shows help and the version', (tester) async {
    final store = MemoryLocalStore();
    final keys = InMemorySecureKeyStore();
    await tester.runAsync(() async {
      final l = await openTestLiso(store: store, keyStore: keys);
      await l.createAccount(password: testPassword);
      await l.close();
    });
    await pumpLisoApp(
      tester,
      testOverrides(
        prefs: await testPrefs({'auto_lock_seconds': 0}),
        store: store,
        keyStore: keys,
      ),
    );
    expect(find.byKey(const Key('unlock.password')), findsOneWidget);
    expect(find.byKey(const Key('support.help')), findsOneWidget);
    expect(find.byKey(const Key('support.version')), findsOneWidget);
  });
}
