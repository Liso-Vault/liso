// SPDX-License-Identifier: AGPL-3.0-only
// Gift codes (docs plan 2026-12-04-gift-codes §7, §10): normalization, the redeem flow against
// a fake API (preview text, confirm, success, each error, Families), the gift on the plan
// card, the ending banner, the paywall's covered plan, and a `/redeem?code=` held in memory
// through unlock and create-account.
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:liso/app/router.dart' show giftRedirect;
import 'package:liso/core/prefs.dart';
import 'package:liso/features/cloud/billing.dart';
import 'package:liso/features/cloud/cloud_plan.dart';
import 'package:liso/features/cloud/cloud_screens.dart';
import 'package:liso/features/cloud/gifts.dart';
import 'package:liso/features/cloud/redeem_screen.dart';
import 'package:liso/features/cloud/trial_banner.dart';
import 'package:liso/ui/humane_time.dart';
import 'package:liso/features/devices/devices_screen.dart' show devicesProvider;
import 'package:liso/state/providers.dart' show prefsProvider;
import 'package:liso_sdk/liso_sdk.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'gift_test_helpers.dart';
import 'helpers.dart';

final _windows = TargetPlatformVariant.only(TargetPlatform.windows);

int _ms(DateTime d) => d.millisecondsSinceEpoch;

CloudPlanInfo _gift(String plan, DateTime? until) => CloudPlanInfo.fromJson({
  'plan': plan,
  'premium': true,
  'source': 'admin',
  'gift': true,
  'expires_at': until == null ? null : _ms(until),
});

LisoApiException _err(
  int status,
  String code, [
  String? reason,
  Map<String, Object?>? more,
]) => LisoApiException(
  status: status,
  code: null,
  wireCode: code,
  message: code,
  details: reason == null ? null : {'reason': reason, ...?more},
);

// Gift end dates always show the year (they can be a year out).
String _date(WidgetTester tester, Type screen, DateTime d) => dateWithYear(d);

Future<ProviderContainer> _pumpRedeem(
  WidgetTester tester,
  FakeGiftService service, {
  String? initialCode,
  void Function()? onPlanBuild,
  void Function()? onStatusBuild,
}) => pumpGift(
  tester,
  RedeemScreen(initialCode: initialCode, debounce: Duration.zero),
  overrides: [
    giftAvailabilityProvider.overrideWith((ref) async => true),
    giftServiceProvider.overrideWithValue(service),
    billingProvider.overrideWithValue(StaticBilling()),
    billingStatusProvider.overrideWith((ref) async {
      onStatusBuild?.call();
      return BillingStatus.none;
    }),
    cloudPlanProvider.overrideWith((ref) async {
      onPlanBuild?.call();
      return null;
    }),
  ],
);

Future<void> _type(WidgetTester tester, String text) async {
  await tester.enterText(find.byKey(const Key('gift.code')), text);
  await settleGift(tester);
}

Future<void> _tapRedeem(WidgetTester tester) async {
  final f = find.byKey(const Key('gift.redeem'));
  await tester.ensureVisible(f);
  await tester.tap(f);
  await settleGift(tester);
}

void main() {
  group('normalization (Appendix A vectors)', () {
    const want = '7KQ2M9XW4T';
    for (final input in [
      'LISO-7KQ2M-9XW4T',
      'liso-7kq2m-9xw4t',
      ' 7KQ2M9XW4T ',
      '7kq2m 9xw4t',
      '7KQ2M-9XW4T',
      'LISO 7KQ2M 9XW4T',
      'LIS0-7KQ2M-9XW4T',
      'https://lisovault.com/g/LISO-7KQ2M-9XW4T',
      'lisovault.com/g/7KQ2M-9XW4T',
      'https://lisovault.com/g/LISO-7KQ2M-9XW4T/',
      'https://app.lisovault.com/redeem?code=LISO-7KQ2M-9XW4T',
      'app.lisovault.com/redeem?code=liso-7kq2m-9xw4t',
    ]) {
      test('"$input" → $want', () => expect(normalizeGiftCode(input), want));
    }

    test('look-alikes map O→0, I→1, L→1, U→V', () {
      expect(normalizeGiftCode('LISO-OIL0U-ABCDE'), '0110VABCDE');
      expect(normalizeGiftCode('oiluo abcde'), '011V0ABCDE');
    });

    for (final bad in [
      '',
      'LISO',
      '7KQ2M9XW4', // 9
      '7KQ2M9XW4TT', // 11
      'ABCD7KQ2M9XW4T', // 14 without LISO
      'LISO-7KQ2M-9XW4T-X',
      'https://lisovault.com/g/',
    ]) {
      test('"$bad" → null', () => expect(normalizeGiftCode(bad), isNull));
    }

    test('format and calendar months', () {
      expect(formatGiftCode('7KQ2M9XW4T'), 'LISO-7KQ2M-9XW4T');
      // 31 January + 1 month rolls over to early March, like setUTCMonth.
      expect(
        addCalendarMonths(DateTime.utc(2027, 1, 31, 12), 1).toUtc(),
        DateTime.utc(2027, 3, 3, 12),
      );
      expect(
        addCalendarMonths(DateTime.utc(2026, 12, 4), 3).toUtc(),
        DateTime.utc(2027, 3, 4),
      );
    });

    test(
      'surfaces: the open source Android APK, never the Google Play app',
      () {
        expect(
          giftRedeemSurface(
            web: false,
            platform: TargetPlatform.android,
            foss: true,
          ),
          'android-foss',
        );
        expect(
          giftRedeemSurface(
            web: false,
            platform: TargetPlatform.android,
            foss: false,
          ),
          isNull,
        );
      },
    );

    test('surfaces: web, Windows and Linux only', () {
      expect(giftRedeemSurface(web: true), 'web');
      expect(
        giftRedeemSurface(web: false, platform: TargetPlatform.windows),
        'windows',
      );
      expect(
        giftRedeemSurface(web: false, platform: TargetPlatform.linux),
        'linux',
      );
      for (final p in [
        TargetPlatform.iOS,
        TargetPlatform.android,
        TargetPlatform.macOS,
        TargetPlatform.fuchsia,
      ]) {
        expect(
          giftRedeemSurface(web: false, platform: p),
          isNull,
          reason: '$p',
        );
      }
    });
  });

  group('redeem flow', () {
    for (final (plan, months, preview, button) in [
      ('pro', 3, '3 months of Liso Premium', 'Redeem 3 Months of Premium'),
      ('pro', 1, '1 month of Liso Premium', 'Redeem 1 Month of Premium'),
      ('pro', 12, '1 year of Liso Premium', 'Redeem 1 Year of Premium'),
      (
        'families',
        12,
        '1 year of Liso Families (you and 5 others)',
        'Redeem 1 Year of Liso Families',
      ),
      (
        'families',
        6,
        '6 months of Liso Families (you and 5 others)',
        'Redeem 6 Months of Liso Families',
      ),
      ('lifetime', null, 'Liso Lifetime', 'Redeem Liso Lifetime'),
    ]) {
      testWidgets('preview: $plan ${months ?? ''}', (tester) async {
        final service = FakeGiftService(
          previewResult: GiftPreview(valid: true, plan: plan, months: months),
        );
        await _pumpRedeem(tester, service);
        await _type(tester, 'https://lisovault.com/g/liso-7kq2m-9xw4t');
        // A pasted link becomes the formatted code, and the preview gets the code.
        expect(find.text('LISO-7KQ2M-9XW4T'), findsOneWidget);
        expect(service.previewed, ['7KQ2M9XW4T']);
        expect(find.text(preview), findsOneWidget);
        expect(find.text(button), findsOneWidget);
        final note = tester.widget<Text>(
          find.descendant(
            of: find.byKey(const Key('gift.note')),
            matching: find.byType(Text),
          ),
        );
        if (months == null) {
          expect(
            note.data,
            'Yours for life. It doesn\'t renew and needs no card.',
          );
        } else {
          final d = _date(
            tester,
            RedeemScreen,
            addCalendarMonths(DateTime.now(), months),
          );
          expect(
            note.data,
            'Free until $d. It doesn\'t renew and needs no card.',
          );
        }
      }, variant: _windows);
    }

    testWidgets('an invalid code says so and offers no button', (tester) async {
      final service = FakeGiftService(previewResult: GiftPreview.invalid);
      await _pumpRedeem(tester, service);
      await _type(tester, 'LISO-7KQ2M-9XW4T');
      expect(
        find.text(
          "This code isn't valid. Check it and try again, or ask the person who sent it.",
        ),
        findsOneWidget,
      );
      expect(find.byKey(const Key('gift.redeem')), findsNothing);
      // Incomplete input never calls the server.
      await _type(tester, 'LISO-7KQ2');
      expect(service.previewed, ['7KQ2M9XW4T']);
    }, variant: _windows);

    testWidgets('success: plan, end date, plan providers refreshed', (
      tester,
    ) async {
      final service = FakeGiftService();
      var planBuilds = 0;
      var statusBuilds = 0;
      final container = await _pumpRedeem(
        tester,
        service,
        initialCode: 'LISO-7KQ2M-9XW4T',
        onPlanBuild: () => planBuilds++,
        onStatusBuild: () => statusBuilds++,
      );
      // Keep both alive, as the plan card does.
      container
        ..listen(cloudPlanProvider, (_, _) {})
        ..listen(billingStatusProvider, (_, _) {});
      await settleGift(tester);
      final planBefore = planBuilds;
      final statusBefore = statusBuilds;
      expect(find.text('Redeem 3 Months of Premium'), findsOneWidget);
      await _tapRedeem(tester);
      expect(service.redeemed, ['7KQ2M9XW4T']);
      expect(find.byKey(const Key('gift.success')), findsOneWidget);
      expect(find.text('Gift Redeemed'), findsOneWidget);
      final d = _date(
        tester,
        RedeemScreen,
        addCalendarMonths(DateTime.now(), 3),
      );
      expect(find.text('Free until $d'), findsOneWidget);
      expect(find.byKey(const Key('gift.invite_family')), findsNothing);
      expect(find.byKey(const Key('gift.also_subscribed')), findsNothing);
      expect(
        planBuilds,
        greaterThan(planBefore),
        reason: 'cloudPlanProvider invalidated',
      );
      expect(
        statusBuilds,
        greaterThan(statusBefore),
        reason: 'billingStatusProvider invalidated',
      );
    }, variant: _windows);

    testWidgets('Families success offers Invite Family', (tester) async {
      final service = FakeGiftService(
        previewResult: const GiftPreview(
          valid: true,
          plan: 'families',
          months: 12,
        ),
      );
      await _pumpRedeem(tester, service, initialCode: 'LISO-7KQ2M-9XW4T');
      await _tapRedeem(tester);
      expect(find.byKey(const Key('gift.invite_family')), findsOneWidget);
      expect(find.text('Invite Family'), findsOneWidget);
    }, variant: _windows);

    testWidgets('Lifetime success: yours for life', (tester) async {
      final service = FakeGiftService(
        previewResult: const GiftPreview(valid: true, plan: 'lifetime'),
      );
      await _pumpRedeem(tester, service, initialCode: 'LISO-7KQ2M-9XW4T');
      await _tapRedeem(tester);
      expect(find.text('Yours for life'), findsOneWidget);
    }, variant: _windows);

    testWidgets('also subscribed: Dodo links the portal, stores are named', (
      tester,
    ) async {
      final service = FakeGiftService(
        previewResult: const GiftPreview(valid: true, plan: 'lifetime'),
        redeemResult: const GiftRedemption(
          plan: 'lifetime',
          alsoSubscribed: 'dodo',
        ),
      );
      await _pumpRedeem(tester, service, initialCode: 'LISO-7KQ2M-9XW4T');
      await _tapRedeem(tester);
      expect(
        find.text(
          "Your Premium subscription still renews. Cancel it where you bought it so you aren't charged.",
        ),
        findsOneWidget,
      );
      expect(find.byKey(const Key('gift.manage')), findsOneWidget);

      service.redeemResult = const GiftRedemption(
        plan: 'lifetime',
        alsoSubscribed: 'revenuecat',
      );
      await tester.pumpWidget(const SizedBox());
      await _pumpRedeem(tester, service, initialCode: 'LISO-7KQ2M-9XW4T');
      await _tapRedeem(tester);
      expect(
        find.textContaining('Cancel it in the App Store or Google Play'),
        findsOneWidget,
      );
      expect(find.byKey(const Key('gift.manage')), findsNothing);
    }, variant: _windows);

    final expires = DateTime(2027, 6, 1);
    for (final (name, error, message) in [
      (
        'gift_invalid',
        _err(404, 'not_found', 'gift_invalid'),
        "This code isn't valid. Check it and try again, or ask the person who sent it.",
      ),
      (
        'gift_already_redeemed',
        _err(409, 'conflict', 'gift_already_redeemed'),
        'This account has already used a gift code.',
      ),
      (
        'gift_not_needed',
        _err(409, 'conflict', 'gift_not_needed', {
          'plan': 'pro',
          'expires_at': _ms(expires),
        }),
        null, // checked with the formatted date below
      ),
      (
        'gift_not_needed (lifetime)',
        _err(409, 'conflict', 'gift_not_needed', {
          'plan': 'lifetime',
          'expires_at': null,
        }),
        "You already have Lifetime, so you don't need this code.",
      ),
      (
        'gift_unavailable',
        _err(404, 'not_found', 'gift_unavailable'),
        "Gift codes aren't available right now.",
      ),
      (
        'rate_limited',
        _err(429, 'rate_limited'),
        'Too many tries. Wait a while and try again.',
      ),
      (
        'forbidden',
        _err(403, 'forbidden'),
        "This account can't redeem gift codes. Contact support for help.",
      ),
      (
        'device_revoked',
        _err(403, 'device_revoked'),
        'This device was signed out. Sign in again to redeem the code.',
      ),
    ]) {
      testWidgets('error: $name', (tester) async {
        final service = FakeGiftService(redeemError: error);
        await _pumpRedeem(tester, service, initialCode: 'LISO-7KQ2M-9XW4T');
        await _tapRedeem(tester);
        expect(find.byKey(const Key('gift.success')), findsNothing);
        final want =
            message ??
            "You already have Premium until ${_date(tester, RedeemScreen, expires)}, so you don't need this code.";
        expect(find.text(want), findsOneWidget);
      }, variant: _windows);
    }
  });

  group('a gift on the plan', () {
    Future<void> pumpCloud(WidgetTester tester, CloudPlanInfo info) => pumpGift(
      tester,
      const CloudAccountScreen(),
      overrides: [
        billingProvider.overrideWithValue(StaticBilling()),
        billingStatusProvider.overrideWith((ref) async => BillingStatus.none),
        cloudPlanProvider.overrideWith((ref) async => info),
        devicesProvider.overrideWith((ref) async => const <AccountDevice>[]),
      ],
    ).then((_) {});

    test('entitlements parse gift', () {
      expect(_gift('pro', DateTime(2027)).gift, isTrue);
      expect(CloudPlanInfo.fromJson({'plan': 'pro'}).gift, isFalse);
    });

    testWidgets('plan card: Gift and the end date, no Manage', (tester) async {
      final until = DateTime.now().add(const Duration(days: 60));
      await pumpCloud(tester, _gift('pro', until));
      expect(
        find.text(
          'Gift · Free until ${_date(tester, CloudAccountScreen, until)}',
        ),
        findsOneWidget,
      );
      expect(find.text('Liso Cloud Premium'), findsOneWidget);
      expect(find.byKey(const Key('cloud.manage')), findsNothing);
    });

    testWidgets('plan card: Lifetime gift is yours for life', (tester) async {
      await pumpCloud(tester, _gift('lifetime', null));
      expect(find.text('Gift · Yours for life'), findsOneWidget);
      expect(find.byKey(const Key('cloud.manage')), findsNothing);
    });

    testWidgets('a renewing web subscription is not mistaken for a gift', (
      tester,
    ) async {
      expect(
        CloudPlanInfo.fromJson({'plan': 'pro', 'source': 'dodo'}).gift,
        isFalse,
      );
    });

    Future<void> pumpBanner(WidgetTester tester, CloudPlanInfo info) async {
      final prefs = (await tester.runAsync(testPrefs))!;
      await pumpGift(
        tester,
        const Scaffold(body: TrialEndingBanner()),
        overrides: [
          prefsProvider.overrideWithValue(prefs),
          billingProvider.overrideWithValue(StaticBilling()),
          billingStatusProvider.overrideWith((ref) async => BillingStatus.none),
          cloudPlanProvider.overrideWith((ref) async => info),
        ],
      );
    }

    testWidgets('ending banner in the last 7 days, with Keep Premium', (
      tester,
    ) async {
      await pumpBanner(
        tester,
        _gift('pro', DateTime.now().add(const Duration(days: 3, hours: 1))),
      );
      expect(find.byKey(const Key('gift_banner')), findsOneWidget);
      expect(find.text('Your gift Premium ends in 4 days'), findsOneWidget);
      expect(find.text('Keep Premium'), findsOneWidget);
    });

    testWidgets('no banner with more than 7 days left', (tester) async {
      await pumpBanner(
        tester,
        _gift('pro', DateTime.now().add(const Duration(days: 30))),
      );
      expect(find.byKey(const Key('gift_banner')), findsNothing);
      expect(find.text('Keep Premium'), findsNothing);
    });

    const plans = [
      BillingPlan(id: 'm', period: PlanPeriod.monthly, price: r'$2.99'),
      BillingPlan(id: 'a', period: PlanPeriod.annual, price: r'$19.99'),
      BillingPlan(id: 'l', period: PlanPeriod.lifetime, price: r'$99.00'),
    ];

    Future<void> pumpPaywall(WidgetTester tester, CloudPlanInfo info) =>
        pumpGift(
          tester,
          const PaywallScreen(),
          size: const Size(1000, 1400),
          overrides: [
            billingProvider.overrideWithValue(StaticBilling(plansList: plans)),
            cloudPlanProvider.overrideWith((ref) async => info),
          ],
        ).then((_) {});

    VoidCallback? buy(WidgetTester tester) => tester
        .widget<FilledButton>(find.byKey(const Key('paywall.buy')))
        .onPressed;

    testWidgets('paywall: the gifted plan is marked and cannot be bought', (
      tester,
    ) async {
      final until = DateTime.now().add(const Duration(days: 60));
      await pumpPaywall(tester, _gift('pro', until));
      expect(find.byKey(const Key('paywall.subscribed')), findsNothing);
      final line = 'You have this until ${_date(tester, PaywallScreen, until)}';
      // Monthly and annual Premium are covered; Lifetime is higher.
      expect(find.text(line), findsNWidgets(2));
      expect(buy(tester), isNull, reason: 'annual (preselected) is covered');
      await tester.tap(find.byKey(const Key('paywall.lifetime')));
      await settleGift(tester);
      expect(buy(tester), isNotNull, reason: 'Lifetime can still be bought');
    });

    testWidgets('paywall: in the last 7 days the plan can be kept', (
      tester,
    ) async {
      await pumpPaywall(
        tester,
        _gift('pro', DateTime.now().add(const Duration(days: 3))),
      );
      expect(find.textContaining('You have this until'), findsNWidgets(2));
      expect(buy(tester), isNotNull);
    });
  });

  group('a /redeem?code= link before unlock', () {
    test('held through unlock, then opens the redeem screen', () {
      final c = ProviderContainer();
      addTearDown(c.dispose);
      final pending = c.read(pendingGiftCodeProvider.notifier);
      // Locked: the guard sends it to /unlock and the code waits in memory.
      expect(
        giftRedirect(
          pending,
          Uri.parse('/redeem?code=LISO-7KQ2M-9XW4T'),
          '/unlock',
          onboarding: false,
        ),
        '/unlock',
      );
      expect(c.read(pendingGiftCodeProvider), 'LISO-7KQ2M-9XW4T');
      // Unrelated redirects leave it alone.
      expect(
        giftRedirect(pending, Uri.parse('/unlock'), null, onboarding: false),
        isNull,
      );
      expect(pending.held, 'LISO-7KQ2M-9XW4T');
      // Unlocked: the guard's landing on the vault becomes the redeem screen, once.
      expect(
        giftRedirect(
          pending,
          Uri.parse('/unlock'),
          '/vault',
          onboarding: false,
        ),
        '/redeem?code=LISO-7KQ2M-9XW4T',
      );
      expect(pending.held, isNull);
      expect(
        giftRedirect(
          pending,
          Uri.parse('/unlock'),
          '/vault',
          onboarding: false,
        ),
        '/vault',
      );
    });

    test('held through create-account until onboarding is done', () {
      final c = ProviderContainer();
      addTearDown(c.dispose);
      final pending = c.read(pendingGiftCodeProvider.notifier);
      expect(
        giftRedirect(
          pending,
          Uri.parse('/redeem?code=lisovault.com/g/7KQ2M9XW4T'),
          '/welcome',
          onboarding: false,
        ),
        '/welcome',
      );
      // Still creating the account (phrase, kit): stay in onboarding.
      expect(
        giftRedirect(
          pending,
          Uri.parse('/onboarding/phrase'),
          null,
          onboarding: true,
        ),
        isNull,
      );
      expect(pending.held, isNotNull);
      // Onboarding finished: the guard lands on the vault.
      final to = giftRedirect(
        pending,
        Uri.parse('/onboarding/kit'),
        '/vault',
        onboarding: false,
      );
      expect(to, startsWith('/redeem?code='));
      expect(
        normalizeGiftCode(Uri.parse(to!).queryParameters['code']!),
        '7KQ2M9XW4T',
      );
    });

    test('an unlocked vault opens the link directly, holding nothing', () {
      final c = ProviderContainer();
      addTearDown(c.dispose);
      final pending = c.read(pendingGiftCodeProvider.notifier);
      expect(
        giftRedirect(
          pending,
          Uri.parse('/redeem?code=LISO-7KQ2M-9XW4T'),
          null,
          onboarding: false,
        ),
        isNull,
      );
      expect(pending.held, isNull);
    });

    test('the held code is never written to disk', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await AppPrefs.load();
      final c = ProviderContainer(
        overrides: [prefsProvider.overrideWithValue(prefs)],
      );
      addTearDown(c.dispose);
      giftRedirect(
        c.read(pendingGiftCodeProvider.notifier),
        Uri.parse('/redeem?code=LISO-7KQ2M-9XW4T'),
        '/unlock',
        onboarding: false,
      );
      final sp = await SharedPreferences.getInstance();
      for (final k in sp.getKeys()) {
        expect(
          '${sp.get(k)}'.toUpperCase(),
          isNot(contains('7KQ2M')),
          reason: k,
        );
      }
      // A fresh app (new container) has nothing held.
      final fresh = ProviderContainer();
      addTearDown(fresh.dispose);
      expect(fresh.read(pendingGiftCodeProvider), isNull);
    });
  });
}
