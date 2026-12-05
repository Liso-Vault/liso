// SPDX-License-Identifier: AGPL-3.0-only
// Shared fakes for the gift code tests.
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:liso/features/cloud/billing.dart';
import 'package:liso/features/cloud/gifts.dart';
import 'package:liso/l10n/l10n.dart';
import 'package:liso/ui/theme.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

class FakeGiftService implements GiftService {
  FakeGiftService({
    this.previewResult = const GiftPreview(valid: true, plan: 'pro', months: 3),
    this.redeemResult,
    this.redeemError,
    this.previewError,
  });

  GiftPreview previewResult;
  Object? previewError;
  GiftRedemption? redeemResult;
  Object? redeemError;
  final previewed = <String>[];
  final redeemed = <String>[];

  @override
  Future<bool> availability(String surface) async => true;

  @override
  Future<GiftPreview> preview(String code) async {
    previewed.add(code);
    if (previewError case final e?) throw e;
    return previewResult;
  }

  @override
  Future<GiftRedemption> redeem(String code) async {
    redeemed.add(code);
    if (redeemError case final e?) throw e;
    return redeemResult ??
        GiftRedemption(
          plan: previewResult.plan ?? 'pro',
          months: previewResult.months,
          endsAt: previewResult.months == null
              ? null
              : addCalendarMonths(DateTime.now(), previewResult.months!),
        );
  }
}

/// Billing with no purchase and fixed plans (store prices).
class StaticBilling implements BillingService {
  StaticBilling({this.plansList = const []});
  final List<BillingPlan> plansList;

  @override
  bool get isMock => false;
  @override
  Future<List<BillingPlan>> plans() async => plansList;
  @override
  Future<BillingStatus> status() async => BillingStatus.none;
  @override
  Future<BillingStatus> purchase(BillingPlan plan, {String? reason}) async =>
      BillingStatus.none;
  @override
  Future<BillingStatus> restore() async => BillingStatus.none;
}

/// Pumps [child] with English strings and [overrides]; returns the provider container.
Future<ProviderContainer> pumpGift(
  WidgetTester tester,
  Widget child, {
  List<Override> overrides = const [],
  Size size = const Size(420, 900),
}) async {
  SharedPreferences.setMockInitialValues({});
  tester.view
    ..physicalSize = size
    ..devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await initLocalization(quiet: true);
  final key = GlobalKey();
  await tester.runAsync(() async {
    await tester.pumpWidget(
      LisoLocalization(
        child: ProviderScope(
          overrides: overrides,
          child: Builder(
            builder: (context) => MaterialApp(
              key: key,
              theme: buildTheme(null, brightness: Brightness.light),
              localizationsDelegates: context.l10nDelegates,
              supportedLocales: supportedLocales,
              locale: context.l10nLocale,
              home: child,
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
  for (var i = 0; i < 4; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
  return ProviderScope.containerOf(key.currentContext!);
}

Future<void> settleGift(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}
