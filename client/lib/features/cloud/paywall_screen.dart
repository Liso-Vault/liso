// SPDX-License-Identifier: AGPL-3.0-only
import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:liso_sdk/liso_sdk.dart';
import 'package:material_ui/material_ui.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:purchases_flutter/purchases_flutter.dart' as rc;

import '../../l10n/l10n.dart';
import '../../ui/segmented.dart';
import '../../ui/display_text.dart';
import '../../ui/snack.dart';
import '../../ui/theme.dart';
import '../../ui/widgets.dart';
import '../../ui/humane_time.dart';
import 'billing.dart';
import 'cloud_plan.dart';
import 'gifts.dart';
import 'paywall_widgets.dart';
import '../../ui/insets.dart';

/// Width from which the paywall shows hero and benefits beside the plans.
const double paywallTwoColumnWidth = 760;

/// Liso Cloud paywall: monthly, annual (preselected) and lifetime, with the store's real
/// prices, an honest trial timeline only when the store offers a trial, restore, and the
/// renewal terms. Also shows the current plan instead of selling when one is active, the
/// browser-checkout wait on web and desktop, and a success screen after buying.
class PaywallScreen extends ConsumerStatefulWidget {
  const PaywallScreen({super.key, this.reason});

  /// Why it was opened (a quota error, the trial banner); also read from `?reason=`.
  final PaywallReason? reason;

  @override
  ConsumerState<PaywallScreen> createState() => _PaywallScreenState();
}

class _PaywallScreenState extends ConsumerState<PaywallScreen>
    with SingleTickerProviderStateMixin {
  late final AnimationController _entrance = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 300),
  );

  List<BillingPlan> _plans = const [];
  BillingPlan? _selected;

  /// Premium (one account) or Liso Families (up to 6); `?plan=families` opens on Families.
  PlanTier _tier = PlanTier.premium;
  BillingStatus? _status;
  Object? _loadError;
  bool _loading = true;
  bool _busy = false;
  bool _restoring = false;
  bool _success = false;
  PaywallReason? _routeReason;
  bool _depsReady = false;

  /// Browser checkout in progress (web, Windows, Linux).
  BillingPlan? _checkoutPlan;
  Timer? _poll;
  DateTime? _pollEnd;
  bool _checking = false;

  /// Set for silent polls too, so a slow poll and a manual check never overlap.
  bool _checkInFlight = false;

  PaywallReason? get _reason => widget.reason ?? _routeReason;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_depsReady) return;
    _depsReady = true;
    try {
      final query = GoRouterState.of(context).uri.queryParameters;
      _routeReason = PaywallReason.parse(query['reason']);
      if (query['plan'] == 'families') _tier = PlanTier.families;
    } on Object catch (_) {
      // Shown outside the router (tests, a dialog): no query to read.
    }
    precacheImage(
      AssetImage(PaywallAssets.hero(Theme.of(context).brightness)),
      context,
      onError: (_, _) {},
    );
  }

  @override
  void dispose() {
    _poll?.cancel();
    _entrance.dispose();
    super.dispose();
  }

  void _playEntrance() {
    if (MediaQuery.disableAnimationsOf(context)) {
      _entrance.value = 1;
    } else {
      _entrance.forward(from: 0);
    }
  }

  Future<void> _load() async {
    final b = ref.read(billingProvider);
    if (b == null) return;
    setState(() {
      _loading = true;
      _loadError = null;
    });
    try {
      final status = b.status().then<BillingStatus?>(
        (s) => s,
        onError: (Object _) => null,
      );
      final plans = await b.plans();
      final s = await status;
      if (!mounted) return;
      setState(() {
        _plans = _ordered(plans);
        _status = s;
        if (!_hasTier(PlanTier.families)) _tier = PlanTier.premium;
        _selected = _defaultFor(_tier);
        _loading = false;
      });
    } on Object catch (e) {
      if (!mounted) return;
      setState(() {
        _loadError = e;
        _loading = false;
      });
    }
    if (mounted) _playEntrance();
  }

  bool _hasTier(PlanTier tier) => _plans.any((p) => p.tier == tier);

  /// The plans of the chosen tier (Premium or Liso Families).
  List<BillingPlan> get _visiblePlans => [
    for (final p in _plans)
      if (p.tier == _tier) p,
  ];

  BillingPlan? _defaultFor(PlanTier tier) {
    final list = [
      for (final p in _plans)
        if (p.tier == tier) p,
    ];
    return list.where((p) => p.period == PlanPeriod.annual).firstOrNull ??
        list.firstOrNull;
  }

  void _pickTier(PlanTier tier) {
    if (tier == _tier) return;
    HapticFeedback.selectionClick();
    setState(() {
      _tier = tier;
      _selected = _defaultFor(tier);
    });
  }

  /// Annual first (the preselected plan), then monthly, then lifetime.
  static List<BillingPlan> _ordered(List<BillingPlan> plans) {
    int rank(PlanPeriod p) => switch (p) {
      PlanPeriod.annual => 0,
      PlanPeriod.monthly => 1,
      PlanPeriod.lifetime => 2,
    };
    return [...plans]..sort((a, b) => rank(a.period) - rank(b.period));
  }

  void _refreshPlanProviders() {
    ref
      ..invalidate(billingStatusProvider)
      ..invalidate(cloudPlanProvider);
  }

  void _activated(BillingStatus s) {
    _stopPolling();
    _refreshPlanProviders();
    if (!mounted) return;
    HapticFeedback.mediumImpact();
    setState(() {
      _status = s;
      _checkoutPlan = null;
      _success = true;
    });
  }

  Future<void> _buy() async {
    final b = ref.read(billingProvider);
    final plan = _selected;
    if (b == null || plan == null || _busy) return;
    setState(() => _busy = true);
    try {
      if (b is BrowserCheckout) {
        await (b as BrowserCheckout).openCheckout(
          plan,
          reason: _reason?.name ?? 'direct',
        );
        if (mounted) setState(() => _checkoutPlan = plan);
        _startPolling(b);
        return;
      }
      final s = await b.purchase(plan, reason: _reason?.name ?? 'direct');
      if (s.active) {
        _activated(s);
      } else if (mounted) {
        // Store purchases can wait for approval (Ask to Buy, pending payment).
        showSnack(context, t('purchase_pending'));
      }
    } on BillingCancelled {
      // The buyer closed the store sheet: nothing to say.
    } on Object catch (e) {
      if (mounted && !_isStoreCancel(e)) {
        showSnack(context, t('paywall_purchase_failed'), kind: SnackKind.error);
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  static bool _isStoreCancel(Object e) =>
      e is PlatformException &&
      rc.PurchasesErrorHelper.getErrorCode(e) ==
          rc.PurchasesErrorCode.purchaseCancelledError;

  void _startPolling(BillingService b) {
    final checkout = b as BrowserCheckout;
    _poll?.cancel();
    _pollEnd = DateTime.now().add(checkout.pollTimeout);
    _poll = Timer.periodic(checkout.pollInterval, (_) {
      if (DateTime.now().isAfter(_pollEnd!)) {
        _stopPolling();
        return;
      }
      _check(silent: true);
    });
  }

  void _stopPolling() {
    _poll?.cancel();
    _poll = null;
  }

  Future<void> _check({required bool silent}) async {
    final b = ref.read(billingProvider);
    if (b == null || _checking || _checkInFlight) return;
    _checkInFlight = true;
    if (!silent) setState(() => _checking = true);
    try {
      final s = await b.status();
      if (s.active) {
        _activated(s);
      } else if (!silent && mounted) {
        showSnack(context, t('checkout_not_yet'));
      }
    } on Object catch (e) {
      if (!silent && mounted) showError(context, e);
    } finally {
      _checkInFlight = false;
      if (mounted && !silent) setState(() => _checking = false);
    }
  }

  void _cancelCheckout() {
    _stopPolling();
    setState(() => _checkoutPlan = null);
  }

  Future<void> _restore() async {
    final b = ref.read(billingProvider);
    if (b == null || _restoring) return;
    setState(() => _restoring = true);
    try {
      final s = await b.restore();
      _refreshPlanProviders();
      if (!mounted) return;
      if (s.active) {
        setState(() => _status = s);
        showSnack(context, t('purchases_restored'), kind: SnackKind.success);
      } else {
        showSnack(context, t('paywall_restore_none'));
      }
    } on Object catch (e) {
      if (mounted) showError(context, e);
    } finally {
      if (mounted) setState(() => _restoring = false);
    }
  }

  void _close() {
    final nav = Navigator.of(context);
    if (nav.canPop()) {
      nav.pop();
    } else {
      GoRouter.maybeOf(context)?.go('/vault');
    }
  }

  void _leaveTo(String location) {
    final router = GoRouter.maybeOf(context);
    if (router != null) {
      router.go(location);
    } else {
      _close();
    }
  }

  @override
  Widget build(BuildContext context) {
    final billing = ref.watch(billingProvider);
    if (billing == null) {
      return Scaffold(
        appBar: AppBar(),
        body: EmptyState(
          icon: Symbols.cloud_off_rounded,
          title: t('cloud_unavailable'),
        ),
      );
    }
    final cloud = ref.watch(cloudPlanProvider).value;
    final Widget body;
    if (_success) {
      body = _SuccessView(onStart: () => _leaveTo('/vault'));
    } else if (cloud?.viaFamily == true && _status?.active != true) {
      body = _FamilyMemberView(
        organizerLisoId: cloud?.family?.organizerLisoId,
        onViewFamily: () => _leaveTo(familyLocation(context)),
      );
    } else if (_checkoutPlan != null) {
      body = _CheckoutWaitingView(
        checking: _checking,
        onCompleted: () => _check(silent: false),
        onReopen: _busy ? null : _buy,
        onCancel: _cancelCheckout,
      );
    } else if ((_status?.active == true || cloud?.paid == true) &&
        !_giftOffer(cloud)) {
      body = _SubscribedView(
        billing: billing,
        status: _status,
        reason: _reason,
        families:
            _status?.tier == PlanTier.families || cloud?.plan == 'families',
        onViewPlan: () => _leaveTo(cloudAccountLocation(context)),
        onViewFamily: () => _leaveTo(familyLocation(context)),
      );
    } else {
      body = _offer(billing, cloud);
    }
    return Scaffold(
      body: Stack(
        children: [
          Positioned.fill(child: body),
          if (!_success)
            PositionedDirectional(
              top: MediaQuery.paddingOf(context).top + 8,
              start: 12,
              child: IconButton.filledTonal(
                key: const Key('paywall.close'),
                tooltip: t('close'),
                icon: const Icon(Symbols.close_rounded),
                onPressed: _close,
              ),
            ),
        ],
      ),
    );
  }

  // ------------------------------------------------------------------ the offer

  /// An active gift that isn't Lifetime and has no renewing subscription beside it: the paywall
  /// still sells (higher plans, or keeping the plan when it ends) instead of "subscribed".
  bool _giftOffer(CloudPlanInfo? cloud) =>
      cloud != null &&
      cloud.gift &&
      cloud.plan != 'lifetime' &&
      cloud.expiresAt != null &&
      _status?.willRenew != true;

  /// Whether the active gift already covers [p] (§7.4): Premium covers the Premium
  /// subscriptions, Liso Families covers every subscription. Lifetime is always higher.
  bool _giftCovers(BillingPlan p, CloudPlanInfo? cloud) =>
      _giftOffer(cloud) &&
      p.period != PlanPeriod.lifetime &&
      (cloud!.plan == 'families' || p.tier == PlanTier.premium);

  /// A covered plan can't be bought while the gift lasts, except in its last 7 days, when the
  /// ending banner's Keep Premium leads here to keep the plan going.
  bool _giftBlocks(BillingPlan? p, CloudPlanInfo? cloud) =>
      p != null &&
      _giftCovers(p, cloud) &&
      giftDaysLeft(cloud, DateTime.now()) == null;

  Widget _offer(BillingService billing, CloudPlanInfo? cloud) {
    final store = billingStoreOf(billing);
    final daysLeft = cloud?.trialDaysLeft(DateTime.now());
    return LayoutBuilder(
      builder: (context, box) {
        final wide = box.maxWidth >= paywallTwoColumnWidth;
        final short = box.maxHeight < 560;
        final intro = _intro(daysLeft, wide: wide);
        final benefits = _benefits();
        final plans = _planSection(store);
        if (wide) {
          return _WideLayout(
            hero: _Hero(height: short ? 180 : 300),
            intro: intro,
            benefits: benefits,
            plans: plans,
            cta: _cta(store, compact: false),
            footer: _footer(store),
            animation: _entrance,
          );
        }
        final heroHeight = short
            ? 0.0
            : ((box.maxWidth - 40) * 0.45).clamp(120.0, 200.0);
        var i = 0;
        Widget step(Widget w) =>
            Entrance(animation: _entrance, index: i++, child: w);
        return Column(
          children: [
            Expanded(
              child: ListView(
                key: const Key('paywall.scroll'),
                padding: EdgeInsets.only(
                  top:
                      MediaQuery.paddingOf(context).top +
                      (heroHeight == 0 ? 60 : 64),
                  bottom: 24,
                ),
                children: [
                  if (heroHeight > 0)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
                      child: _Hero(height: heroHeight),
                    ),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 20),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        // Prices come right after the title so nobody scrolls to find
                        // them; the benefits and the comparison table follow.
                        step(intro),
                        const SizedBox(height: 20),
                        step(plans),
                        const SizedBox(height: 24),
                        step(benefits),
                        const SizedBox(height: 24),
                        step(const TrustStrip()),
                        const SizedBox(height: 20),
                        step(_footer(store)),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            if (_loadError == null) _cta(store, compact: short),
          ],
        );
      },
    );
  }

  Widget _intro(int? daysLeft, {required bool wide}) {
    final theme = Theme.of(context);
    final reason = _reason;
    final billing = ref.read(billingProvider);
    return Column(
      crossAxisAlignment: wide
          ? CrossAxisAlignment.start
          : CrossAxisAlignment.center,
      children: [
        if (billing?.isMock == true) ...[
          InfoPill(
            icon: Symbols.science_rounded,
            label: t('billing_mock_notice'),
          ),
          const SizedBox(height: 12),
        ],
        if (reason != null && !paywallReasonSilent(reason)) ...[
          InfoPill(
            key: const Key('paywall.reason'),
            icon: Symbols.info_rounded,
            label: t(paywallReasonKey(reason)),
            strong: true,
          ),
          const SizedBox(height: 12),
        ],
        if (daysLeft != null) ...[
          InfoPill(
            key: const Key('paywall.trial_left'),
            icon: Symbols.hourglass_top_rounded,
            label: tp('paywall_trial_days_left', daysLeft),
            strong: reason == null,
          ),
          const SizedBox(height: 12),
        ],
        Semantics(
          header: true,
          child: Text(
            t('paywall_premium_title'),
            textAlign: wide ? TextAlign.start : TextAlign.center,
            style:
                (wide
                        ? theme.textTheme.headlineMedium
                        : theme.textTheme.headlineSmall)
                    ?.copyWith(height: 1.15),
          ),
        ),
        const SizedBox(height: 8),
        Text(
          t('paywall_premium_subtitle'),
          textAlign: wide ? TextAlign.start : TextAlign.center,
          style: theme.textTheme.bodyLarge?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
      ],
    );
  }

  /// What Premium adds over Free (sync itself is free, so it is not listed), then the table.
  /// On Liso Families, the family row comes first and the table compares Free with Families.
  Widget _benefits() => Column(
    children: [
      if (_tier == PlanTier.families)
        BenefitRow(
          key: const Key('paywall.families_benefit'),
          asset: PaywallAssets.share,
          icon: Symbols.family_restroom_rounded,
          title: t('paywall_families_benefit_title'),
          body: t('paywall_families_benefit_desc'),
        ),
      for (final (asset, icon, key) in const [
        (PaywallAssets.devices, Symbols.pin_rounded, 'totp'),
        (PaywallAssets.history, Symbols.ecg_heart_rounded, 'health'),
        (PaywallAssets.files, Symbols.folder_rounded, 'storage'),
        (PaywallAssets.share, Symbols.group_rounded, 'members'),
        (PaywallAssets.share, Symbols.emergency_home_rounded, 'emergency'),
        (PaywallAssets.support, Symbols.support_agent_rounded, 'support'),
      ])
        BenefitRow(
          asset: asset,
          icon: icon,
          title: t('paywall_benefit_${key}_title'),
          body: t('paywall_benefit_${key}_desc'),
        ),
      const SizedBox(height: 12),
      PlanComparisonTable(families: _tier == PlanTier.families),
    ],
  );

  Widget _planSection(BillingStore store) {
    final theme = Theme.of(context);
    final Widget content;
    if (_loading) {
      content = Column(
        key: const Key('paywall.loading'),
        children: [
          for (var i = 0; i < 3; i++) ...[
            if (i > 0) const SizedBox(height: 12),
            Skeleton(height: i == 0 ? 92 : 72, radius: 20),
          ],
        ],
      );
    } else if (_loadError != null || _visiblePlans.isEmpty) {
      content = _Unavailable(error: _loadError, onRetry: _load);
    } else {
      final visible = _visiblePlans;
      final families = _tier == PlanTier.families;
      final savings = annualSavingsPercent(visible);
      final locale = Localizations.maybeLocaleOf(context)?.toLanguageTag();
      final cloud = ref.watch(cloudPlanProvider).value;
      final giftUntil = cloud?.expiresAt;
      content = Column(
        key: ValueKey(_tier),
        children: [
          for (final (i, p) in visible.indexed) ...[
            if (i > 0) const SizedBox(height: 12),
            PlanCard(
              key: Key(
                families
                    ? 'paywall.families.${p.period.name}'
                    : 'paywall.${p.period.name}',
              ),
              title: planLabel(p.period),
              badge: p.period == PlanPeriod.annual && savings != null
                  ? t('paywall_save_percent', args: {'percent': '$savings'})
                  : null,
              lines: [
                if (p.price.isNotEmpty) _periodPrice(p),
                if (p.period == PlanPeriod.annual)
                  if (perMonthEquivalent(p, locale: locale) case final m?)
                    t('paywall_per_month_billed_yearly', args: {'price': m}),
                if (p.period == PlanPeriod.lifetime) t('paywall_lifetime_desc'),
                if (families) t('paywall_families_plan_desc'),
              ],
              highlight: _giftCovers(p, cloud) && giftUntil != null
                  ? t(
                      'gift_paywall_have_until',
                      args: {'date': dateWithYear(giftUntil)},
                    )
                  : p.trialDays > 0
                  ? tp('free_trial_days', p.trialDays)
                  : null,
              selected: identical(p, _selected),
              onTap: _busy
                  ? null
                  : () {
                      HapticFeedback.selectionClick();
                      setState(() => _selected = p);
                    },
            ),
          ],
          if (_selected case final s?
              when s.trialDays > 0 && s.price.isNotEmpty) ...[
            const SizedBox(height: 20),
            TrialTimeline(trialDays: s.trialDays, priceAfter: _periodPrice(s)),
          ],
        ],
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Semantics(
          header: true,
          child: Text(
            t('paywall_choose_plan'),
            style: theme.textTheme.titleMedium,
          ),
        ),
        const SizedBox(height: 12),
        if (!_loading && _hasTier(PlanTier.families)) ...[
          Segmented<PlanTier>(
            key: const Key('paywall.tier'),
            segments: {
              PlanTier.premium: t('paywall_tier_premium'),
              PlanTier.families: t('paywall_tier_families'),
            },
            value: _tier,
            onChanged: _busy ? (_) {} : _pickTier,
          ),
          const SizedBox(height: 12),
        ],
        AnimatedSwitcher(
          duration: MediaQuery.disableAnimationsOf(context)
              ? Duration.zero
              : const Duration(milliseconds: 200),
          child: content,
        ),
      ],
    );
  }

  static String _periodPrice(BillingPlan p) => switch (p.period) {
    PlanPeriod.monthly => t('price_per_month', args: {'price': p.price}),
    PlanPeriod.annual => t('price_per_year', args: {'price': p.price}),
    PlanPeriod.lifetime => t('price_once', args: {'price': p.price}),
  };

  /// The exact action: the trial length, or the price and period.
  String _ctaLabel(BillingPlan? p) {
    if (p == null) return t('continue');
    if (p.price.isEmpty) return t('paywall_cta_checkout');
    if (p.trialDays > 0) return tp('paywall_cta_trial', p.trialDays);
    return p.period == PlanPeriod.lifetime
        ? t('paywall_cta_lifetime', args: {'price': p.price})
        : t('paywall_cta_subscribe', args: {'price': _periodPrice(p)});
  }

  String _ctaCaption(BillingPlan? p, BillingStore store) {
    if (p == null) return '';
    if (p.price.isEmpty) return t('paywall_checkout_caption');
    if (p.trialDays > 0) {
      return tp(
        'paywall_trial_then',
        p.trialDays,
        args: {'price': _periodPrice(p)},
      );
    }
    if (p.period == PlanPeriod.lifetime) return t('paywall_once_caption');
    return t('paywall_cancel_${store.name}');
  }

  Widget _cta(BillingStore store, {required bool compact}) {
    final theme = Theme.of(context);
    final p = _loading ? null : _selected;
    final cta = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        PaywallCta(
          label: _ctaLabel(p),
          busy: _busy,
          onPressed:
              p == null || _giftBlocks(p, ref.watch(cloudPlanProvider).value)
              ? null
              : _buy,
        ),
        if (!compact && p != null) ...[
          const SizedBox(height: 8),
          Text(
            _ctaCaption(p, store),
            key: const Key('paywall.caption'),
            textAlign: TextAlign.center,
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ],
      ],
    );
    return _StickyBar(child: cta);
  }

  Widget _footer(BillingStore store) {
    final theme = Theme.of(context);
    final small = theme.textTheme.bodySmall?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
    );
    Widget link(String label, VoidCallback? onTap, {Key? key}) => TextButton(
      key: key,
      style: TextButton.styleFrom(
        minimumSize: const Size(48, 44),
        padding: const EdgeInsets.symmetric(horizontal: 10),
        textStyle: theme.textTheme.labelLarge,
      ),
      onPressed: onTap,
      child: Text(label),
    );
    return Column(
      children: [
        Wrap(
          alignment: WrapAlignment.center,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            link(
              t('restore_purchases'),
              _restoring || _busy ? null : _restore,
              key: const Key('paywall.restore'),
            ),
            // Gift codes: web, Windows and Linux only, when the server allows them.
            if (giftEntryVisible(ref))
              link(
                t('gift_have_code'),
                () => GoRouter.maybeOf(context)?.push(giftRedeemPath),
                key: const Key('paywall.have_code'),
              ),
            link(t('terms_of_use'), () => openLegalLink(context, termsUrl)),
            link(t('privacy_policy'), () => openLegalLink(context, privacyUrl)),
          ],
        ),
        const SizedBox(height: 8),
        Text(
          t('paywall_cancel_${store.name}'),
          textAlign: TextAlign.center,
          style: small?.copyWith(fontWeight: FontWeight.w600),
        ),
        const SizedBox(height: 6),
        Text(
          t('paywall_legal_${store.name}'),
          key: const Key('paywall.legal'),
          textAlign: TextAlign.center,
          style: small,
        ),
      ],
    );
  }
}

/// The bottom action area: a surface strip above the home indicator on phones.
class _StickyBar extends StatelessWidget {
  const _StickyBar({required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final s = Theme.of(context).colorScheme;
    final inWide = context.findAncestorWidgetOfExactType<_WideLayout>() != null;
    if (inWide) return child;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: s.surface,
        border: Border(
          top: BorderSide(color: s.outlineVariant.withValues(alpha: 0.4)),
        ),
      ),
      child: SafeArea(
        top: false,
        minimum: const EdgeInsets.only(bottom: 12),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 0),
          child: Center(
            heightFactor: 1,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 560),
              child: child,
            ),
          ),
        ),
      ),
    );
  }
}

class _Hero extends StatelessWidget {
  const _Hero({required this.height});
  final double height;

  /// The artwork is opaque (its own background), so it sits in a rounded card.
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return PaywallArt(
      PaywallAssets.hero(theme.brightness),
      key: const Key('paywall.hero'),
      icon: Symbols.cloud_sync_rounded,
      height: height,
      width: double.infinity,
      radius: 28,
    );
  }
}

/// Tablets, desktops and the web: hero and benefits on the left, plans and the action on the
/// right, in a centred card.
class _WideLayout extends StatelessWidget {
  const _WideLayout({
    required this.hero,
    required this.intro,
    required this.benefits,
    required this.plans,
    required this.cta,
    required this.footer,
    required this.animation,
  });
  final Widget hero;
  final Widget intro;
  final Widget benefits;
  final Widget plans;
  final Widget cta;
  final Widget footer;
  final Animation<double> animation;

  @override
  Widget build(BuildContext context) {
    final s = Theme.of(context).colorScheme;
    var i = 0;
    Widget step(Widget w) =>
        Entrance(animation: animation, index: i++, child: w);
    return SingleChildScrollView(
      key: const Key('paywall.scroll'),
      padding: EdgeInsets.fromLTRB(
        24,
        MediaQuery.paddingOf(context).top + 64,
        24,
        bottomInset(context, extra: 32),
      ),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 1080),
          child: DecoratedBox(
            key: const Key('paywall.wide'),
            decoration: BoxDecoration(
              color: s.surfaceContainerLow,
              borderRadius: BorderRadius.circular(32),
              border: Border.all(
                color: s.outlineVariant.withValues(alpha: 0.4),
              ),
            ),
            child: Padding(
              padding: const EdgeInsets.all(28),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        step(hero),
                        const SizedBox(height: 24),
                        step(intro),
                        const SizedBox(height: 16),
                        step(benefits),
                        const SizedBox(height: 20),
                        step(const TrustStrip(center: false)),
                      ],
                    ),
                  ),
                  const SizedBox(width: 32),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        step(plans),
                        const SizedBox(height: 20),
                        step(cta),
                        const SizedBox(height: 16),
                        step(footer),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _Unavailable extends StatelessWidget {
  const _Unavailable({required this.error, required this.onRetry});
  final Object? error;
  final VoidCallback onRetry;

  static bool _offline(Object? e) {
    if (e is LisoNetworkException) return true;
    if (e is PlatformException) {
      return rc.PurchasesErrorHelper.getErrorCode(e) ==
          rc.PurchasesErrorCode.networkError;
    }
    final s = e?.toString() ?? '';
    return s.contains('SocketException') || s.contains('ClientException');
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final s = theme.colorScheme;
    final offline = _offline(error);
    return Container(
      key: const Key('paywall.unavailable'),
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: softFill(s),
        borderRadius: BorderRadius.circular(20),
      ),
      child: Column(
        children: [
          Icon(
            offline ? Symbols.wifi_off_rounded : Symbols.cloud_off_rounded,
            size: 36,
            color: s.onSurfaceVariant,
          ),
          const SizedBox(height: 10),
          Text(
            t(offline ? 'paywall_offline_title' : 'paywall_unavailable_title'),
            textAlign: TextAlign.center,
            style: theme.textTheme.titleMedium,
          ),
          const SizedBox(height: 4),
          Text(
            offline
                ? t('paywall_offline_body')
                : error == null
                ? t('no_plans_available')
                : describeError(error!),
            textAlign: TextAlign.center,
            style: theme.textTheme.bodyMedium?.copyWith(
              color: s.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 14),
          FilledButton.tonalIcon(
            key: const Key('paywall.retry'),
            onPressed: onRetry,
            icon: const Icon(Symbols.refresh_rounded),
            label: Text(t('retry')),
          ),
        ],
      ),
    );
  }
}

/// A centred message page (subscribed, checkout wait, success).
class _MessagePage extends StatelessWidget {
  const _MessagePage({
    required this.art,
    required this.title,
    required this.body,
    required this.actions,
    this.extra,
    super.key,
  });
  final Widget art;
  final String title;
  final String body;
  final Widget? extra;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Center(
      child: SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(
          24,
          MediaQuery.paddingOf(context).top + 64,
          24,
          MediaQuery.paddingOf(context).bottom + 24,
        ),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 480),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Center(child: art),
              const SizedBox(height: 24),
              Semantics(
                header: true,
                child: Text(
                  title,
                  textAlign: TextAlign.center,
                  style: theme.textTheme.headlineSmall,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                body,
                textAlign: TextAlign.center,
                style: theme.textTheme.bodyLarge?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
              if (extra != null) ...[const SizedBox(height: 16), extra!],
              const SizedBox(height: 28),
              for (final (i, a) in actions.indexed) ...[
                if (i > 0) const SizedBox(height: 10),
                a,
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _SubscribedView extends StatelessWidget {
  const _SubscribedView({
    required this.billing,
    required this.status,
    required this.reason,
    required this.onViewPlan,
    required this.onViewFamily,
    this.families = false,
  });
  final BillingService billing;
  final BillingStatus? status;
  final PaywallReason? reason;
  final VoidCallback onViewPlan;
  final VoidCallback onViewFamily;

  /// The active plan is Liso Families (this account is the organizer).
  final bool families;

  @override
  Widget build(BuildContext context) {
    final s = status;
    final period = s?.period;
    final date = s?.expiresAt;
    final lines = [
      if (families)
        period == null
            ? t('plan_families')
            : t('family_plan_active', args: {'plan': planLabel(period)})
      else if (period != null)
        t('cloud_plan_active', args: {'plan': planLabel(period)})
      else
        t('liso_cloud'),
      if (s?.active == true && date == null && period == PlanPeriod.lifetime)
        t('plan_lifetime_desc')
      else if (date != null)
        t(
          s!.willRenew ? 'renews_on' : 'expires_on',
          args: {
            'date': MaterialLocalizations.of(context).formatMediumDate(date),
          },
        ),
    ];
    return _MessagePage(
      key: const Key('paywall.subscribed'),
      art: const PaywallArt(
        PaywallAssets.success,
        icon: Symbols.verified_rounded,
        width: 160,
        height: 160,
        radius: 28,
      ),
      title: t('paywall_subscribed_title'),
      body: lines.join('\n'),
      extra: switch (reason) {
        PaywallReason.storage || PaywallReason.fileSize => InfoPill(
          icon: Symbols.info_rounded,
          label: t(
            reason == PaywallReason.storage
                ? 'paywall_reason_storage'
                : 'paywall_reason_file_size',
          ),
          strong: true,
        ),
        _ => null,
      },
      actions: [
        if (families)
          FilledButton(
            key: const Key('paywall.view_family'),
            onPressed: onViewFamily,
            child: Text(t('family_manage')),
          ),
        if (families)
          OutlinedButton(
            key: const Key('paywall.view_plan'),
            onPressed: onViewPlan,
            child: Text(t('paywall_view_plan')),
          )
        else
          FilledButton(
            key: const Key('paywall.view_plan'),
            onPressed: onViewPlan,
            child: Text(t('paywall_view_plan')),
          ),
        if (s?.period != PlanPeriod.lifetime)
          OutlinedButton(
            key: const Key('paywall.manage'),
            onPressed: () => manageSubscription(context, billing, s),
            child: Text(t('manage_subscription')),
          ),
      ],
    );
  }
}

/// A Liso Families member already has Premium through the organizer: nothing to buy here.
class _FamilyMemberView extends StatelessWidget {
  const _FamilyMemberView({
    required this.organizerLisoId,
    required this.onViewFamily,
  });
  final String? organizerLisoId;
  final VoidCallback onViewFamily;

  @override
  Widget build(BuildContext context) => _MessagePage(
    key: const Key('paywall.family_member'),
    art: const PaywallArt(
      PaywallAssets.share,
      icon: Symbols.family_restroom_rounded,
      width: 160,
      height: 160,
      radius: 28,
    ),
    title: t('paywall_family_member_title'),
    body: t(
      'family_member_title',
      args: {'id': displayLisoId(organizerLisoId.orPlaceholder())},
    ),
    actions: [
      FilledButton(
        key: const Key('paywall.view_family'),
        onPressed: onViewFamily,
        child: Text(t('family_manage')),
      ),
    ],
  );
}

class _CheckoutWaitingView extends StatelessWidget {
  const _CheckoutWaitingView({
    required this.checking,
    required this.onCompleted,
    required this.onReopen,
    required this.onCancel,
  });
  final bool checking;
  final VoidCallback onCompleted;
  final VoidCallback? onReopen;
  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final s = theme.colorScheme;
    return _MessagePage(
      key: const Key('paywall.checkout'),
      art: Container(
        width: 112,
        height: 112,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          gradient: brandGradient(s),
        ),
        child: Icon(
          Symbols.open_in_browser_rounded,
          size: 52,
          color: s.onPrimary,
        ),
      ),
      title: t('checkout_waiting_title'),
      body: t('checkout_waiting_body'),
      extra: Semantics(
        liveRegion: true,
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            const SizedBox.square(
              dimension: 16,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
            const SizedBox(width: 10),
            Flexible(
              child: Text(
                t('checkout_waiting_status'),
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: s.onSurfaceVariant,
                ),
              ),
            ),
          ],
        ),
      ),
      actions: [
        FilledButton(
          key: const Key('paywall.checkout_done'),
          onPressed: checking ? null : onCompleted,
          child: checking
              ? const SizedBox.square(
                  dimension: 20,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : Text(t('checkout_completed')),
        ),
        OutlinedButton(
          key: const Key('paywall.checkout_reopen'),
          onPressed: onReopen,
          child: Text(t('checkout_reopen')),
        ),
        TextButton(
          key: const Key('paywall.checkout_cancel'),
          onPressed: onCancel,
          child: Text(t('cancel')),
        ),
      ],
    );
  }
}

class _SuccessView extends StatelessWidget {
  const _SuccessView({required this.onStart});
  final VoidCallback onStart;

  @override
  Widget build(BuildContext context) {
    final s = Theme.of(context).colorScheme;
    final reduce = MediaQuery.disableAnimationsOf(context);
    final art = TweenAnimationBuilder<double>(
      tween: Tween(begin: reduce ? 1 : 0.8, end: 1),
      duration: reduce ? Duration.zero : const Duration(milliseconds: 280),
      curve: Curves.easeOutBack,
      builder: (_, v, child) => Transform.scale(
        scale: v,
        child: Opacity(
          opacity: ((v - 0.8) / 0.2).clamp(0.0, 1.0),
          child: child,
        ),
      ),
      child: DecoratedBox(
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(28),
          boxShadow: [
            BoxShadow(
              color: s.primary.withValues(alpha: 0.35),
              blurRadius: 64,
              spreadRadius: 4,
            ),
          ],
        ),
        child: const PaywallArt(
          PaywallAssets.success,
          icon: Symbols.check_circle_rounded,
          width: 200,
          height: 200,
          radius: 28,
        ),
      ),
    );
    return Stack(
      children: [
        const Positioned.fill(child: ConfettiBurst()),
        _MessagePage(
          key: const Key('paywall.success'),
          art: art,
          title: t('purchase_success'),
          body: t('paywall_success_body'),
          actions: [
            FilledButton(
              key: const Key('paywall.success_cta'),
              onPressed: onStart,
              child: Text(t('paywall_success_cta')),
            ),
          ],
        ),
      ],
    );
  }
}
