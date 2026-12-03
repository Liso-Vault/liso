// SPDX-License-Identifier: AGPL-3.0-only
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:liso/app/app.dart';
import 'package:liso/l10n/l10n.dart';
import 'package:material_ui/material_ui.dart';

/// Pumps the whole app (localization, providers, router) and waits for en.json and the engine.
Future<ProviderContainer> pumpLisoApp(
  WidgetTester tester,
  List<Override> overrides,
) async {
  await tester.binding.setSurfaceSize(const Size(420, 900));
  addTearDown(() => tester.binding.setSurfaceSize(null));
  await initLocalization(quiet: true);
  final key = GlobalKey();
  await tester.runAsync(() async {
    await tester.pumpWidget(
      LisoLocalization(
        child: ProviderScope(
          overrides: overrides,
          child: LisoApp(key: key),
        ),
      ),
    );
    // Translation assets and Liso.open complete on real async work.
    for (var i = 0; i < 20; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
      await tester.pump();
    }
  });
  await settle(tester);
  return ProviderScope.containerOf(key.currentContext!);
}

/// Lets real async work (SDK, storage) finish, then pumps frames. Bounded: periodic tickers
/// (TOTP countdowns) never settle.
Future<void> settle(WidgetTester tester, {int rounds = 10}) async {
  for (var i = 0; i < rounds; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump(const Duration(milliseconds: 50));
  }
}

Future<void> tapKey(WidgetTester tester, String key) async {
  final f = find.byKey(Key(key));
  await tester.ensureVisible(f);
  await tester.pump();
  await tester.tap(f);
  await settle(tester);
}

Future<void> enterKey(WidgetTester tester, String key, String text) async {
  final f = find.byKey(Key(key));
  await tester.ensureVisible(f);
  await tester.enterText(f, text);
  await tester.pump();
}
