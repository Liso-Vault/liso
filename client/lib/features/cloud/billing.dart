// SPDX-License-Identifier: AGPL-3.0-only
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart' show NumberFormat;
import 'package:liso_sdk/liso_sdk.dart';
import 'package:purchases_flutter/purchases_flutter.dart' as rc;
import 'package:url_launcher/url_launcher.dart';

import '../../app/config.dart';
import '../../core/build_flavor.dart';
import '../../core/prefs.dart';
import '../../core/secure_platform.dart';
import '../../state/providers.dart';

/// RevenueCat entitlement that unlocks Liso Cloud (docs: project entitlement `pro`).
const String cloudEntitlementId = 'pro';

/// RevenueCat entitlement of Liso Families (its products also unlock [cloudEntitlementId]).
const String familiesEntitlementId = 'families';

/// RevenueCat offering that holds the Liso Families packages (the current offering holds
/// Premium).
const String familiesOfferingId = 'families';

/// Store product IDs of Liso Families start with this (`liso.families.monthly`, `.annual`).
const String familiesProductPrefix = 'liso.families.';

/// Billing is shown only in official builds talking to Liso Cloud (PLAN §10). Self-hosted and
/// local-only never show billing.
bool cloudBillingVisible(AppConfig config, ServerMode mode, Liso? liso) =>
    config.officialBuild &&
    mode == ServerMode.cloud &&
    liso != null &&
    !liso.isLocalOnly;

enum PlanPeriod { monthly, annual, lifetime }

/// What a plan buys: Premium for one account, or Liso Families (up to 6 accounts, each with
/// Premium; monthly and annual only).
enum PlanTier { premium, families }

class BillingPlan {
  const BillingPlan({
    required this.id,
    required this.period,
    required this.price,
    this.tier = PlanTier.premium,
    this.trialDays = 0,
    this.amount,
    this.currencyCode,
    this.pricePerMonth,
    this.native,
  });
  final String id;
  final PlanPeriod period;
  final PlanTier tier;

  /// The store's formatted price (empty when the price is shown on a checkout page instead).
  final String price;

  /// Free introductory days the buyer is eligible for (0 = no free trial).
  final int trialDays;

  /// Numeric price and ISO currency, when the store reports them (savings maths).
  final double? amount;
  final String? currencyCode;

  /// The store's formatted per-month equivalent (annual plans), when it reports one.
  final String? pricePerMonth;

  /// The store package, when the plan came from RevenueCat.
  final Object? native;
}

/// Whole percent the annual plan saves over twelve monthly payments, rounded down so the badge
/// never overstates it. Null unless both store prices are known, in the same currency, and the
/// annual plan really is cheaper.
int? annualSavingsPercent(List<BillingPlan> plans) {
  final m = plans.where((p) => p.period == PlanPeriod.monthly).firstOrNull;
  final a = plans.where((p) => p.period == PlanPeriod.annual).firstOrNull;
  final ma = m?.amount;
  final aa = a?.amount;
  if (ma == null || aa == null || ma <= 0 || aa <= 0) return null;
  if (m!.currencyCode != a!.currencyCode) return null;
  final pct = ((1 - aa / (ma * 12)) * 100 + 1e-9).floor();
  return pct >= 1 ? pct : null;
}

/// The annual plan's per-month equivalent: the store's own string when it has one, else the
/// amount divided by twelve and rounded up to the cent (never shown cheaper than it is).
String? perMonthEquivalent(BillingPlan plan, {String? locale}) {
  if (plan.period != PlanPeriod.annual) return null;
  if (plan.pricePerMonth case final s? when s.isNotEmpty) return s;
  final a = plan.amount;
  final c = plan.currencyCode;
  if (a == null || c == null || a <= 0) return null;
  final monthly = (a / 12 * 100).ceil() / 100;
  return NumberFormat.simpleCurrency(name: c, locale: locale).format(monthly);
}

class BillingStatus {
  const BillingStatus({
    required this.active,
    this.period,
    this.tier = PlanTier.premium,
    this.expiresAt,
    this.managementUrl,
    this.willRenew = false,
  });
  static const BillingStatus none = BillingStatus(active: false);
  final bool active;
  final PlanPeriod? period;

  /// Families when the active purchase is a Liso Families subscription.
  final PlanTier tier;
  final DateTime? expiresAt;
  final String? managementUrl;
  final bool willRenew;
}

class BillingCancelled implements Exception {
  const BillingCancelled();
}

abstract interface class BillingService {
  bool get isMock;
  Future<List<BillingPlan>> plans();
  Future<BillingStatus> status();

  /// Buys [plan]. [reason] is the paywall reason (PLAN §10.2 attribution, no analytics):
  /// store purchases record it as the RevenueCat attribute `paywall_reason`.
  Future<BillingStatus> purchase(BillingPlan plan, {String? reason});
  Future<BillingStatus> restore();
}

/// RevenueCat on iOS, Android and the Mac App Store. App user ID = v2 `account_id` (PLAN §10).
/// The server stays the entitlement source of truth; this status is a client-side hint.
class RevenueCatBilling implements BillingService {
  RevenueCatBilling({required this.apiKey, required this.accountId});
  final String apiKey;
  final String accountId;

  static bool _configured = false;

  @override
  bool get isMock => false;

  Future<void> _ready() async {
    if (!_configured) {
      await rc.Purchases.configure(
        rc.PurchasesConfiguration(apiKey)..appUserID = accountId,
      );
      _configured = true;
    } else {
      final info = await rc.Purchases.getCustomerInfo();
      if (info.originalAppUserId != accountId) {
        await rc.Purchases.logIn(accountId);
      }
    }
  }

  static PlanPeriod? _period(rc.PackageType t) => switch (t) {
    rc.PackageType.monthly => PlanPeriod.monthly,
    rc.PackageType.annual => PlanPeriod.annual,
    rc.PackageType.lifetime => PlanPeriod.lifetime,
    _ => null,
  };

  /// Whether a store test (sandbox) purchase counts. True in every build: App Review buys in
  /// the sandbox against the production app, and the production server accepts sandbox
  /// purchases (`REVENUECAT_ALLOW_SANDBOX`), so a reviewer's purchase must unlock Premium.
  /// Only the developer's sandbox accounts and invited TestFlight testers can make them.
  @visibleForTesting
  static bool countsSandbox = true;

  BillingStatus _status(rc.CustomerInfo info) {
    rc.EntitlementInfo? pick(String id) {
      final e = info.entitlements.active[id];
      return e == null || (e.isSandbox && !countsSandbox) ? null : e;
    }

    final e = pick(cloudEntitlementId) ?? pick(familiesEntitlementId);
    if (e == null) {
      return BillingStatus(active: false, managementUrl: info.managementURL);
    }
    final id = e.productIdentifier.toLowerCase();
    return BillingStatus(
      active: true,
      tier: id.startsWith(familiesProductPrefix)
          ? PlanTier.families
          : PlanTier.premium,
      period: id.contains('lifetime')
          ? PlanPeriod.lifetime
          : id.contains('annual') || id.contains('year')
          ? PlanPeriod.annual
          : PlanPeriod.monthly,
      expiresAt: e.expirationDate == null
          ? null
          : DateTime.tryParse(e.expirationDate!),
      managementUrl: info.managementURL,
      willRenew: e.willRenew,
    );
  }

  /// Premium packages from the current offering, Liso Families from the `families` offering
  /// (or any package whose product is `liso.families.*`). Families has no lifetime.
  @override
  Future<List<BillingPlan>> plans() async {
    await _ready();
    final offerings = await rc.Purchases.getOfferings();
    final o = offerings.current;
    final fam = offerings.all[familiesOfferingId];
    if (o == null && fam == null) return const [];
    final seen = <String>{};
    final packages = [
      for (final p in [
        ...?o?.availablePackages,
        if (fam != null && fam.identifier != o?.identifier)
          ...fam.availablePackages,
      ])
        if (_period(p.packageType) case final period?)
          if (seen.add(p.storeProduct.identifier))
            if (_tier(p.storeProduct.identifier) != PlanTier.families ||
                period != PlanPeriod.lifetime)
              (p, period),
    ];
    final ineligible = await _ineligibleForTrial([
      for (final (p, _) in packages)
        if (p.storeProduct.introductoryPrice != null) p.storeProduct.identifier,
    ]);
    return [
      for (final (p, period) in packages)
        BillingPlan(
          id: p.storeProduct.identifier,
          period: period,
          tier: _tier(p.storeProduct.identifier),
          price: p.storeProduct.priceString,
          trialDays: ineligible.contains(p.storeProduct.identifier)
              ? 0
              : _trialDays(p.storeProduct.introductoryPrice),
          amount: p.storeProduct.price,
          currencyCode: p.storeProduct.currencyCode,
          pricePerMonth: period == PlanPeriod.annual
              ? p.storeProduct.pricePerMonthString
              : null,
          native: p,
        ),
    ];
  }

  static PlanTier _tier(String productId) =>
      productId.toLowerCase().startsWith(familiesProductPrefix)
      ? PlanTier.families
      : PlanTier.premium;

  /// Apple lists an introductory offer even to buyers who already used it; ask the store so
  /// the paywall never promises a trial the buyer won't get. (Google Play only returns offers
  /// the buyer is eligible for.) Unknown eligibility keeps the offer.
  static Future<Set<String>> _ineligibleForTrial(List<String> ids) async {
    if (ids.isEmpty || defaultTargetPlatform == TargetPlatform.android) {
      return const {};
    }
    try {
      final r = await rc.Purchases.checkTrialOrIntroductoryPriceEligibility(
        ids,
      );
      return {
        for (final e in r.entries)
          if (e.value.status ==
              rc.IntroEligibilityStatus.introEligibilityStatusIneligible)
            e.key,
      };
    } on PlatformException {
      return const {};
    }
  }

  static int _trialDays(rc.IntroductoryPrice? p) {
    if (p == null || p.price != 0) return 0;
    return switch (p.periodUnit) {
      rc.PeriodUnit.day => p.periodNumberOfUnits,
      rc.PeriodUnit.week => p.periodNumberOfUnits * 7,
      rc.PeriodUnit.month => p.periodNumberOfUnits * 30,
      _ => 0,
    };
  }

  @override
  Future<BillingStatus> status() async {
    await _ready();
    return _status(await rc.Purchases.getCustomerInfo());
  }

  @override
  Future<BillingStatus> purchase(BillingPlan plan, {String? reason}) async {
    await _ready();
    final pkg = plan.native;
    if (pkg is! rc.Package) throw StateError('plan has no store package');
    if (reason != null) {
      try {
        await rc.Purchases.setAttributes({'paywall_reason': reason});
      } on Object catch (_) {
        // Attribution only: never block a purchase on it.
      }
    }
    try {
      final r = await BackgroundLockSuppressor.run(
        () => rc.Purchases.purchase(rc.PurchaseParams.package(pkg)),
      );
      return _status(r.customerInfo);
    } on PlatformException catch (e) {
      if (rc.PurchasesErrorHelper.getErrorCode(e) ==
          rc.PurchasesErrorCode.purchaseCancelledError) {
        throw const BillingCancelled();
      }
      rethrow;
    }
  }

  @override
  Future<BillingStatus> restore() async {
    await _ready();
    return _status(
      await BackgroundLockSuppressor.run(rc.Purchases.restorePurchases),
    );
  }
}

/// Opens [url] outside the app (the system browser).
typedef UrlOpener = Future<bool> Function(Uri url);

Future<bool> _openInBrowser(Uri url) =>
    launchUrl(url, mode: LaunchMode.externalApplication);

/// Billing that finishes in the system browser: the paywall opens the checkout, shows a
/// "finish checkout in your browser" state and polls [BillingService.status] itself, so the
/// buyer can re-check or cancel while they pay.
abstract interface class BrowserCheckout {
  /// Creates a checkout session and opens it in the browser. Throws [BillingCancelled] when
  /// the browser could not be opened. [reason] is the paywall reason (PLAN §10.2), sent with
  /// the checkout so the server can count which prompt led to the purchase.
  Future<void> openCheckout(BillingPlan plan, {String? reason});

  /// A hosted page to manage or cancel a web subscription, or null when there is none.
  Future<Uri?> manageUrl();

  Duration get pollInterval;
  Duration get pollTimeout;
}

/// Web checkout for official builds on platforms without store billing (Windows, Linux, web).
/// The hosted Liso Cloud server creates a Dodo Payments checkout session
/// (`POST /cloud/v1/billing/checkout`); the app opens it in the browser and polls
/// `GET /cloud/v1/entitlements` until the payment webhook activates the plan. Only HTTP calls:
/// the open client never imports the closed cloud code.
class WebCheckoutBilling implements BillingService, BrowserCheckout {
  WebCheckoutBilling({
    required this.api,
    UrlOpener? openUrl,
    this.pollInterval = const Duration(seconds: 3),
    this.pollTimeout = const Duration(minutes: 10),
    DateTime Function()? now,
  }) : _openUrl = openUrl ?? _openInBrowser,
       _now = now ?? DateTime.now;

  static const String checkoutPath = '/cloud/v1/billing/checkout';
  static const String entitlementsPath = '/cloud/v1/entitlements';
  static const String portalPath = '/cloud/v1/billing/portal';

  final ApiClient api;
  final UrlOpener _openUrl;
  @override
  final Duration pollInterval;
  @override
  final Duration pollTimeout;
  final DateTime Function() _now;

  @override
  bool get isMock => false;

  /// Prices are shown on the checkout page (they depend on the buyer's country and tax).
  @override
  Future<List<BillingPlan>> plans() async => const [
    BillingPlan(id: 'pro_monthly', period: PlanPeriod.monthly, price: ''),
    BillingPlan(id: 'pro_annual', period: PlanPeriod.annual, price: ''),
    BillingPlan(id: 'lifetime', period: PlanPeriod.lifetime, price: ''),
    BillingPlan(
      id: 'families_monthly',
      period: PlanPeriod.monthly,
      tier: PlanTier.families,
      price: '',
    ),
    BillingPlan(
      id: 'families_annual',
      period: PlanPeriod.annual,
      tier: PlanTier.families,
      price: '',
    ),
  ];

  @override
  Future<BillingStatus> status() async {
    final e = await api.extensionJson('GET', entitlementsPath);
    // A Liso Families member has Premium through the organizer but bought nothing; so does a
    // gift code (and a checkout poll must not mistake it for the purchase).
    if (e['source'] == 'family' || e['gift'] == true) return BillingStatus.none;
    final plan = e['plan'];
    final exp = e['expires_at'];
    final expiresAt = exp is int
        ? DateTime.fromMillisecondsSinceEpoch(exp)
        : null;
    if (plan == 'lifetime') {
      return const BillingStatus(active: true, period: PlanPeriod.lifetime);
    }
    if (plan != 'pro' && plan != 'families') return BillingStatus.none;
    final annual =
        expiresAt != null && expiresAt.difference(_now()).inDays > 40;
    return BillingStatus(
      active: true,
      period: annual ? PlanPeriod.annual : PlanPeriod.monthly,
      tier: plan == 'families' ? PlanTier.families : PlanTier.premium,
      expiresAt: expiresAt,
      willRenew: e['source'] == 'dodo' || e['source'] == 'revenuecat',
    );
  }

  @override
  Future<void> openCheckout(BillingPlan plan, {String? reason}) async {
    final r = await api.extensionJson(
      'POST',
      checkoutPath,
      body: {'plan': plan.id, 'reason': ?reason},
    );
    final url = Uri.tryParse(r['checkout_url'] as String? ?? '');
    if (url == null || url.scheme != 'https') {
      throw const LisoSdkException('the server did not return a checkout link');
    }
    if (!await _openUrl(url)) throw const BillingCancelled();
  }

  @override
  Future<Uri?> manageUrl() async {
    final r = await api.extensionJson('POST', portalPath);
    final url = Uri.tryParse(r['link'] as String? ?? '');
    return url != null && url.scheme == 'https' ? url : null;
  }

  @override
  Future<BillingStatus> purchase(BillingPlan plan, {String? reason}) async {
    await openCheckout(plan, reason: reason);
    final end = _now().add(pollTimeout);
    while (_now().isBefore(end)) {
      await Future<void>.delayed(pollInterval);
      final s = await status();
      if (s.active) return s;
    }
    return status();
  }

  @override
  Future<BillingStatus> restore() => status();
}

// MOCK: in-memory billing, only in debug builds started with LISO_MOCK_BILLING=true (UI work).
// Prices mirror the real catalog (no store trial: the server gives 14 days); purchases only flip local state and never contact a provider.
class MockBilling implements BillingService {
  BillingStatus _status = BillingStatus.none;

  @override
  bool get isMock => true;

  @override
  Future<List<BillingPlan>> plans() async => const [
    BillingPlan(
      id: 'mock.monthly',
      period: PlanPeriod.monthly,
      price: r'$2.99',
      amount: 2.99,
      currencyCode: 'USD',
    ),
    BillingPlan(
      id: 'mock.annual',
      period: PlanPeriod.annual,
      price: r'$19.99',
      amount: 19.99,
      currencyCode: 'USD',
    ),
    BillingPlan(
      id: 'mock.lifetime',
      period: PlanPeriod.lifetime,
      price: r'$99.00',
      amount: 99,
      currencyCode: 'USD',
    ),
    BillingPlan(
      id: 'mock.families.monthly',
      period: PlanPeriod.monthly,
      tier: PlanTier.families,
      price: r'$3.99',
      amount: 3.99,
      currencyCode: 'USD',
    ),
    BillingPlan(
      id: 'mock.families.annual',
      period: PlanPeriod.annual,
      tier: PlanTier.families,
      price: r'$39.99',
      amount: 39.99,
      currencyCode: 'USD',
    ),
  ];

  @override
  Future<BillingStatus> status() async => _status;

  @override
  Future<BillingStatus> purchase(BillingPlan plan, {String? reason}) async =>
      _status = BillingStatus(
        active: true,
        period: plan.period,
        tier: plan.tier,
        willRenew: plan.period != PlanPeriod.lifetime,
        expiresAt: switch (plan.period) {
          PlanPeriod.monthly => DateTime.now().add(const Duration(days: 30)),
          PlanPeriod.annual => DateTime.now().add(const Duration(days: 365)),
          PlanPeriod.lifetime => null,
        },
      );

  @override
  Future<BillingStatus> restore() async => _status;
}

/// Store billing (RevenueCat): iOS, macOS and Google Play Android. The Android `foss` build has
/// no Play Billing and buys on the web checkout like Windows and Linux.
bool get _storeBillingPlatform =>
    !kIsWeb &&
    !isFossAndroid &&
    (defaultTargetPlatform == TargetPlatform.iOS ||
        defaultTargetPlatform == TargetPlatform.android ||
        defaultTargetPlatform == TargetPlatform.macOS);

/// Null when billing must not be shown (not official, not Liso Cloud, or locked).
final billingProvider = Provider<BillingService?>((ref) {
  final config = ref.watch(appConfigProvider);
  final liso = ref.watch(lisoOrNullProvider);
  ref.watch(lisoStateProvider);
  if (!cloudBillingVisible(config, ref.watch(serverModeProvider), liso) ||
      !liso!.isUnlocked) {
    return null;
  }
  if (config.mockBilling) return MockBilling();
  final key = defaultTargetPlatform == TargetPlatform.android
      ? config.revenueCatAndroid
      : config.revenueCatApple;
  if (_storeBillingPlatform) {
    // Store builds must use store billing; without a key billing stays hidden.
    return key.isEmpty
        ? null
        : RevenueCatBilling(apiKey: key, accountId: liso.accountId);
  }
  final api = liso.api;
  return api == null ? null : WebCheckoutBilling(api: api);
});

/// No automatic retry: a failed status check shows its error with a retry button instead of
/// re-requesting the server in the background (Riverpod retries failed providers by default).
final billingStatusProvider = FutureProvider.autoDispose<BillingStatus>((
  ref,
) async {
  final b = ref.watch(billingProvider);
  return b == null ? BillingStatus.none : b.status();
}, retry: (_, _) => null);
