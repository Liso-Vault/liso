// SPDX-License-Identifier: AGPL-3.0-only
// The new device's pairing code field on a phone: digits only, submits itself at the sixth
// digit, takes a pasted code, keeps Confirm above the number pad (which has no return key) and
// closes the pad on a tap outside. Also the PIN dialog, the other number pad with a button.
import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:liso/features/onboarding/pair_screen.dart';
import 'package:liso/l10n/l10n.dart';
import 'package:liso/state/providers.dart';
import 'package:liso/ui/pin_entry.dart';
import 'package:liso/ui/widgets.dart';
import 'package:liso_sdk/liso_sdk.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// The new device's session, driven by the test in place of the approver and the server.
class _FakeSession implements PairingNewDeviceSession {
  final _changes = StreamController<PairingStatus>.broadcast();
  PairingStatus _status = PairingStatus.waitingForApprover;
  final submitted = <String>[];
  Completer<bool>? _verdict;

  @override
  int attemptsLeft = 5;

  @override
  String get qrText => 'liso-pairing-test';

  @override
  PairingStatus get status => _status;

  @override
  Stream<PairingStatus> get statusChanges => _changes.stream;

  @override
  Future<void> get done => Completer<void>().future;

  @override
  Future<bool> submitCode(String code) {
    submitted.add(code);
    return (_verdict = Completer<bool>()).future;
  }

  @override
  Future<void> cancel() async {}

  void emit(PairingStatus s) {
    _status = s;
    _changes.add(s);
  }

  /// The approver's verdict on the last code.
  void answer({required bool ok}) {
    if (!ok) attemptsLeft--;
    emit(ok ? PairingStatus.verified : PairingStatus.codeRejected);
    _verdict!.complete(ok);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeLiso implements Liso {
  _FakeLiso(this.pairing);
  final _FakeSession pairing;

  @override
  Future<PairingNewDeviceSession> startPairing() async => pairing;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeLisoController extends LisoController {
  _FakeLisoController(this.liso);
  final Liso liso;

  @override
  Future<Liso> build() async => liso;
}

/// iPhone SE (1st gen) and iPhone SE (2nd/3rd gen), in points.
const _phones = [Size(320, 568), Size(375, 667)];

/// The number pad plus its suggestion bar (a one-time-code field shows one), in points.
const _keyboard = 260.0;

void _usePhone(WidgetTester tester, Size size) {
  tester.view
    ..devicePixelRatio = 2
    ..physicalSize = size * 2
    ..padding = const FakeViewPadding(top: 40); // the 20pt status bar
  addTearDown(tester.view.reset);
}

void _showKeyboard(WidgetTester tester) => tester.view.viewInsets =
    FakeViewPadding(bottom: _keyboard * tester.view.devicePixelRatio);

Future<void> _pumpApp(
  WidgetTester tester,
  GoRouter router, {
  List<Override> overrides = const [],
}) async {
  SharedPreferences.setMockInitialValues({});
  await tester.runAsync(() => initLocalization(quiet: true));
  final container = ProviderContainer(overrides: overrides);
  addTearDown(container.dispose);
  if (overrides.isNotEmpty) {
    await tester.runAsync(() => container.read(lisoProvider.future));
  }
  addTearDown(router.dispose);
  await tester.runAsync(() async {
    await tester.pumpWidget(
      LisoLocalization(
        child: UncontrolledProviderScope(
          container: container,
          child: Builder(
            builder: (context) => MaterialApp.router(
              routerConfig: router,
              localizationsDelegates: context.l10nDelegates,
              supportedLocales: supportedLocales,
              locale: context.l10nLocale,
            ),
          ),
        ),
      ),
    );
    // en.json loads on real async work.
    for (var i = 0; i < 20; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
      await tester.pump();
    }
  });
  await tester.pumpAndSettle();
}

/// The pairing screen with the approver already connected, so the code field shows.
Future<_FakeSession> _pumpPairScreen(WidgetTester tester) async {
  final session = _FakeSession();
  await _pumpApp(
    tester,
    GoRouter(
      routes: [
        GoRoute(path: '/', builder: (_, _) => const PairNewDeviceScreen()),
      ],
    ),
    overrides: [
      lisoProvider.overrideWith(() => _FakeLisoController(_FakeLiso(session))),
    ],
  );
  expect(find.byKey(const Key('pair.code')), findsNothing);
  session.emit(PairingStatus.approverJoined);
  await tester.pumpAndSettle();
  expect(find.byKey(const Key('pair.code')), findsOneWidget);
  // It focuses itself, so it scrolls into view with the number pad up.
  expect(tester.testTextInput.isVisible, isTrue);
  return session;
}

final _field = find.byKey(const Key('pair.code'));
final _confirm = find.byKey(const Key('pair.confirm'));

String _codeText(WidgetTester tester) =>
    tester.widget<TextField>(_field).controller!.text;

bool _confirmEnabled(WidgetTester tester) => tester
    .widget<FilledButton>(
      find.descendant(of: _confirm, matching: find.byType(FilledButton)),
    )
    .enabled;

bool _confirmBusy() => find
    .descendant(of: _confirm, matching: find.byType(CircularProgressIndicator))
    .evaluate()
    .isNotEmpty;

/// Fully on screen and above the keyboard.
void _expectAboveKeyboard(WidgetTester tester, Finder f, String what) {
  final r = tester.getRect(f);
  final screen = tester.view.physicalSize / tester.view.devicePixelRatio;
  final keyboardTop = screen.height - _keyboard;
  expect(r.top, greaterThanOrEqualTo(0), reason: '$what top');
  expect(r.left, greaterThanOrEqualTo(0), reason: '$what left');
  expect(r.right, lessThanOrEqualTo(screen.width), reason: '$what right');
  expect(
    r.bottom,
    lessThanOrEqualTo(keyboardTop),
    reason: '$what bottom ${r.bottom} vs keyboard top $keyboardTop',
  );
}

void main() {
  group('pairing code field (new device)', () {
    testWidgets('submits itself once, at the sixth digit', (tester) async {
      _usePhone(tester, _phones.last);
      final session = await _pumpPairScreen(tester);

      final field = tester.widget<TextField>(_field);
      expect(field.keyboardType, TextInputType.number);
      expect(field.autofillHints, [AutofillHints.oneTimeCode]);

      // Typed one digit at a time, as on the number pad.
      for (final partial in ['1', '12', '123', '1234', '12345']) {
        await tester.enterText(_field, partial);
        await tester.pump();
        expect(session.submitted, isEmpty, reason: partial);
        expect(_confirmEnabled(tester), isFalse, reason: partial);
      }
      await tester.enterText(_field, '123456');
      await tester.pump();
      expect(session.submitted, ['123456']);
      // Busy while the approver checks it; no second proof from Confirm or Done.
      expect(_confirmBusy(), isTrue);
      expect(_confirmEnabled(tester), isFalse);
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pump();
      expect(session.submitted, ['123456']);

      session.answer(ok: true);
      await tester.pumpAndSettle();
      expect(_field, findsNothing);
      expect(_confirm, findsNothing);
    });

    testWidgets('digits only, at most six', (tester) async {
      _usePhone(tester, _phones.last);
      final session = await _pumpPairScreen(tester);

      await tester.enterText(_field, '12a-3');
      await tester.pump();
      expect(_codeText(tester), '123');
      expect(session.submitted, isEmpty);

      await tester.enterText(_field, '12345678');
      await tester.pump();
      expect(_codeText(tester), '123456');
      expect(session.submitted, ['123456']);
    });

    testWidgets('a pasted code is cleaned up and submitted', (tester) async {
      _usePhone(tester, _phones.last);
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async => switch (call.method) {
          'Clipboard.getData' => {'text': 'Code: 482 913\n'},
          'Clipboard.hasStrings' => {'value': true},
          _ => null,
        },
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );
      final session = await _pumpPairScreen(tester);

      await tester.pump();
      await tester
          .state<EditableTextState>(
            find.descendant(of: _field, matching: find.byType(EditableText)),
          )
          .pasteText(SelectionChangedCause.toolbar);
      // Not pumpAndSettle: Confirm spins while the approver checks the code.
      await tester.pump();
      await tester.pump();
      expect(_codeText(tester), '482913');
      expect(session.submitted, ['482913']);
    });

    testWidgets('a wrong code clears the field for the next try', (
      tester,
    ) async {
      _usePhone(tester, _phones.last);
      final session = await _pumpPairScreen(tester);

      await tester.enterText(_field, '111111');
      await tester.pump();
      session.answer(ok: false);
      await tester.pumpAndSettle();
      expect(_codeText(tester), isEmpty);
      expect(find.text('Wrong code. 4 attempts left.'), findsOneWidget);
      expect(tester.testTextInput.isVisible, isTrue);
      expect(_confirmEnabled(tester), isFalse);

      await tester.enterText(_field, '222222');
      await tester.pump();
      expect(session.submitted, ['111111', '222222']);
    });

    for (final phone in _phones) {
      testWidgets('field and Confirm stay above the number pad on '
          '${phone.width.toInt()}x${phone.height.toInt()}', (tester) async {
        _usePhone(tester, phone);
        await _pumpPairScreen(tester);

        await tester.pump();
        _showKeyboard(tester);
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull); // no overflow
        _expectAboveKeyboard(tester, _field, 'code field');
        _expectAboveKeyboard(tester, _confirm, 'Confirm');

        // Still there with digits typed.
        await tester.enterText(_field, '12345');
        await tester.pumpAndSettle();
        _expectAboveKeyboard(tester, _confirm, 'Confirm');
      });
    }

    testWidgets('a tap outside closes the number pad', (tester) async {
      _usePhone(tester, _phones.first);
      await _pumpPairScreen(tester);

      await tester.pump();
      _showKeyboard(tester);
      await tester.pumpAndSettle();
      expect(tester.testTextInput.isVisible, isTrue);

      await tester.tap(
        find.text('Enter the 6-digit code shown on your other device'),
      );
      await tester.pump();
      expect(tester.testTextInput.isVisible, isFalse);
    });
  });

  group('PIN dialog', () {
    Future<Future<String?>> open(
      WidgetTester tester, {
      Future<PinCheck> Function(String)? verify,
    }) async {
      late BuildContext ctx;
      await _pumpApp(
        tester,
        GoRouter(
          routes: [
            GoRoute(
              path: '/',
              builder: (_, _) => Scaffold(
                body: Builder(
                  builder: (context) {
                    ctx = context;
                    return const SizedBox.expand();
                  },
                ),
              ),
            ),
          ],
        ),
      );
      final result = pinInputDialog(
        ctx,
        title: 'Enter your PIN',
        alternativeLabel: 'Use Master Password',
        verify: verify,
      );
      await tester.pumpAndSettle();
      return result;
    }

    Future<void> type(WidgetTester tester, String pin) async {
      for (final d in pin.split('')) {
        await tester.tap(find.byKey(Key('pin.key.$d')));
        await tester.pump();
      }
      await tester.tap(find.byKey(const Key('pin.submit')));
      await tester.pumpAndSettle();
    }

    for (final phone in _phones) {
      testWidgets(
        'whole keypad fits on ${phone.width.toInt()}x${phone.height.toInt()} '
        'without the system keyboard',
        (tester) async {
          _usePhone(tester, phone);
          final result = await open(tester);
          expect(tester.takeException(), isNull); // no overflow
          expect(tester.testTextInput.isVisible, isFalse);
          final screen =
              tester.view.physicalSize / tester.view.devicePixelRatio;
          for (final k in [
            'pin.key.1',
            'pin.key.0',
            'pin.submit',
            'pin.dialog.alternative',
            'pin.dialog.cancel',
          ]) {
            final r = tester.getRect(find.byKey(Key(k)));
            expect(r.top, greaterThanOrEqualTo(0), reason: k);
            expect(r.bottom, lessThanOrEqualTo(screen.height), reason: k);
          }
          await type(tester, '258046');
          expect(await result, '258046');
        },
      );
    }

    testWidgets(
      'a wrong PIN shakes and stays open; then the right one closes',
      (tester) async {
        _usePhone(tester, _phones.last);
        var tries = 0;
        final result = await open(
          tester,
          verify: (pin) async {
            tries++;
            return pin == '482915'
                ? const PinCheck.accept()
                : const PinCheck.retry('Wrong PIN. 4 attempts left.');
          },
        );
        await type(tester, '111222');
        expect(find.text('Wrong PIN. 4 attempts left.'), findsOneWidget);
        expect(find.byKey(const Key('pin.dialog.pad')), findsOneWidget);
        await type(tester, '482915');
        expect(tries, 2);
        expect(await result, '482915');
        expect(find.byKey(const Key('pin.dialog.pad')), findsNothing);
      },
    );

    testWidgets('"Use Master Password" returns an empty string', (
      tester,
    ) async {
      _usePhone(tester, _phones.last);
      final result = await open(tester);
      await tester.tap(find.byKey(const Key('pin.dialog.alternative')));
      await tester.pumpAndSettle();
      expect(await result, '');
    });
  });

  group('PIN setup', () {
    Future<Future<String?>> open(WidgetTester tester) async {
      late BuildContext ctx;
      await _pumpApp(
        tester,
        GoRouter(
          routes: [
            GoRoute(
              path: '/',
              builder: (_, _) => Scaffold(
                body: Builder(
                  builder: (context) {
                    ctx = context;
                    return const SizedBox.expand();
                  },
                ),
              ),
            ),
          ],
        ),
      );
      final result = pinSetupDialog(ctx);
      await tester.pumpAndSettle();
      return result;
    }

    Future<void> type(WidgetTester tester, String pin) async {
      for (final d in pin.split('')) {
        await tester.tap(find.byKey(Key('pin.key.$d')));
        await tester.pump();
      }
      await tester.tap(find.byKey(const Key('pin.submit')));
      await tester.pumpAndSettle();
    }

    testWidgets('rejects a weak PIN and a mismatch in place, then returns it', (
      tester,
    ) async {
      _usePhone(tester, _phones.first);
      final result = await open(tester);
      expect(tester.takeException(), isNull);
      expect(find.text(t('new_pin')), findsOneWidget);

      await type(tester, '123456');
      expect(find.text(t('pin_too_simple')), findsOneWidget);
      expect(find.text(t('new_pin')), findsOneWidget);

      await type(tester, '482915');
      expect(find.text(t('confirm_pin')), findsOneWidget);
      await type(tester, '482916');
      expect(find.text(t('pins_do_not_match')), findsOneWidget);
      expect(find.text(t('new_pin')), findsOneWidget);

      await type(tester, '482915');
      await type(tester, '482915');
      expect(await result, '482915');
    });
  });

  test('number and phone pads count as having no return key', () {
    expect(keyboardHasNoReturnKey(TextInputType.number), isTrue);
    expect(keyboardHasNoReturnKey(TextInputType.phone), isTrue);
    expect(keyboardHasNoReturnKey(TextInputType.text), isFalse);
    expect(keyboardHasNoReturnKey(TextInputType.visiblePassword), isFalse);
    // Signed numbers open the numbers-and-punctuation keyboard, which has one.
    expect(
      keyboardHasNoReturnKey(
        const TextInputType.numberWithOptions(signed: true, decimal: true),
      ),
      isFalse,
    );
    expect(keyboardHasNoReturnKey(null), isFalse);
  });
}
