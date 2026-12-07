// SPDX-License-Identifier: AGPL-3.0-only
import 'package:flutter_test/flutter_test.dart';
import 'package:liso/l10n/l10n.dart';
import 'package:liso/ui/adaptive_sheet.dart';
import 'package:liso/ui/dialogs.dart';
import 'package:liso/ui/phrase_input.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  Widget host({required double width, required Widget child}) => MediaQuery(
    data: MediaQueryData(size: Size(width, 844)),
    child: MaterialApp(home: Scaffold(body: child)),
  );

  testWidgets('confirmDialog uses bottom sheet on phone and AlertDialog on wide', (
    tester,
  ) async {
    bool? compactResult;
    await tester.pumpWidget(
      host(
        width: 390,
        child: Builder(
          builder: (context) => FilledButton(
            onPressed: () async {
              compactResult = await confirmDialog(
                context,
                title: 'Delete item?',
                message: 'This cannot be undone.',
                destructive: true,
              );
            },
            child: const Text('Open'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();

    expect(find.byType(BottomSheet), findsOneWidget);
    expect(find.byType(AlertDialog), findsNothing);
    expect(find.text('Delete item?'), findsOneWidget);

    await tester.tap(find.text(t('confirm')));
    await tester.pumpAndSettle();
    expect(compactResult, isTrue);

    bool? wideResult;
    await tester.pumpWidget(
      host(
        width: 900,
        child: Builder(
          builder: (context) => FilledButton(
            onPressed: () async {
              wideResult = await confirmDialog(
                context,
                title: 'Delete item?',
                message: 'This cannot be undone.',
              );
            },
            child: const Text('Open'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();

    expect(find.byType(AlertDialog), findsOneWidget);
    expect(find.byType(BottomSheet), findsNothing);

    await tester.tap(find.text(t('cancel')));
    await tester.pumpAndSettle();
    expect(wideResult, isFalse);
  });

  testWidgets('textInputDialog uses bottom sheet on phone and returns typed text', (
    tester,
  ) async {
    String? result;
    await tester.pumpWidget(
      host(
        width: 390,
        child: Builder(
          builder: (context) => FilledButton(
            onPressed: () async {
              result = await textInputDialog(
                context,
                title: 'New folder',
                label: 'Name',
              );
            },
            child: const Text('Open'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();

    expect(find.byType(BottomSheet), findsOneWidget);
    expect(find.byType(AlertDialog), findsNothing);

    await tester.enterText(find.byType(TextField), 'Work');
    await tester.tap(find.text(t('okay')));
    await tester.pumpAndSettle();
    expect(result, 'Work');
  });

  testWidgets('phraseInputDialog uses bottom sheet on phone', (tester) async {
    String? result;
    await tester.pumpWidget(
      host(
        width: 390,
        child: Builder(
          builder: (context) => FilledButton(
            onPressed: () async {
              result = await phraseInputDialog(
                context,
                title: 'Recovery phrase',
                helperText: 'Enter your 12 words.',
              );
            },
            child: const Text('Open'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();

    expect(find.byType(BottomSheet), findsOneWidget);
    expect(find.byType(AlertDialog), findsNothing);
    expect(find.byType(PhraseInputGrid), findsOneWidget);

    await tester.tap(find.text(t('cancel')));
    await tester.pumpAndSettle();
    expect(result, isNull);
  });

  testWidgets('showResponsiveDialog respects barrierDismissible=false on phone', (
    tester,
  ) async {
    await tester.pumpWidget(
      host(
        width: 390,
        child: Builder(
          builder: (context) => FilledButton(
            onPressed: () => showResponsiveDialog<void>(
              context,
              barrierDismissible: false,
              builder: (c, isSheet) => AdaptiveDialogSurface(
                isSheet: isSheet,
                showTopPaddingWhenSheet: true,
                title: const Text('Must confirm'),
                content: const Text('Important notice'),
                actions: [
                  FilledButton(
                    onPressed: () => Navigator.pop(c),
                    child: const Text('Done'),
                  ),
                ],
              ),
            ),
            child: const Text('Open'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();

    expect(find.byType(BottomSheet), findsOneWidget);
    // Tapping outside the sheet should not dismiss it.
    await tester.tapAt(const Offset(10, 10));
    await tester.pumpAndSettle();
    expect(find.text('Must confirm'), findsOneWidget);

    await tester.tap(find.text('Done'));
    await tester.pumpAndSettle();
    expect(find.text('Must confirm'), findsNothing);
  });

  testWidgets('AdaptiveDialogSurface scrolls without overflow on short phone with keyboard', (
    tester,
  ) async {
    await tester.pumpWidget(
      MediaQuery(
        data: const MediaQueryData(
          size: Size(375, 667),
          viewInsets: EdgeInsets.only(bottom: 320),
        ),
        child: MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => FilledButton(
                onPressed: () => showResponsiveDialog<void>(
                  context,
                  builder: (c, isSheet) => AdaptiveDialogSurface(
                    isSheet: isSheet,
                    title: const Text('Tall content'),
                    content: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        for (var i = 0; i < 12; i++)
                          Padding(
                            padding: const EdgeInsets.only(bottom: 12),
                            child: Text('Line $i'),
                          ),
                      ],
                    ),
                    actions: [
                      FilledButton(
                        onPressed: () => Navigator.pop(c),
                        child: const Text('Close'),
                      ),
                    ],
                  ),
                ),
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();

    expect(find.byType(BottomSheet), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('phraseInputDialog disposes controller safely after exit animation', (
    tester,
  ) async {
    final inset = ValueNotifier<double>(280);
    addTearDown(inset.dispose);
    await tester.pumpWidget(
      ValueListenableBuilder<double>(
        valueListenable: inset,
        builder: (_, bottom, child) => MediaQuery(
          data: MediaQueryData(
            size: const Size(390, 844),
            viewInsets: EdgeInsets.only(bottom: bottom),
          ),
          child: child!,
        ),
        child: MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => FilledButton(
                onPressed: () => phraseInputDialog(
                  context,
                  title: 'Recovery phrase',
                ),
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();

    // Pop and change viewInsets mid-animation (simulating keyboard retraction).
    await tester.tap(find.text(t('cancel')));
    await tester.pump(const Duration(milliseconds: 50));
    inset.value = 0;
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
  });
}
