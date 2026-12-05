// SPDX-License-Identifier: AGPL-3.0-only
// "What's new" after an update (lib/features/whats_new): version compare, a fresh install
// shows nothing and records the version, an upgrade shows every unseen line once, "Got it"
// records the version, and nothing opens while locked.
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:liso/core/prefs.dart';
import 'package:liso/features/whats_new/whats_new_changelog.dart';
import 'package:liso/features/whats_new/whats_new_sheet.dart';
import 'package:liso/l10n/l10n.dart';
import 'package:liso/state/providers.dart';
import 'package:liso_sdk/liso_sdk.dart' show LisoState;
import 'package:material_symbols_icons/symbols.dart';
import 'package:material_ui/material_ui.dart';

import 'helpers.dart';

const _changelog = <String, List<WhatsNewLine>>{
  '2.3.0': [(Symbols.bolt_rounded, 'whats_new_test_c')],
  '2.2.0': [
    (Symbols.schedule_rounded, 'whats_new_test_a'),
    (Symbols.fingerprint_rounded, 'whats_new_test_b'),
  ],
  '2.0.0': [(Symbols.upload_file_rounded, 'whats_new_test_old')],
};

class _State extends LisoStateNotifier {
  _State(this.initial);
  final LisoState initial;
  @override
  LisoState? build() => initial;
  void set(LisoState s) => state = s;
}

Future<ProviderContainer> _pump(
  WidgetTester tester, {
  required AppPrefs prefs,
  required String version,
  LisoState initial = LisoState.unlocked,
  Size size = const Size(400, 900),
}) async {
  tester.view
    ..physicalSize = size
    ..devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.runAsync(() => initLocalization(quiet: true));
  final container = ProviderContainer(
    overrides: [
      prefsProvider.overrideWithValue(prefs),
      lisoStateProvider.overrideWith(() => _State(initial)),
    ],
  );
  addTearDown(container.dispose);
  await tester.runAsync(() async {
    await tester.pumpWidget(
      LisoLocalization(
        child: UncontrolledProviderScope(
          container: container,
          child: Builder(
            builder: (c) => MaterialApp(
              localizationsDelegates: c.l10nDelegates,
              supportedLocales: supportedLocales,
              locale: c.l10nLocale,
              home: Scaffold(
                body: WhatsNewHost(
                  currentVersion: version,
                  changelog: _changelog,
                ),
              ),
            ),
          ),
        ),
      ),
    );
    for (var i = 0; i < 20; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
      await tester.pump();
    }
  });
  await tester.pumpAndSettle();
  return container;
}

/// Settles both the fake clock and the real one: the sheet was opened inside `runAsync`, so
/// the host's `await` on it resumes on the real event loop.
Future<void> _settle(WidgetTester tester) async {
  await tester.pumpAndSettle();
  await tester.runAsync(
    () => Future<void>.delayed(const Duration(milliseconds: 20)),
  );
  await tester.pumpAndSettle();
}

void main() {
  test('compareVersions orders major.minor.patch numerically', () {
    expect(compareVersions('2.10.0', '2.9.9'), greaterThan(0));
    expect(compareVersions('2.2.0+75', '2.2.0'), 0);
    expect(compareVersions('2.1.0', '2.2'), lessThan(0));
    expect(parseVersion('abc'), isNull);
    expect(
      unseenChanges(
        lastSeen: '2.1.0',
        current: '2.3.0',
        changelog: _changelog,
      ).map((l) => l.$2),
      ['whats_new_test_c', 'whats_new_test_a', 'whats_new_test_b'],
    );
  });

  test('every shipped changelog version parses', () {
    for (final v in whatsNewChangelog.keys) {
      expect(parseVersion(v), isNotNull, reason: v);
    }
  });

  testWidgets('a new account is recorded at creation and sees nothing', (
    tester,
  ) async {
    final prefs = await testPrefs()
      ..lastSeenWhatsNewVersion = null; // no record yet
    markWhatsNewFreshAccount(prefs, '2.3.0');
    await _pump(tester, prefs: prefs, version: '2.3.0');
    expect(find.byKey(const Key('whats_new.sheet')), findsNothing);
    expect(prefs.lastSeenWhatsNewVersion, '2.3.0');
  });

  testWidgets('an existing vault with no record sees this version once', (
    tester,
  ) async {
    final prefs = await testPrefs()
      ..lastSeenWhatsNewVersion = null; // no record yet
    await _pump(tester, prefs: prefs, version: '2.3.0');
    expect(find.byKey(const Key('whats_new.sheet')), findsOneWidget);
    expect(find.text('whats_new_test_c'), findsOneWidget);
    expect(
      find.text('whats_new_test_a'),
      findsNothing,
    ); // older versions: not replayed
    await tester.tap(find.byKey(const Key('whats_new.got_it')));
    await _settle(tester);
    expect(prefs.lastSeenWhatsNewVersion, '2.3.0');
  });

  test(
    'no record and no entry for this version: nothing, version recorded',
    () async {
      final prefs = await testPrefs()
        ..lastSeenWhatsNewVersion = null; // no record yet
      expect(pendingWhatsNew(prefs, '2.4.0', changelog: _changelog), isEmpty);
      expect(prefs.lastSeenWhatsNewVersion, '2.4.0');
    },
  );

  testWidgets('upgrade shows every unseen line; Got it records the version', (
    tester,
  ) async {
    final prefs = await testPrefs({'whats_new_seen': '2.1.0'});
    await _pump(tester, prefs: prefs, version: '2.3.0');
    expect(find.byKey(const Key('whats_new.sheet')), findsOneWidget);
    expect(find.byType(Dialog), findsNothing); // phone width: a bottom sheet
    expect(find.text('whats_new_test_a'), findsOneWidget);
    expect(find.text('whats_new_test_b'), findsOneWidget);
    expect(find.text('whats_new_test_c'), findsOneWidget);
    expect(find.text('whats_new_test_old'), findsNothing);
    expect(prefs.lastSeenWhatsNewVersion, '2.1.0'); // not until dismissed

    await tester.tap(find.byKey(const Key('whats_new.got_it')));
    await _settle(tester);
    expect(find.byKey(const Key('whats_new.sheet')), findsNothing);
    expect(prefs.lastSeenWhatsNewVersion, '2.3.0');

    // Next launch of the same version: nothing.
    await tester.pumpWidget(const SizedBox());
    await _pump(tester, prefs: prefs, version: '2.3.0');
    expect(find.byKey(const Key('whats_new.sheet')), findsNothing);
  });

  testWidgets('wide screens get a dialog', (tester) async {
    final prefs = await testPrefs({'whats_new_seen': '2.2.0'});
    await _pump(
      tester,
      prefs: prefs,
      version: '2.3.0',
      size: const Size(1200, 900),
    );
    expect(find.byType(Dialog), findsOneWidget);
    expect(find.text('whats_new_test_c'), findsOneWidget);
    expect(find.text('whats_new_test_a'), findsNothing);
  });

  testWidgets('waits for unlock, closes on lock without recording', (
    tester,
  ) async {
    final prefs = await testPrefs({'whats_new_seen': '2.1.0'});
    final container = await _pump(
      tester,
      prefs: prefs,
      version: '2.2.0',
      initial: LisoState.locked,
    );
    expect(find.byKey(const Key('whats_new.sheet')), findsNothing);

    final state = container.read(lisoStateProvider.notifier) as _State;
    state.set(LisoState.unlocked);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('whats_new.sheet')), findsOneWidget);

    state.set(LisoState.locked);
    await _settle(tester);
    expect(find.byKey(const Key('whats_new.sheet')), findsNothing);
    expect(prefs.lastSeenWhatsNewVersion, '2.1.0');

    state.set(LisoState.unlocked);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('whats_new.sheet')), findsOneWidget);
  });
}
