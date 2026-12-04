// SPDX-License-Identifier: AGPL-3.0-only
// Post-quantum UI: pairing v2 codes (and a clear message for old v1 codes), the 24-word
// recovery grid on a phone and a wide screen, Safety Number v2 layout, the 24-word Emergency
// Kit and the read-only "Post-quantum protection" row in Security.
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:liso/app/router.dart';
import 'package:liso/core/emergency_kit.dart';
import 'package:liso/features/devices/devices_screen.dart';
import 'package:liso/features/onboarding/create_account_screens.dart';
import 'package:liso/l10n/l10n.dart';
import 'package:liso/ui/safety_number.dart';
import 'package:liso_contracts/liso_contracts.dart';
import 'package:liso_sdk/liso_sdk.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers.dart';
import 'widget_helpers.dart';

const _words24 = [
  'abandon', 'ability', 'able', 'about', 'above', 'absent', //
  'absorb', 'abstract', 'absurd', 'abuse', 'access', 'accident',
  'account', 'accuse', 'achieve', 'acid', 'acoustic', 'acquire',
  'across', 'act', 'action', 'actor', 'actress', 'actual',
];

/// 32 zero bytes, base64url without padding.
final _zero32 = base64Url.encode(List.filled(32, 0)).replaceAll('=', '');

/// Loads en.json so t() returns English.
Future<void> _pumpLocalized(WidgetTester tester, Widget child) async {
  SharedPreferences.setMockInitialValues({});
  await tester.runAsync(() => initLocalization(quiet: true));
  await tester.runAsync(() async {
    await tester.pumpWidget(
      LisoLocalization(
        child: ProviderScope(
          child: Builder(
            builder: (context) => MaterialApp(
              localizationsDelegates: context.l10nDelegates,
              supportedLocales: supportedLocales,
              locale: context.l10nLocale,
              home: Scaffold(body: child),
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
}

void main() {
  group('pairing v2 codes', () {
    String v2Code() => encodePairingQr(
      PairingQr(
        pairingId: 'p1',
        kem: KemAlgorithm.xwing,
        ephPubHash: _zero32,
        serverUrl: 'https://sync.example',
      ),
    );

    test('a v2 code decodes', () {
      final qr = decodePairingQr(v2Code());
      expect(qr.kem, KemAlgorithm.xwing);
      expect(jsonDecode(v2Code()), containsPair('v', 2));
    });

    testWidgets('an old v1 code gets the update message', (tester) async {
      await _pumpLocalized(tester, const SizedBox());
      final v1 = jsonEncode({
        'v': 1,
        'pairing_id': 'p1',
        'eph_pub': _zero32,
        'server_url': 'https://sync.example',
      });
      expect(() => decodePairingQr(v1), throwsA(isA<LisoSdkException>()));
      expect(pairingQrErrorText(v1), t('pairing_qr_outdated'));
      expect(pairingQrErrorText(v1), contains('older version'));
      expect(pairingQrErrorText('otpauth://totp/x'), t('invalid_pairing_qr'));
      expect(pairingQrErrorText('{"foo":1}'), t('invalid_pairing_qr'));
    });
  });

  group('24-word recovery grid', () {
    test('columns by width', () {
      expect(phraseGridColumns(240), 2);
      expect(phraseGridColumns(312), 3); // 360 px phone minus page padding
      expect(phraseGridColumns(432), 3); // rotate-phrase dialog
      expect(phraseGridColumns(560), 4);
    });

    for (final (width, rows) in [(312.0, 8), (600.0, 6)]) {
      testWidgets('24 words fit in $rows rows at ${width.toInt()} px', (
        tester,
      ) async {
        tester.view
          ..physicalSize = const Size(900, 1200)
          ..devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        await _pumpLocalized(
          tester,
          SingleChildScrollView(
            child: Center(
              child: SizedBox(
                width: width,
                child: const PhraseGrid(words: _words24),
              ),
            ),
          ),
        );
        expect(tester.takeException(), isNull);
        final tops = {
          for (var i = 0; i < 24; i++)
            tester.getTopLeft(find.byKey(Key('phrase.word.$i'))).dy,
        };
        expect(tops.length, rows);
        for (final w in _words24) {
          expect(find.text(w), findsOneWidget);
        }
      });
    }
  });

  testWidgets('Safety Number v2 shows as two lines of four groups', (
    tester,
  ) async {
    const n = '12345 67890 11111 22222 33333 44444 55555 66666';
    expect(n.length, 47);
    expect(
      formatSafetyNumber(n),
      '12345 67890 11111 22222\n33333 44444 55555 66666',
    );
    expect(formatSafetyNumber('odd'), 'odd');
    await _pumpLocalized(tester, const SafetyNumberText(n));
    expect(find.textContaining('33333 44444'), findsOneWidget);
  });

  testWidgets('Emergency Kit PDF holds a 24-word phrase on one page', (
    tester,
  ) async {
    await _pumpLocalized(tester, const SizedBox());
    final bytes = await tester.runAsync(
      () => buildEmergencyKit(
        phrase: _words24.join(' '),
        lisoId: 'ABCD-EFGH-IJKL-MNOP',
        server: 'https://sync.example',
        createdAt: DateTime(2026, 12, 4),
      ),
    );
    expect(bytes, isNotNull);
    expect(utf8.decode(bytes!.sublist(0, 5), allowMalformed: true), '%PDF-');
  });

  testWidgets('Security shows the read-only post-quantum row', (tester) async {
    final store = MemoryLocalStore();
    final keys = InMemorySecureKeyStore();
    await tester.runAsync(() async {
      final l = await openTestLiso(store: store, keyStore: keys);
      await l.createAccount(password: testPassword);
      await l.close();
    });
    final c = await pumpLisoApp(
      tester,
      testOverrides(
        prefs: await testPrefs({'auto_lock_seconds': 0}),
        store: store,
        keyStore: keys,
      ),
    );
    await enterKey(tester, 'unlock.password', testPassword);
    await tapKey(tester, 'unlock.submit');
    await settle(tester, rounds: 15);
    c.read(routerProvider).go('/settings/security');
    await settle(tester, rounds: 6);
    final row = find.byKey(const Key('security.post_quantum'));
    await tester.scrollUntilVisible(
      row,
      200,
      scrollable: find.byType(Scrollable).last,
    );
    await tester.pump();
    expect(row, findsOneWidget);
    expect(find.text(t('post_quantum_protection')), findsOneWidget);
    expect(find.textContaining('ML-KEM-768 + X25519'), findsOneWidget);
    expect(find.textContaining('ML-DSA-65'), findsOneWidget);
    expect(
      find.descendant(of: row, matching: find.text(t('post_quantum_on'))),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });
}
