// SPDX-License-Identifier: AGPL-3.0-only
// Desktops read a QR code by pasting first: the dialog opens without the camera, its Paste
// button fills the field from the clipboard, and Continue returns the trimmed text. The Android
// foss build scans with ZXing over `com.liso.app/foss_qr` and falls back to the paste dialog.
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:liso/core/build_flavor.dart';
import 'package:liso/features/otp/qr_scan_screen.dart';
import 'package:liso/l10n/l10n.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:shared_preferences/shared_preferences.dart';

Future<void> _pump(WidgetTester tester, void Function(String?) onResult) async {
  SharedPreferences.setMockInitialValues({});
  await tester.runAsync(() => initLocalization(quiet: true));
  await tester.runAsync(() async {
    await tester.pumpWidget(
      LisoLocalization(
        child: Builder(
          builder: (context) => MaterialApp(
            localizationsDelegates: context.l10nDelegates,
            supportedLocales: supportedLocales,
            locale: context.l10nLocale,
            home: Builder(
              builder: (c) => Scaffold(
                body: TextButton(
                  onPressed: () async => onResult(
                    await scanQrCode(
                      c,
                      title: 'Enter Pairing Code',
                      hint: 'hint',
                    ),
                  ),
                  child: const Text('open'),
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
}

void main() {
  testWidgets('desktop: paste-first dialog returns the pasted text', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async => call.method == 'Clipboard.getData'
          ? <String, dynamic>{'text': '  {"v":2,"kem":"xwing"}\n'}
          : null,
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );
    String? result = 'unset';
    await _pump(tester, (v) => result = v);

    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.text('Enter Pairing Code'), findsOneWidget);
    expect(find.byType(QrScanScreen), findsNothing);

    final submit = find.byKey(const Key('qr.submit'));
    expect(tester.widget<FilledButton>(submit).onPressed, isNull);

    await tester.tap(find.byKey(const Key('qr.paste')));
    await tester.pumpAndSettle();
    expect(tester.widget<FilledButton>(submit).onPressed, isNotNull);

    await tester.tap(submit);
    await tester.pumpAndSettle();
    expect(result, '{"v":2,"kem":"xwing"}');
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('desktop: cancel returns null', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    String? result = 'unset';
    await _pump(tester, (v) => result = v);
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    await tester.tap(find.text(t('cancel')));
    await tester.pumpAndSettle();
    expect(result, isNull);
    debugDefaultTargetPlatformOverride = null;
  });

  group('android foss', () {
    const channel = MethodChannel('com.liso.app/foss_qr');

    void useFoss(
      WidgetTester tester,
      Future<Object?> Function(MethodCall) handler,
    ) {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      flavorOverride = 'foss';
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        channel,
        handler,
      );
      addTearDown(() {
        debugDefaultTargetPlatformOverride = null;
        flavorOverride = null;
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          channel,
          null,
        );
      });
    }

    testWidgets('returns the ZXing result without opening mobile_scanner', (
      tester,
    ) async {
      final calls = <MethodCall>[];
      useFoss(tester, (call) async {
        calls.add(call);
        return '  otpauth://totp/x?secret=ABC  ';
      });
      String? result = 'unset';
      await _pump(tester, (v) => result = v);
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(calls.single.method, 'scan');
      expect((calls.single.arguments as Map)['prompt'], 'Enter Pairing Code');
      expect(find.byType(QrScanScreen), findsNothing);
      expect(result, 'otpauth://totp/x?secret=ABC');
      debugDefaultTargetPlatformOverride = null;
    });

    testWidgets('backing out of the camera opens the paste dialog', (
      tester,
    ) async {
      useFoss(tester, (call) async => null);
      String? result = 'unset';
      await _pump(tester, (v) => result = v);
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('qr.text')), findsOneWidget);
      expect(find.byKey(const Key('qr.use_camera')), findsNothing);
      await tester.enterText(find.byKey(const Key('qr.text')), 'code-123');
      await tester.pump();
      await tester.tap(find.byKey(const Key('qr.submit')));
      await tester.pumpAndSettle();
      expect(result, 'code-123');
      debugDefaultTargetPlatformOverride = null;
    });

    testWidgets('a camera error also falls back to pasting', (tester) async {
      useFoss(
        tester,
        (call) async => throw PlatformException(code: 'no_activity'),
      );
      String? result = 'unset';
      await _pump(tester, (v) => result = v);
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      await tester.tap(find.text(t('cancel')));
      await tester.pumpAndSettle();
      expect(result, isNull);
      debugDefaultTargetPlatformOverride = null;
    });

    test('isFossAndroid needs both Android and the foss flavor', () {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() {
        debugDefaultTargetPlatformOverride = null;
        flavorOverride = null;
      });
      flavorOverride = 'play';
      expect(isFossAndroid, isFalse);
      flavorOverride = 'foss';
      expect(isFossAndroid, isTrue);
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      expect(isFossAndroid, isFalse);
    });
  });

  group('extractQrBarcodeValue', () {
    test('skips empty barcodes and falls back between rawValue and displayValue', () {
      const empty = BarcodeCapture(
        barcodes: [Barcode(rawValue: '   ', displayValue: '')],
      );
      expect(extractQrBarcodeValue(empty), isNull);

      const displayOnly = BarcodeCapture(
        barcodes: [
          Barcode(
            rawValue: null,
            displayValue: 'otpauth://totp/Liso:me?secret=JBSWY3DPEHPK3PXP',
          ),
        ],
      );
      expect(
        extractQrBarcodeValue(displayOnly),
        'otpauth://totp/Liso:me?secret=JBSWY3DPEHPK3PXP',
      );

      const both = BarcodeCapture(
        barcodes: [
          Barcode(
            rawValue: 'raw-latin1',
            displayValue: 'utf8-decoded',
          ),
        ],
      );
      expect(extractQrBarcodeValue(both, preferDisplayValue: false), 'raw-latin1');
      expect(extractQrBarcodeValue(both, preferDisplayValue: true), 'utf8-decoded');
    });
  });
}
