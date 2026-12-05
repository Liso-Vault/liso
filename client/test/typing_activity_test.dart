// SPDX-License-Identifier: AGPL-3.0-only
// On-screen keyboard typing arrives as text input, not key events or taps: it must still
// count as activity for the idle auto-lock, and a changed auto-lock setting applies at once.
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:liso/app/app.dart';
import 'package:liso/state/providers.dart';
import 'package:liso_sdk/liso_sdk.dart';
import 'package:material_ui/material_ui.dart';

import 'helpers.dart';

void main() {
  testWidgets('typing into a focused field postpones the idle lock', (
    tester,
  ) async {
    final prefs = await testPrefs({
      'auto_lock_seconds': 2,
      'lock_on_background': false,
    });
    late Liso liso;
    await tester.runAsync(() async {
      liso = await openTestLiso();
      await liso.createAccount(password: testPassword);
    });
    final focus = FocusNode();
    final text = TextEditingController();
    addTearDown(focus.dispose);
    addTearDown(text.dispose);
    final key = GlobalKey();
    await tester.pumpWidget(
      ProviderScope(
        overrides: testOverrides(prefs: prefs, opener: (_) async => liso),
        child: MaterialApp(
          home: SecurityLayer(
            key: key,
            child: Scaffold(
              body: TextField(
                key: const Key('note'),
                controller: text,
                focusNode: focus,
              ),
            ),
          ),
        ),
      ),
    );
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await tester.pump();
    final c = ProviderScope.containerOf(key.currentContext!);
    expect(c.read(lisoStateProvider), LisoState.unlocked);

    // Arms the idle timer the way changing the setting in Security does.
    c.read(lockPrefsRevisionProvider.notifier).bump();
    focus.requestFocus();
    await tester.pump();

    for (var i = 0; i < 3; i++) {
      await tester.pump(const Duration(milliseconds: 1500));
      await tester.enterText(find.byKey(const Key('note')), 'typing $i');
      await tester.pump();
    }
    // 4.5 s since the timer was armed, but never 2 s without typing. (Let any lock the
    // timer started finish on real async time before checking.)
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await tester.pump();
    expect(liso.isUnlocked, isTrue);

    await tester.pump(const Duration(milliseconds: 2500));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await tester.pump();
    expect(liso.isUnlocked, isFalse);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
  });
}
