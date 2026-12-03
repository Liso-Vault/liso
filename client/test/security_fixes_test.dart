// SPDX-License-Identifier: AGPL-3.0-only
// Web checkout billing (release blocker: no MockBilling in official desktop/web builds) and the
// clipboard auto-clear on resume and lock (L3).
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:liso/app/config.dart';
import 'package:liso/core/secure_platform.dart';
import 'package:liso/features/cloud/billing.dart';
import 'package:liso_sdk/liso_sdk.dart';

http.Response _json(int status, Object body) => http.Response(
  jsonEncode(body),
  status,
  headers: {'content-type': 'application/json'},
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('WebCheckoutBilling', () {
    test(
      'opens the server checkout link in the browser and polls entitlements',
      () async {
        var entitlementCalls = 0;
        final seen = <String>[];
        final api = ApiClient(
          serverUrl: Uri.parse('https://api.liso.test'),
          httpClient: MockClient((r) async {
            seen.add('${r.method} ${r.url.path}');
            expect(r.headers['Authorization'], 'Bearer tok');
            if (r.url.path == WebCheckoutBilling.checkoutPath) {
              expect(jsonDecode(r.body), {'plan': 'pro_annual'});
              return _json(201, {
                'session_id': 'cks_1',
                'checkout_url': 'https://checkout.test/cks_1',
              });
            }
            if (r.url.path == WebCheckoutBilling.entitlementsPath) {
              entitlementCalls++;
              return entitlementCalls < 3
                  ? _json(200, {
                      'plan': 'none',
                      'source': null,
                      'expires_at': null,
                    })
                  : _json(200, {
                      'plan': 'pro',
                      'source': 'dodo',
                      'expires_at': DateTime.now()
                          .add(const Duration(days: 365))
                          .millisecondsSinceEpoch,
                    });
            }
            return _json(404, {
              'error': {'code': 'not_found', 'message': 'x'},
            });
          }),
          tokenProvider: ({bool forceRefresh = false}) async => 'tok',
        );
        final opened = <Uri>[];
        final billing = WebCheckoutBilling(
          api: api,
          openUrl: (u) async {
            opened.add(u);
            return true;
          },
          pollInterval: Duration.zero,
        );
        expect(billing.isMock, isFalse);
        final plans = await billing.plans();
        final annual = plans.firstWhere((p) => p.period == PlanPeriod.annual);
        final s = await billing.purchase(annual);
        expect(opened, [Uri.parse('https://checkout.test/cks_1')]);
        expect(s.active, isTrue);
        expect(s.period, PlanPeriod.annual);
        expect(seen.first, 'POST ${WebCheckoutBilling.checkoutPath}');
        expect(entitlementCalls, 3);
      },
    );

    test('refuses a non-https checkout link', () async {
      final api = ApiClient(
        serverUrl: Uri.parse('https://api.liso.test'),
        httpClient: MockClient(
          (r) async => _json(201, {
            'session_id': 'x',
            'checkout_url': 'javascript:alert(1)',
          }),
        ),
        tokenProvider: ({bool forceRefresh = false}) async => 'tok',
      );
      final billing = WebCheckoutBilling(
        api: api,
        openUrl: (_) async => fail('must not open'),
      );
      await expectLater(
        billing.purchase(
          const BillingPlan(
            id: 'lifetime',
            period: PlanPeriod.lifetime,
            price: '',
          ),
        ),
        throwsA(isA<LisoSdkException>()),
      );
    });

    test('simulated billing needs a debug build and an explicit flag', () {
      const off = AppConfig(
        apiUrl: '',
        officialBuild: true,
        revenueCatApple: '',
        revenueCatAndroid: '',
        legacyHiveBox: '',
        legacyHiveKey: '',
      );
      expect(off.mockBilling, isFalse);
      const on = AppConfig(
        apiUrl: '',
        officialBuild: true,
        revenueCatApple: '',
        revenueCatAndroid: '',
        legacyHiveBox: '',
        legacyHiveKey: '',
        mockBillingFlag: true,
      );
      expect(on.mockBilling, isTrue); // tests run in debug mode
    });
  });

  group('SecureClipboard (Flutter fallback path)', () {
    String? clip;
    late DateTime now;

    setUp(() {
      clip = null;
      now = DateTime(2026, 1, 1, 12);
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      // No native helper: exercise the read-back fallback used on Windows, Linux and the web.
      messenger.setMockMethodCallHandler(
        const MethodChannel('com.liso.app/secure'),
        null,
      );
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        switch (call.method) {
          case 'Clipboard.setData':
            clip = (call.arguments as Map)['text'] as String?;
            return null;
          case 'Clipboard.getData':
            return {'text': clip};
        }
        return null;
      });
    });

    test('clears on resume once the deadline passed while suspended', () async {
      final c = SecureClipboard(seconds: 30, now: () => now);
      await c.copy('s3cret');
      expect(clip, 's3cret');
      await c.onResume();
      expect(clip, 's3cret'); // deadline not reached
      now = now.add(const Duration(seconds: 31));
      await c.onResume();
      expect(clip, '');
      c.dispose();
    });

    test('clears on lock only if the clipboard still holds the copy', () async {
      final c = SecureClipboard(seconds: 30, now: () => now);
      await c.copy('s3cret');
      clip = 'something the user copied later';
      await c.onLock();
      expect(clip, 'something the user copied later');
      await c.copy('again');
      await c.onLock();
      expect(clip, '');
      c.dispose();
    });
  });
}
