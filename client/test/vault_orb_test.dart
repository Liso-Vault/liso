// SPDX-License-Identifier: AGPL-3.0-only
// The decorative vault orb: animates and drags in both palettes, and stays still under
// reduced motion.
import 'package:flutter_test/flutter_test.dart';
import 'package:liso/ui/vault_orb.dart';
import 'package:material_ui/material_ui.dart';

Widget _host({required Brightness brightness, bool reduceMotion = false}) {
  return MaterialApp(
    theme: ThemeData(brightness: brightness),
    home: Builder(
      builder: (context) => MediaQuery(
        data: MediaQuery.of(context).copyWith(disableAnimations: reduceMotion),
        child: const Scaffold(
          body: Center(
            child: SizedBox(width: 300, height: 300, child: VaultOrb()),
          ),
        ),
      ),
    ),
  );
}

void main() {
  for (final brightness in Brightness.values) {
    testWidgets('animates, drags and taps in $brightness', (tester) async {
      await tester.pumpWidget(_host(brightness: brightness));
      expect(find.byType(VaultOrb), findsOneWidget);
      expect(
        tester.getSize(
          find.descendant(
            of: find.byType(VaultOrb),
            matching: find.byType(CustomPaint),
          ),
        ),
        const Size(300, 300),
      );
      for (var i = 0; i < 5; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      await tester.drag(find.byType(VaultOrb), const Offset(80, -40));
      await tester.pump(const Duration(milliseconds: 16));
      await tester.pump(const Duration(milliseconds: 500));
      await tester.tap(find.byType(VaultOrb));
      await tester.pump(const Duration(milliseconds: 300));
      expect(tester.takeException(), isNull);
      expect(tester.binding.hasScheduledFrame, isTrue);
    });
  }

  testWidgets('reduced motion renders a static frame without a ticker', (
    tester,
  ) async {
    await tester.pumpWidget(
      _host(brightness: Brightness.dark, reduceMotion: true),
    );
    await tester.pump();
    expect(tester.binding.hasScheduledFrame, isFalse);
    await tester.drag(find.byType(VaultOrb), const Offset(60, 0));
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(tester.binding.hasScheduledFrame, isFalse);
  });
}
