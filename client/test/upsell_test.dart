// SPDX-License-Identifier: AGPL-3.0-only
// Getting people to Premium (PLAN §10.2): pacing, the trial-ended detection, which one-time
// sheet shows, the plan label and the two trial sheets.
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:liso/features/cloud/billing.dart';
import 'package:liso/features/cloud/cloud_plan.dart';
import 'package:liso/features/cloud/upsell.dart';
import 'package:liso/l10n/l10n.dart';
import 'package:liso/ui/theme.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

final _now = DateTime(2026, 12, 4, 12);

CloudPlanInfo _plan(String plan, {DateTime? trialEndsAt}) =>
    CloudPlanInfo.fromJson({
      'plan': plan,
      if (trialEndsAt != null)
        'trial_ends_at': trialEndsAt.millisecondsSinceEpoch,
    });

String _ms(DateTime d) => '${d.millisecondsSinceEpoch}';

Future<void> _pump(WidgetTester tester, Widget child) async {
  SharedPreferences.setMockInitialValues({});
  tester.view
    ..physicalSize = const Size(420, 900)
    ..devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await initLocalization(quiet: true);
  await tester.runAsync(() async {
    await tester.pumpWidget(
      LisoLocalization(
        child: ProviderScope(
          child: Builder(
            builder: (context) => MaterialApp(
              theme: buildTheme(null, brightness: Brightness.light),
              localizationsDelegates: context.l10nDelegates,
              supportedLocales: supportedLocales,
              locale: context.l10nLocale,
              home: Scaffold(body: child),
            ),
          ),
        ),
      ),
    );
    for (var i = 0; i < 10; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
      await tester.pump();
    }
  });
  await tester.pump(const Duration(milliseconds: 100));
}

void main() {
  group('pacing', () {
    test('quiet within 7 days of the last prompt, not before or after', () {
      expect(upsellQuiet('', _now), isFalse);
      expect(upsellQuiet('junk', _now), isFalse);
      expect(
        upsellQuiet(_ms(_now.subtract(const Duration(days: 2))), _now),
        isTrue,
      );
      expect(
        upsellQuiet(_ms(_now.subtract(const Duration(days: 8))), _now),
        isFalse,
      );
      // A clock moved backwards never silences prompts forever.
      expect(
        upsellQuiet(_ms(_now.add(const Duration(days: 30))), _now),
        isFalse,
      );
    });

    test('shown today is a calendar day', () {
      expect(upsellShownToday(_ms(DateTime(2026, 12, 4, 1)), _now), isTrue);
      expect(upsellShownToday(_ms(DateTime(2026, 12, 3, 23)), _now), isFalse);
      expect(upsellShownToday('', _now), isFalse);
    });
  });

  test('trial end is seen only for this account going trial → free', () {
    expect(trialJustEnded('acc:trial', 'acc', 'free'), isTrue);
    expect(trialJustEnded('acc:trial', 'acc', 'trial'), isFalse);
    expect(trialJustEnded('acc:trial', 'acc', 'pro'), isFalse);
    expect(trialJustEnded('acc:pro', 'acc', 'free'), isFalse);
    expect(trialJustEnded('other:trial', 'acc', 'free'), isFalse);
    expect(trialJustEnded('', 'acc', 'free'), isFalse);
  });

  test('trial 2FA uses are per account', () {
    expect(trialOtpUses('acc:12', 'acc'), 12);
    expect(trialOtpUses('other:12', 'acc'), 0);
    expect(trialOtpUses('', 'acc'), 0);
  });

  test('silent paywall reasons', () {
    expect(paywallReasonSilent(PaywallReason.trialEnded), isTrue);
    expect(paywallReasonSilent(PaywallReason.upgradeButton), isTrue);
    expect(paywallReasonSilent(PaywallReason.trialEnding), isTrue);
    expect(paywallReasonSilent(PaywallReason.totp), isFalse);
    expect(PaywallReason.parse('upgradeButton'), PaywallReason.upgradeButton);
  });

  group('which sheet', () {
    UpsellSheet? pick(
      CloudPlanInfo info, {
      String ended = '',
      String welcome = '',
      String last = '',
    }) => pickUpsellSheet(
      info: info,
      accountId: 'acc',
      endedPending: ended,
      welcomeSeen: welcome,
      lastShown: last,
      now: _now,
    );

    final early = _plan(
      'trial',
      trialEndsAt: _now.add(const Duration(days: 12)),
    );
    final late = _plan('trial', trialEndsAt: _now.add(const Duration(days: 2)));

    test('welcome once, early in the trial, outside the quiet period', () {
      expect(pick(early), UpsellSheet.trialWelcome);
      expect(pick(early, welcome: 'acc'), isNull);
      expect(pick(early, welcome: 'other'), UpsellSheet.trialWelcome);
      expect(pick(late), isNull);
      expect(
        pick(early, last: _ms(_now.subtract(const Duration(days: 1)))),
        isNull,
      );
    });

    test('trial ended once, only on Free for the pending account', () {
      expect(pick(_plan('free'), ended: 'acc'), UpsellSheet.trialEnded);
      // Informational: shown even inside the quiet period.
      expect(
        pick(_plan('free'), ended: 'acc', last: _ms(_now)),
        UpsellSheet.trialEnded,
      );
      expect(pick(_plan('free')), isNull);
      expect(pick(_plan('free'), ended: 'other'), isNull);
      expect(pick(_plan('pro'), ended: 'acc'), isNull);
    });
  });

  testWidgets('plan label', (tester) async {
    await _pump(tester, const SizedBox());
    expect(planShortLabel(null, _now), isNull);
    expect(planShortLabel(_plan('free'), _now), 'Free');
    expect(planShortLabel(_plan('pro'), _now), 'Premium');
    expect(planShortLabel(_plan('lifetime'), _now), 'Lifetime');
    expect(
      planShortLabel(
        _plan('trial', trialEndsAt: _now.add(const Duration(days: 9))),
        _now,
      ),
      'Trial · 9 days left',
    );
    // Active store billing overrides a stale trial/free server response after restore/purchase.
    expect(
      planShortLabel(
        _plan('trial', trialEndsAt: _now.add(const Duration(days: 14))),
        _now,
        billing: const BillingStatus(active: true, period: PlanPeriod.annual),
      ),
      'Premium',
    );
    expect(
      planShortLabel(
        _plan('trial', trialEndsAt: _now.add(const Duration(days: 14))),
        _now,
        billing: const BillingStatus(active: true, period: PlanPeriod.lifetime),
      ),
      'Lifetime',
    );
    expect(
      planShortLabel(
        null,
        _now,
        billing: const BillingStatus(
          active: true,
          period: PlanPeriod.monthly,
          tier: PlanTier.families,
        ),
      ),
      'Liso Families',
    );
  });

  testWidgets('trial ended sheet: what changes, with on-device counts', (
    tester,
  ) async {
    await _pump(tester, const TrialEndedSheet(otpSaved: 5, otpUses: 41));
    expect(find.text('Your Premium trial has ended'), findsOneWidget);
    expect(
      find.text('Your 5 2FA codes stay saved; showing them needs Premium'),
      findsOneWidget,
    );
    expect(
      find.text('You used 2FA codes 41 times during your trial'),
      findsOneWidget,
    );
    expect(find.byKey(const Key('upsell.trial_ended.plans')), findsOneWidget);
    expect(find.byKey(const Key('upsell.trial_ended.free')), findsOneWidget);
  });

  testWidgets('trial ended sheet without 2FA use hides the count', (
    tester,
  ) async {
    await _pump(tester, const TrialEndedSheet(otpSaved: 0, otpUses: 0));
    expect(
      find.text('2FA codes are part of Liso Cloud Premium'),
      findsOneWidget,
    );
    expect(find.textContaining('during your trial'), findsNothing);
  });

  testWidgets('trial welcome sheet: days, no price, one button', (
    tester,
  ) async {
    await _pump(tester, const TrialWelcomeSheet(daysLeft: 14));
    expect(find.text('You have 14 days of Premium'), findsOneWidget);
    expect(find.byKey(const Key('upsell.trial_welcome.ok')), findsOneWidget);
    expect(find.textContaining(r'$'), findsNothing);
  });
}
