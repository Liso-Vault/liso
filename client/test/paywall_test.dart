// SPDX-License-Identifier: AGPL-3.0-only
// Liso Cloud paywall: default plan, savings maths, trial honesty, CTA labels, restore, error
// and offline states, already subscribed, success, browser checkout, layouts, large text, RTL.
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:liso/features/cloud/billing.dart';
import 'package:liso/features/cloud/cloud_plan.dart';
import 'package:liso/features/cloud/cloud_screens.dart';
import 'package:liso/l10n/l10n.dart';
import 'package:liso/ui/theme.dart';
import 'package:liso_sdk/liso_sdk.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _monthly = BillingPlan(
  id: 'm',
  period: PlanPeriod.monthly,
  price: r'$2.99',
  amount: 2.99,
  currencyCode: 'USD',
);
const _annualTrial = BillingPlan(
  id: 'a',
  period: PlanPeriod.annual,
  price: r'$24.99',
  trialDays: 14,
  amount: 24.99,
  currencyCode: 'USD',
);
const _annual = BillingPlan(
  id: 'a',
  period: PlanPeriod.annual,
  price: r'$24.99',
  amount: 24.99,
  currencyCode: 'USD',
);
const _lifetime = BillingPlan(
  id: 'l',
  period: PlanPeriod.lifetime,
  price: r'$79.99',
  amount: 79.99,
  currencyCode: 'USD',
);

class FakeBilling implements BillingService {
  FakeBilling({
    this.plansList = const [_monthly, _annualTrial, _lifetime],
    this.plansError,
    this.current = BillingStatus.none,
    this.purchaseError,
    this.restoreResult = BillingStatus.none,
  });

  List<BillingPlan> plansList;
  Object? plansError;
  BillingStatus current;
  Object? purchaseError;
  BillingStatus restoreResult;
  final bought = <BillingPlan>[];

  @override
  bool get isMock => false;

  @override
  Future<List<BillingPlan>> plans() async {
    if (plansError case final e?) throw e;
    return plansList;
  }

  @override
  Future<BillingStatus> status() async => current;

  @override
  Future<BillingStatus> purchase(BillingPlan plan, {String? reason}) async {
    if (purchaseError case final e?) throw e;
    bought.add(plan);
    return current = BillingStatus(
      active: true,
      period: plan.period,
      willRenew: plan.period != PlanPeriod.lifetime,
    );
  }

  @override
  Future<BillingStatus> restore() async => current = restoreResult;
}

class FakeCheckout extends FakeBilling implements BrowserCheckout {
  FakeCheckout()
    : super(
        plansList: const [
          BillingPlan(id: 'pro_monthly', period: PlanPeriod.monthly, price: ''),
          BillingPlan(id: 'pro_annual', period: PlanPeriod.annual, price: ''),
          BillingPlan(id: 'lifetime', period: PlanPeriod.lifetime, price: ''),
        ],
      );
  final opened = <BillingPlan>[];

  @override
  Future<void> openCheckout(BillingPlan plan, {String? reason}) async {
    opened.add(plan);
    reasons.add(reason);
  }

  final List<String?> reasons = [];

  @override
  Future<Uri?> manageUrl() async => null;

  @override
  Duration get pollInterval => const Duration(hours: 1);

  @override
  Duration get pollTimeout => const Duration(hours: 2);
}

Future<void> pumpPaywall(
  WidgetTester tester,
  BillingService billing, {
  CloudPlanInfo? cloud,
  Size size = const Size(390, 844),
  double textScale = 1,
  Locale? locale,
  PaywallReason? reason,
}) async {
  // easy_localization restores the saved locale on init.
  SharedPreferences.setMockInitialValues({
    if (locale != null) 'locale': locale.toString(),
  });
  tester.view
    ..physicalSize = size
    ..devicePixelRatio = 1;
  tester.platformDispatcher.textScaleFactorTestValue = textScale;
  addTearDown(() {
    tester.view.reset();
    tester.platformDispatcher.clearTextScaleFactorTestValue();
  });
  await initLocalization(quiet: true);
  await tester.runAsync(() async {
    await tester.pumpWidget(
      LisoLocalization(
        child: ProviderScope(
          overrides: [
            billingProvider.overrideWithValue(billing),
            cloudPlanProvider.overrideWith((ref) async => cloud),
          ],
          child: Builder(
            builder: (context) {
              return MaterialApp(
                theme: buildTheme(null, brightness: Brightness.light),
                localizationsDelegates: context.l10nDelegates,
                supportedLocales: supportedLocales,
                locale: context.l10nLocale,
                home: PaywallScreen(reason: reason),
              );
            },
          ),
        ),
      ),
    );
    for (var i = 0; i < 10; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
      await tester.pump();
    }
  });
  await _settle(tester);
}

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Future<void> _tap(WidgetTester tester, String key) async {
  final f = find.byKey(Key(key));
  await tester.ensureVisible(f);
  await tester.pump();
  await tester.tap(f);
  await _settle(tester);
}

/// The phone layout is a lazy list: scroll until [f] is built.
Future<void> _reveal(WidgetTester tester, Finder f) async {
  await tester.dragUntilVisible(
    f,
    find.byKey(const Key('paywall.scroll')),
    const Offset(0, -150),
  );
  await tester.pump();
}

String _cta(WidgetTester tester) {
  final b = tester.widget<FilledButton>(find.byKey(const Key('paywall.buy')));
  return (b.child! as Text).data!;
}

void main() {
  group('savings maths', () {
    test('annual vs twelve monthly payments, rounded down', () {
      expect(annualSavingsPercent([_monthly, _annual]), 30); // 1 - 24.99/35.88
      expect(
        annualSavingsPercent([
          _monthly.copyAmount(10),
          _annual.copyAmount(100),
        ]),
        16, // 16.67 → 16, never rounded up
      );
    });

    test('no badge without real, comparable, cheaper prices', () {
      expect(annualSavingsPercent([_annual, _lifetime]), isNull);
      expect(
        annualSavingsPercent([
          _monthly,
          const BillingPlan(id: 'a', period: PlanPeriod.annual, price: ''),
        ]),
        isNull,
      );
      expect(
        annualSavingsPercent([
          _monthly,
          const BillingPlan(
            id: 'a',
            period: PlanPeriod.annual,
            price: '€24.99',
            amount: 24.99,
            currencyCode: 'EUR',
          ),
        ]),
        isNull,
      );
      expect(annualSavingsPercent([_monthly, _annual.copyAmount(40)]), isNull);
    });

    test('per-month equivalent rounds up and prefers the store string', () {
      expect(perMonthEquivalent(_annual, locale: 'en'), r'$2.09');
      expect(perMonthEquivalent(_monthly), isNull);
      expect(
        perMonthEquivalent(
          const BillingPlan(
            id: 'a',
            period: PlanPeriod.annual,
            price: r'$24.99',
            pricePerMonth: r'$2.08',
          ),
        ),
        r'$2.08',
      );
    });
  });

  group('cloud plan', () {
    test('quota errors map to paywall reasons; the daily limit does not', () {
      LisoApiException e(String m) => LisoApiException(
        status: 403,
        code: null,
        wireCode: 'quota_exceeded',
        message: m,
      );
      expect(
        paywallReasonFor(
          e('storage limit of 10 bytes reached on the trial plan'),
        ),
        PaywallReason.storage,
      );
      expect(
        paywallReasonFor(e('files on the trial plan are limited to 5 bytes')),
        PaywallReason.fileSize,
      );
      expect(
        paywallReasonFor(e('the trial plan allows 5 vaults')),
        PaywallReason.vaults,
      );
      expect(
        paywallReasonFor(
          e('an active Liso Cloud plan or trial is required to add data'),
        ),
        PaywallReason.needsPlan,
      );
      expect(
        paywallReasonFor(e('daily write limit reached; try again tomorrow')),
        isNull,
      );
      expect(paywallReasonFor(Exception('x')), isNull);
    });

    test('trial days left from the server trial window', () {
      final now = DateTime(2026, 12, 2, 12);
      final info = CloudPlanInfo.fromJson({
        'plan': 'trial',
        'trial_ends_at': now
            .add(const Duration(days: 2, hours: 3))
            .millisecondsSinceEpoch,
        'limits': {'storageBytes': 1024},
      });
      expect(info.trialDaysLeft(now), 3);
      expect(info.storageLimitBytes, 1024);
      expect(
        CloudPlanInfo.fromJson({'plan': 'pro'}).trialDaysLeft(now),
        isNull,
      );
    });
  });

  group('paywall', () {
    testWidgets('annual is preselected with savings, trial timeline and CTA', (
      tester,
    ) async {
      await pumpPaywall(tester, FakeBilling());
      expect(find.text('Save 30%'), findsOneWidget);
      expect(_cta(tester), 'Start 14-Day Free Trial');
      expect(find.byKey(const Key('paywall.timeline')), findsOneWidget);
      expect(find.text('Day 12'), findsOneWidget);
      expect(find.text('Day 14'), findsOneWidget);
      expect(find.text(r'$2.09/month, billed yearly'), findsOneWidget);
      expect(find.text(r'Free for 14 days, then $24.99/year'), findsOneWidget);
      expect(find.byKey(const Key('paywall.close')), findsOneWidget);

      await _tap(tester, 'paywall.monthly');
      expect(_cta(tester), r'Subscribe for $2.99/month');
      expect(find.byKey(const Key('paywall.timeline')), findsNothing);

      await _tap(tester, 'paywall.lifetime');
      expect(_cta(tester), r'Buy Lifetime for $79.99');
      expect(find.text('One-time payment. It never renews.'), findsOneWidget);
    });

    testWidgets('no trial copy when the store has no trial', (tester) async {
      await pumpPaywall(
        tester,
        FakeBilling(plansList: const [_monthly, _annual, _lifetime]),
      );
      expect(_cta(tester), r'Subscribe for $24.99/year');
      expect(find.byKey(const Key('paywall.timeline')), findsNothing);
      expect(find.textContaining('day free trial'), findsNothing);
      expect(find.textContaining('Free for'), findsNothing);
    });

    testWidgets('purchase shows the success screen', (tester) async {
      final b = FakeBilling();
      await pumpPaywall(tester, b);
      await _tap(tester, 'paywall.buy');
      expect(b.bought.single.period, PlanPeriod.annual);
      expect(find.byKey(const Key('paywall.success')), findsOneWidget);
      expect(find.text('Start Using Liso Cloud'), findsOneWidget);
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets('a failed purchase shows a friendly error', (tester) async {
      await pumpPaywall(
        tester,
        FakeBilling(purchaseError: const LisoSdkException('boom')),
      );
      await _tap(tester, 'paywall.buy');
      expect(
        find.text("The purchase didn't go through. Please try again."),
        findsOneWidget,
      );
      expect(find.byKey(const Key('paywall.success')), findsNothing);
    });

    testWidgets('a cancelled purchase is silent', (tester) async {
      await pumpPaywall(
        tester,
        FakeBilling(purchaseError: const BillingCancelled()),
      );
      await _tap(tester, 'paywall.buy');
      expect(find.byType(SnackBar), findsNothing);
    });

    testWidgets('restore: nothing found, then found', (tester) async {
      final b = FakeBilling();
      await pumpPaywall(tester, b);
      await _tap(tester, 'paywall.restore');
      expect(
        find.text("We didn't find a purchase to restore."),
        findsOneWidget,
      );

      b.restoreResult = const BillingStatus(
        active: true,
        period: PlanPeriod.monthly,
        willRenew: true,
      );
      await _tap(tester, 'paywall.restore');
      expect(find.text('Purchases restored'), findsOneWidget);
      expect(find.byKey(const Key('paywall.subscribed')), findsOneWidget);
    });

    testWidgets('offline, then retry loads the plans', (tester) async {
      final b = FakeBilling(plansError: const LisoNetworkException('down'));
      await pumpPaywall(tester, b);
      expect(find.text("You're offline"), findsOneWidget);
      expect(find.byKey(const Key('paywall.buy')), findsNothing);

      b.plansError = null;
      await _tap(tester, 'paywall.retry');
      expect(find.byKey(const Key('paywall.annual')), findsOneWidget);
    });

    testWidgets('plans unavailable', (tester) async {
      await pumpPaywall(tester, FakeBilling(plansList: const []));
      await _reveal(tester, find.byKey(const Key('paywall.unavailable')));
      expect(find.text("Plans couldn't load"), findsOneWidget);
      expect(find.text('No plans are available right now.'), findsOneWidget);
    });

    testWidgets('already subscribed shows the plan instead of selling', (
      tester,
    ) async {
      await pumpPaywall(
        tester,
        FakeBilling(
          current: BillingStatus(
            active: true,
            period: PlanPeriod.annual,
            willRenew: true,
            expiresAt: DateTime(2027, 6, 1),
          ),
        ),
      );
      expect(find.byKey(const Key('paywall.subscribed')), findsOneWidget);
      expect(find.byKey(const Key('paywall.manage')), findsOneWidget);
      expect(find.byKey(const Key('paywall.buy')), findsNothing);
    });

    testWidgets('a server-side plan also counts as subscribed', (tester) async {
      await pumpPaywall(
        tester,
        FakeBilling(),
        cloud: const CloudPlanInfo(plan: 'lifetime'),
      );
      expect(find.byKey(const Key('paywall.subscribed')), findsOneWidget);
    });

    testWidgets('quota reason and server trial days are shown', (tester) async {
      await pumpPaywall(
        tester,
        FakeBilling(),
        reason: PaywallReason.storage,
        cloud: CloudPlanInfo(
          plan: 'trial',
          trialEndsAt: DateTime.now().add(const Duration(days: 2, hours: 1)),
        ),
      );
      expect(find.text("You're out of file storage"), findsOneWidget);
      expect(find.text('3 days left in your free trial'), findsOneWidget);
    });

    testWidgets('Premium benefits and the Free vs Premium table', (
      tester,
    ) async {
      await pumpPaywall(tester, FakeBilling(), size: const Size(1200, 900));
      expect(find.text('Get more from Liso with Premium'), findsOneWidget);
      expect(find.text('2FA authenticator'), findsOneWidget);
      expect(find.text('Password Health and breach alerts'), findsOneWidget);
      expect(find.text('10 GB of encrypted files'), findsOneWidget);
      expect(find.text('Share with more people'), findsOneWidget);
      expect(find.text('Priority support'), findsWidgets);
      // Sync is free, so it is not sold as a Premium benefit.
      expect(find.text('Every device, always in sync'), findsNothing);
      await tester.ensureVisible(find.byKey(const Key('paywall.compare')));
      expect(find.text('Free vs Premium'), findsOneWidget);
      expect(find.text('Unlimited items, devices and sync'), findsOneWidget);
    });

    testWidgets('sharing, 2FA and health reasons are shown', (tester) async {
      for (final (reason, text) in [
        (
          PaywallReason.sharing,
          'Sharing a vault with more people needs Liso Cloud Premium',
        ),
        (PaywallReason.totp, '2FA codes are part of Liso Cloud Premium'),
        (PaywallReason.health, 'Password Health is part of Liso Cloud Premium'),
      ]) {
        await pumpPaywall(tester, FakeBilling(), reason: reason);
        expect(find.text(text), findsOneWidget, reason: reason.name);
      }
    });

    testWidgets('browser checkout: wait, re-check, then success', (
      tester,
    ) async {
      final b = FakeCheckout();
      await pumpPaywall(tester, b);
      expect(_cta(tester), 'Continue to Checkout');
      expect(find.textContaining(r'$'), findsNothing);
      await _tap(tester, 'paywall.buy');
      expect(b.opened.single.period, PlanPeriod.annual);
      // Attribution (PLAN §10.2): no prompt behind this paywall.
      expect(b.reasons.single, 'direct');
      expect(find.text('Finish checkout in your browser'), findsOneWidget);

      await _tap(tester, 'paywall.checkout_done');
      expect(
        find.text("We haven't received the payment yet. It can take a minute."),
        findsOneWidget,
      );

      // Let the toast leave; it floats over the bottom actions.
      await tester.pump(const Duration(seconds: 6));
      await _settle(tester);
      await _tap(tester, 'paywall.checkout_cancel');
      await _reveal(tester, find.byKey(const Key('paywall.annual')));
      expect(find.byKey(const Key('paywall.annual')), findsOneWidget);

      await _tap(tester, 'paywall.buy');
      b.current = const BillingStatus(active: true, period: PlanPeriod.annual);
      await _tap(tester, 'paywall.checkout_done');
      expect(find.byKey(const Key('paywall.success')), findsOneWidget);
      await tester.pump(const Duration(seconds: 1));
    });

    for (final (size, wide) in [
      (const Size(390, 844), false),
      (const Size(1440, 900), true),
      (const Size(844, 390), true),
      (const Size(320, 480), false),
    ]) {
      for (final scale in [1.0, 1.4]) {
        testWidgets(
          'layout ${size.width.toInt()}x${size.height.toInt()} at ${scale}x',
          (tester) async {
            await pumpPaywall(
              tester,
              FakeBilling(),
              size: size,
              textScale: scale,
            );
            expect(tester.takeException(), isNull);
            expect(
              find.byKey(const Key('paywall.wide')),
              wide ? findsOneWidget : findsNothing,
            );
            await tester.drag(
              find.byKey(const Key('paywall.scroll')),
              const Offset(0, -3000),
            );
            await _settle(tester);
            expect(tester.takeException(), isNull);
            expect(find.byKey(const Key('paywall.legal')), findsOneWidget);
            if (!wide) {
              // Phones: the action stays pinned on screen while scrolling.
              expect(
                tester.getRect(find.byKey(const Key('paywall.buy'))).bottom,
                lessThanOrEqualTo(size.height),
              );
            }
          },
        );
      }
    }

    testWidgets('RTL (Arabic) mirrors the layout', (tester) async {
      await pumpPaywall(tester, FakeBilling(), locale: const Locale('ar'));
      expect(tester.takeException(), isNull);
      final ctx = tester.element(find.byKey(const Key('paywall.close')));
      expect(Directionality.of(ctx), TextDirection.rtl);
      // The close button sits at the start edge, which is the right in RTL.
      expect(
        tester.getCenter(find.byKey(const Key('paywall.close'))).dx,
        greaterThan(390 / 2),
      );
    });
  });
}

extension on BillingPlan {
  BillingPlan copyAmount(double a) => BillingPlan(
    id: id,
    period: period,
    price: price,
    trialDays: trialDays,
    amount: a,
    currencyCode: currencyCode,
  );
}
