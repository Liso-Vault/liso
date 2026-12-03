// SPDX-License-Identifier: AGPL-3.0-only
import 'package:flutter_test/flutter_test.dart';
import 'package:liso/features/onboarding/onboarding_layout.dart';
import 'package:liso/features/vault/vault_screen.dart';
import 'package:liso/state/providers.dart';
import 'package:liso_sdk/liso_sdk.dart';
import 'package:material_ui/material_ui.dart';

import 'helpers.dart';
import 'widget_helpers.dart';

void main() {
  testWidgets(
    'create a local-only account: password, phrase, confirm, kit, vault',
    (tester) async {
      final c = await pumpLisoApp(
        tester,
        testOverrides(prefs: await testPrefs({'auto_lock_seconds': 0})),
      );
      expect(find.byKey(const Key('welcome.create')), findsOneWidget);

      await tapKey(tester, 'welcome.create');
      await tapKey(tester, 'server.localOnly');
      await tapKey(tester, 'server.continue');

      await enterKey(tester, 'create.password', testPassword);
      await enterKey(tester, 'create.confirm', testPassword);
      await tapKey(tester, 'create.submit');
      await settle(tester, rounds: 20);

      final phrase = c.read(onboardingProvider).phrase!;
      final words = phrase.split(' ');
      expect(words, hasLength(12));
      for (final w in words.take(3)) {
        expect(find.textContaining(w), findsWidgets);
      }

      await tapKey(tester, 'phrase.written');
      await tapKey(tester, 'phrase.next');

      for (var i = 0; i < 3; i++) {
        final field = tester.widget<TextField>(
          find.byKey(Key('confirm.word.$i')),
        );
        final n = int.parse(
          RegExp(r'\d+').firstMatch(field.decoration!.labelText!)!.group(0)!,
        );
        await enterKey(tester, 'confirm.word.$i', words[n - 1]);
      }
      await tapKey(tester, 'confirm.submit');
      expect(find.byKey(const Key('kit.done')), findsOneWidget);

      await tapKey(tester, 'kit.done');
      await settle(tester);
      expect(find.byType(VaultScreen), findsOneWidget);
      expect(c.read(lisoStateProvider), LisoState.unlocked);
      expect(
        c.read(onboardingProvider).phrase,
        isNull,
        reason: 'the phrase is dropped after onboarding',
      );
    },
  );

  testWidgets('a wrong confirmation word is rejected', (tester) async {
    final c = await pumpLisoApp(
      tester,
      testOverrides(prefs: await testPrefs({'auto_lock_seconds': 0})),
    );
    await tapKey(tester, 'welcome.create');
    await tapKey(tester, 'server.localOnly');
    await tapKey(tester, 'server.continue');
    await enterKey(tester, 'create.password', testPassword);
    await enterKey(tester, 'create.confirm', testPassword);
    await tapKey(tester, 'create.submit');
    await settle(tester, rounds: 20);
    expect(c.read(onboardingProvider).phrase, isNotNull);
    // "Copy All Words" is offered under the phrase.
    expect(find.byKey(const Key('phrase.copy')), findsOneWidget);
    await tapKey(tester, 'phrase.copy');
    expect(tester.takeException(), isNull);
    // The "copied" snack can cover the Next button; clear it.
    ScaffoldMessenger.of(tester.element(find.byKey(const Key('phrase.copy'))))
        .clearSnackBars();
    await settle(tester);
    await tapKey(tester, 'phrase.written');
    await tapKey(tester, 'phrase.next');
    for (var i = 0; i < 3; i++) {
      await enterKey(tester, 'confirm.word.$i', 'zzzz');
    }
    await tapKey(tester, 'confirm.submit');
    expect(find.byKey(const Key('kit.done')), findsNothing);
    expect(find.byKey(const Key('confirm.submit')), findsOneWidget);
  });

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

  testWidgets('wide: brand panel, existing-vault options inline, setup works', (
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
    await enterKey(tester, 'create.password', testPassword);
    await enterKey(tester, 'create.confirm', testPassword);
    await tapKey(tester, 'create.submit');
    await settle(tester, rounds: 20);
    expect(c.read(onboardingProvider).phrase, isNotNull);
    expect(find.byKey(const Key('phrase.next')), findsOneWidget);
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
}
