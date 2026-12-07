// SPDX-License-Identifier: AGPL-3.0-only
import 'package:flutter_test/flutter_test.dart';
import 'package:liso/l10n/l10n.dart';
import 'package:liso/ui/phrase_input.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _validPhrase12 =
    'abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon about';

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    await initLocalization(quiet: true);
  });

  Widget wrap(Widget child) => LisoLocalization(
    child: MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: child,
        ),
      ),
    ),
  );

  test('parsePhraseWords handles whitespace, commas, and numbered lists', () {
    expect(
      parsePhraseWords('1. Abandon\n2) ability, 3: able  about'),
      ['abandon', 'ability', 'able', 'about'],
    );
    expect(
      parsePhraseWords('  1.abandon   2)ability  '),
      ['abandon', 'ability'],
    );
  });

  testWidgets('renders 24 numbered cells and toggles to 12 preserving words', (
    tester,
  ) async {
    final ctl = TextEditingController();
    addTearDown(ctl.dispose);

    await tester.pumpWidget(
      wrap(
        PhraseInputGrid(
          controller: ctl,
          fieldKey: const Key('restore.phrase'),
          keyPrefix: 'restore.phrase',
          initialWordCount: 24,
        ),
      ),
    );

    expect(find.byKey(const Key('restore.phrase')), findsOneWidget);
    expect(find.byKey(const Key('restore.phrase.word.23')), findsOneWidget);

    await tester.enterText(find.byKey(const Key('restore.phrase')), 'abandon');
    await tester.pump();
    expect(ctl.text, 'abandon');

    await tester.tap(find.byKey(const Key('restore.phrase.count.12')));
    await tester.pump();

    expect(find.byKey(const Key('restore.phrase.word.11')), findsOneWidget);
    expect(find.byKey(const Key('restore.phrase.word.23')), findsNothing);
    expect(ctl.text, 'abandon');
  });

  testWidgets('pasting a 12-word phrase into cell 0 fills all 12 cells', (
    tester,
  ) async {
    final words = _validPhrase12.split(' ');
    final ctl = TextEditingController();
    addTearDown(ctl.dispose);

    await tester.pumpWidget(
      wrap(
        PhraseInputGrid(
          controller: ctl,
          fieldKey: const Key('restore.phrase'),
          keyPrefix: 'restore.phrase',
          initialWordCount: 24,
        ),
      ),
    );

    await tester.enterText(
      find.byKey(const Key('restore.phrase')),
      _validPhrase12,
    );
    await tester.pumpAndSettle();

    expect(ctl.text, _validPhrase12);
    expect(find.byKey(const Key('restore.phrase.word.11')), findsOneWidget);
    expect(find.byKey(const Key('restore.phrase.word.12')), findsNothing);
    expect(
      tester
          .widget<TextField>(find.byKey(const Key('restore.phrase.word.11')))
          .controller!
          .text,
      words[11],
    );
    expect(find.text('12 / 12'), findsOneWidget);
  });

  testWidgets('shows BIP-39 suggestions and tapping one fills and advances', (
    tester,
  ) async {
    final ctl = TextEditingController();
    addTearDown(ctl.dispose);

    await tester.pumpWidget(
      wrap(
        PhraseInputGrid(
          controller: ctl,
          fieldKey: const Key('restore.phrase'),
          keyPrefix: 'restore.phrase',
          initialWordCount: 12,
        ),
      ),
    );

    await tester.tap(find.byKey(const Key('restore.phrase')));
    await tester.pump();
    await tester.enterText(find.byKey(const Key('restore.phrase')), 'aband');
    await tester.pumpAndSettle();

    final chip = find.byKey(const Key('restore.phrase.suggest.abandon'));
    expect(chip, findsOneWidget);

    await tester.tap(chip);
    await tester.pumpAndSettle();

    expect(ctl.text, 'abandon');
    final nextField = tester.widget<TextField>(
      find.byKey(const Key('restore.phrase.word.1')),
    );
    expect(nextField.focusNode!.hasFocus, isTrue);
  });

  testWidgets('external controller.clear() clears all cells', (tester) async {
    final ctl = TextEditingController(text: _validPhrase12);
    addTearDown(ctl.dispose);

    await tester.pumpWidget(
      wrap(
        PhraseInputGrid(
          controller: ctl,
          fieldKey: const Key('restore.phrase'),
          keyPrefix: 'restore.phrase',
          initialWordCount: 12,
        ),
      ),
    );

    expect(find.text('12 / 12'), findsOneWidget);

    ctl.clear();
    await tester.pump();

    expect(find.text('0 / 12'), findsOneWidget);
    expect(
      tester
          .widget<TextField>(find.byKey(const Key('restore.phrase')))
          .controller!
          .text,
      isEmpty,
    );
  });
}
