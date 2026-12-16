// SPDX-License-Identifier: AGPL-3.0-only
// The intro film's entry points (empty-vault card, Settings row) and the player's error state.
import 'dart:convert';

import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:liso/app/router.dart';
import 'package:liso/features/film/film_config.dart';
import 'package:liso/features/film/film_player.dart';
import 'package:liso/l10n/l10n.dart';
import 'package:liso/state/providers.dart';
import 'package:liso_sdk/liso_sdk.dart';
import 'package:material_ui/material_ui.dart';
import 'package:video_player/video_player.dart';

import 'helpers.dart';
import 'widget_helpers.dart';

/// A player that never starts (no media plugin under flutter test).
class _FailingController extends VideoPlayerController {
  _FailingController(super.film) : super.networkUrl();

  @override
  Future<void> initialize() async => throw StateError('no media plugin');
}

void main() {
  Future<ProviderContainer> open(
    WidgetTester tester, {
    Map<String, Object> prefs = const {},
    Size size = const Size(420, 900),
  }) async {
    final store = MemoryLocalStore();
    final keys = InMemorySecureKeyStore();
    await tester.runAsync(() async {
      final l = await openTestLiso(store: store, keyStore: keys);
      await l.createAccount(password: testPassword);
      await l.close();
    });
    final c = await pumpLisoApp(tester, [
      ...testOverrides(
        prefs: await testPrefs({'auto_lock_seconds': 0, ...prefs}),
        store: store,
        keyStore: keys,
      ),
      filmControllerFactoryProvider.overrideWithValue(_FailingController.new),
    ]);
    tester.view
      ..physicalSize = size
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.binding.setSurfaceSize(size);
    expect(find.byKey(const Key('film.tour_card')), findsNothing);
    await enterKey(tester, 'unlock.password', testPassword);
    await tapKey(tester, 'unlock.submit');
    await settle(tester, rounds: 15);
    return c;
  }

  final disabled = jsonEncode({'schema': 1, 'enabled': false});

  testWidgets('empty vault: tour card shows, and dismissing it is remembered', (
    tester,
  ) async {
    final c = await open(tester);
    expect(find.byKey(const Key('vault.empty_add')), findsOneWidget);
    expect(find.byKey(const Key('film.tour_card')), findsOneWidget);
    expect(
      find.text('Watch the ${kBundledFilm.durationLabel} tour'),
      findsOneWidget,
    );
    await tapKey(tester, 'film.tour_dismiss');
    expect(find.byKey(const Key('film.tour_card')), findsNothing);
    expect(c.read(prefsProvider).filmTourDone, isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('empty vault: opening the film keeps the card; only ✕ hides it', (
    tester,
  ) async {
    final c = await open(tester);
    await tapKey(tester, 'film.tour_open');
    await settle(tester, rounds: 6);
    expect(find.byKey(const Key('film.player')), findsOneWidget);
    await tapKey(tester, 'film.close');
    await settle(tester, rounds: 4);
    expect(find.byKey(const Key('film.tour_card')), findsOneWidget);
    expect(c.read(prefsProvider).filmTourDone, isFalse);
    expect(tester.takeException(), isNull);
  });

  testWidgets('empty vault: no card once done', (tester) async {
    await open(tester, prefs: {'film_tour_done': true});
    expect(find.byKey(const Key('vault.empty_add')), findsOneWidget);
    expect(find.byKey(const Key('film.tour_card')), findsNothing);
  });

  testWidgets('Settings: the Watch the Intro Film row opens the player', (
    tester,
  ) async {
    final c = await open(tester);
    c.read(routerProvider).go('/settings');
    await settle(tester, rounds: 4);
    final row = find.byKey(const Key('settings.film'));
    await tester.ensureVisible(row);
    expect(row, findsOneWidget);
    expect(find.text(t('film_watch_intro')), findsOneWidget);
    expect(
      find.text('A ${kBundledFilm.durationLabel} tour of Liso'),
      findsOneWidget,
    );
    await tapKey(tester, 'settings.film');
    await settle(tester, rounds: 6);
    expect(find.byKey(const Key('film.player')), findsOneWidget);
    // The player couldn't start: Try Again and Open in Browser.
    expect(find.byKey(const Key('film.failed')), findsOneWidget);
    expect(find.byKey(const Key('film.retry')), findsOneWidget);
    expect(find.byKey(const Key('film.browser')), findsOneWidget);
    await tapKey(tester, 'film.close');
    expect(find.byKey(const Key('film.player')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'Settings: Liso on YouTube row shows with a channel, hides without',
    (tester) async {
      final c = await open(tester);
      c.read(routerProvider).go('/settings');
      await settle(tester, rounds: 4);
      final row = find.byKey(const Key('settings.youtube'));
      await tester.ensureVisible(row);
      expect(row, findsOneWidget);
      expect(find.text('Liso on YouTube'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('Settings: no YouTube row when film.json has no channel', (
    tester,
  ) async {
    final noYt = jsonEncode({
      'schema': 1,
      'enabled': true,
      'landscape': {'mp4': 'https://media.lisovault.com/film/x-1920x1080.mp4'},
    });
    final c = await open(
      tester,
      prefs: {
        'film_config': noYt,
        'film_config_fetched_at': DateTime.now().millisecondsSinceEpoch,
      },
    );
    c.read(routerProvider).go('/settings');
    await settle(tester, rounds: 4);
    expect(find.byKey(const Key('settings.film')), findsOneWidget);
    expect(find.byKey(const Key('settings.youtube')), findsNothing);
  });

  testWidgets('enabled:false hides both entry points', (tester) async {
    final c = await open(
      tester,
      prefs: {
        'film_config': disabled,
        'film_config_fetched_at': DateTime.now().millisecondsSinceEpoch,
      },
    );
    expect(find.byKey(const Key('vault.empty_add')), findsOneWidget);
    expect(find.byKey(const Key('film.tour_card')), findsNothing);
    c.read(routerProvider).go('/settings');
    await settle(tester, rounds: 4);
    expect(find.byKey(const Key('settings.support')), findsOneWidget);
    expect(find.byKey(const Key('settings.film')), findsNothing);
  });

  testWidgets('player: Esc closes it', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute<bool>(
                builder: (_) => FilmPlayerScreen(
                  controllerFor: _FailingController.new,
                  resolve: () async => chooseFilm(
                    kBundledFilm,
                    target: FilmTarget.android,
                    screen: const Size(390, 844),
                  ),
                ),
              ),
            ),
            child: const Text('open'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('film.player')), findsOneWidget);
    expect(find.byKey(const Key('film.failed')), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('film.player')), findsNothing);
  });
}
