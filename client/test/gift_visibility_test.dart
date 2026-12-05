// SPDX-License-Identifier: AGPL-3.0-only
// Gift code store rules (docs plan 2026-12-04-gift-codes §3, §7.1, §10): on iOS, Android and
// macOS there is no "Have a Code?" entry, no `/redeem` route and no redemption text, even when
// the server says gifts are available. On Windows and Linux (and the web, see the surface
// test) the entries show only when availability is true.
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:liso/app/router.dart';
import 'package:liso/features/cloud/billing.dart';
import 'package:liso/features/cloud/cloud_plan.dart';
import 'package:liso/features/cloud/cloud_screens.dart';
import 'package:liso/features/cloud/gifts.dart';
import 'package:liso/features/devices/devices_screen.dart' show devicesProvider;
import 'package:liso_sdk/liso_sdk.dart';
import 'package:material_ui/material_ui.dart';

import 'gift_test_helpers.dart';
import 'helpers.dart';

final _store = TargetPlatformVariant(const {
  TargetPlatform.iOS,
  TargetPlatform.android,
  TargetPlatform.macOS,
});
final _desktop = TargetPlatformVariant(const {
  TargetPlatform.windows,
  TargetPlatform.linux,
});

const _plans = [
  BillingPlan(id: 'm', period: PlanPeriod.monthly, price: r'$2.99'),
  BillingPlan(id: 'a', period: PlanPeriod.annual, price: r'$19.99'),
  BillingPlan(id: 'l', period: PlanPeriod.lifetime, price: r'$99.00'),
];

Future<void> _pumpCloud(WidgetTester tester, {required bool available}) =>
    pumpGift(
      tester,
      const CloudAccountScreen(),
      overrides: [
        giftAvailabilityProvider.overrideWith((ref) async => available),
        billingProvider.overrideWithValue(StaticBilling()),
        billingStatusProvider.overrideWith((ref) async => BillingStatus.none),
        cloudPlanProvider.overrideWith(
          (ref) async => CloudPlanInfo.fromJson({'plan': 'free'}),
        ),
        devicesProvider.overrideWith((ref) async => const <AccountDevice>[]),
      ],
    ).then((_) {});

Future<void> _pumpPaywall(WidgetTester tester, {required bool available}) =>
    pumpGift(
      tester,
      const PaywallScreen(),
      size: const Size(1000, 1600),
      overrides: [
        giftAvailabilityProvider.overrideWith((ref) async => available),
        billingProvider.overrideWithValue(StaticBilling(plansList: _plans)),
        cloudPlanProvider.overrideWith(
          (ref) async => CloudPlanInfo.fromJson({'plan': 'free'}),
        ),
      ],
    ).then((_) {});

Finder _redemptionText() => find.byWidgetPredicate((w) {
  final s = w is Text ? w.data ?? w.textSpan?.toPlainText() : null;
  if (s == null) return false;
  final l = s.toLowerCase();
  return l.contains('have a code') ||
      l.contains('redeem') ||
      l.contains('gift code');
}, skipOffstage: false);

Set<String> _paths(List<RouteBase> routes, [String parent = '']) {
  final out = <String>{};
  for (final r in routes) {
    if (r is GoRoute) {
      final full = r.path.startsWith('/') ? r.path : '$parent/${r.path}';
      out
        ..add(full)
        ..addAll(_paths(r.routes, full));
    } else if (r is ShellRouteBase) {
      out.addAll(_paths(r.routes, parent));
    }
  }
  return out;
}

Future<Set<String>> _routerPaths(TargetPlatform platform) async {
  debugDefaultTargetPlatformOverride = platform;
  try {
    final prefs = await testPrefs();
    final c = ProviderContainer(overrides: testOverrides(prefs: prefs));
    try {
      return _paths(c.read(routerProvider).configuration.routes);
    } finally {
      c.dispose();
    }
  } finally {
    debugDefaultTargetPlatformOverride = null;
  }
}

void main() {
  test(
    'surface: null on iOS, Android and macOS; web, Windows, Linux allowed',
    () {
      expect(giftRedeemSurface(web: true), 'web');
      for (final p in [
        TargetPlatform.iOS,
        TargetPlatform.android,
        TargetPlatform.macOS,
      ]) {
        expect(
          giftRedeemSurface(web: false, platform: p),
          isNull,
          reason: '$p',
        );
      }
      expect(
        giftRedeemSurface(web: false, platform: TargetPlatform.windows),
        'windows',
      );
      expect(
        giftRedeemSurface(web: false, platform: TargetPlatform.linux),
        'linux',
      );
    },
  );

  group('store builds (iOS, Android, macOS)', () {
    for (final p in [
      TargetPlatform.iOS,
      TargetPlatform.android,
      TargetPlatform.macOS,
    ]) {
      test('no /redeem route on $p', () async {
        final paths = await _routerPaths(p);
        expect(paths, contains('/settings/paywall'));
        expect(paths, isNot(contains(giftRedeemPath)));
        expect(paths.where((r) => r.contains('redeem')), isEmpty);
      });
    }

    testWidgets('availability says no, whatever the server answers', (
      tester,
    ) async {
      final c = ProviderContainer(
        overrides: [giftServiceProvider.overrideWithValue(FakeGiftService())],
      );
      addTearDown(c.dispose);
      expect(await c.read(giftAvailabilityProvider.future), isFalse);
    }, variant: _store);

    testWidgets('Liso Cloud page: no Have a Code? even when available', (
      tester,
    ) async {
      await _pumpCloud(tester, available: true);
      expect(find.byKey(const Key('cloud.plan_card')), findsOneWidget);
      expect(find.byKey(const Key('cloud.have_code')), findsNothing);
      expect(_redemptionText(), findsNothing);
    }, variant: _store);

    testWidgets('paywall: no Have a Code? even when available', (tester) async {
      await _pumpPaywall(tester, available: true);
      expect(
        find.byKey(const Key('paywall.restore'), skipOffstage: false),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('paywall.have_code'), skipOffstage: false),
        findsNothing,
      );
      expect(_redemptionText(), findsNothing);
    }, variant: _store);
  });

  group('web, Windows and Linux', () {
    for (final p in [TargetPlatform.windows, TargetPlatform.linux]) {
      test('/redeem route registered on $p', () async {
        expect(await _routerPaths(p), contains(giftRedeemPath));
      });
    }

    testWidgets('Liso Cloud page shows Have a Code? when available', (
      tester,
    ) async {
      await _pumpCloud(tester, available: true);
      expect(find.byKey(const Key('cloud.have_code')), findsOneWidget);
      expect(find.text('Have a Code?'), findsOneWidget);
    }, variant: _desktop);

    testWidgets('Liso Cloud page hides it when unavailable', (tester) async {
      await _pumpCloud(tester, available: false);
      expect(find.byKey(const Key('cloud.have_code')), findsNothing);
      expect(_redemptionText(), findsNothing);
    }, variant: _desktop);

    testWidgets('paywall footer shows Have a Code? when available', (
      tester,
    ) async {
      await _pumpPaywall(tester, available: true);
      expect(
        find.byKey(const Key('paywall.have_code'), skipOffstage: false),
        findsOneWidget,
      );
    }, variant: _desktop);

    testWidgets('paywall footer hides it when unavailable', (tester) async {
      await _pumpPaywall(tester, available: false);
      expect(
        find.byKey(const Key('paywall.have_code'), skipOffstage: false),
        findsNothing,
      );
    }, variant: _desktop);
  });
}
