// SPDX-License-Identifier: AGPL-3.0-only
// Building blocks of the Liso Cloud paywall and plan page: artwork with fallbacks, plan cards,
// the trial timeline, the trust strip, the call to action and the success burst. Every motion
// here is short (≤300 ms, the confetti excepted) and off when the system asks for less motion.
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../l10n/l10n.dart';
import '../../ui/snack.dart';
import '../../ui/widgets.dart';
import '../../ui/theme.dart';
import 'billing.dart';

String planLabel(PlanPeriod p) => t('plan_${p.name}');

/// Original artwork for the paywall (textless, works on light and dark).
abstract final class PaywallAssets {
  static const String heroLight = 'assets/paywall/hero_light.webp';
  static const String heroDark = 'assets/paywall/hero_dark.webp';
  static const String sync = 'assets/paywall/feature_sync.webp';
  static const String files = 'assets/paywall/feature_files.webp';
  static const String share = 'assets/paywall/feature_share.webp';
  static const String history = 'assets/paywall/feature_history.webp';
  static const String devices = 'assets/paywall/feature_devices.webp';
  static const String support = 'assets/paywall/feature_support.webp';
  static const String success = 'assets/paywall/success.webp';
  static const String trialBadge = 'assets/paywall/trial_badge.webp';

  static String hero(Brightness b) =>
      b == Brightness.dark ? heroDark : heroLight;
}

/// Where the buyer pays, which decides the cancel and legal copy.
enum BillingStore { apple, google, web }

BillingStore billingStoreOf(BillingService b) {
  if (b is BrowserCheckout || kIsWeb) return BillingStore.web;
  return switch (defaultTargetPlatform) {
    TargetPlatform.iOS || TargetPlatform.macOS => BillingStore.apple,
    TargetPlatform.android => BillingStore.google,
    _ => BillingStore.web,
  };
}

/// "How to cancel" for the account page (`cancel_subscription_*`).
String cancelInstructions(BillingStore s) => t('cancel_subscription_${s.name}');

/// Opens the store's or the web portal's subscription page; falls back to instructions.
Future<void> manageSubscription(
  BuildContext context,
  BillingService billing,
  BillingStatus? status,
) => runOnce('billing.manage', () async {
  final store = billingStoreOf(billing);
  try {
    final url = billing is BrowserCheckout
        ? await (billing as BrowserCheckout).manageUrl()
        : Uri.tryParse(status?.managementUrl ?? '');
    if (url != null &&
        url.scheme == 'https' &&
        await launchUrl(url, mode: LaunchMode.externalApplication)) {
      return;
    }
  } on Object catch (_) {
    // No portal for this account (bought in a store) or offline: explain where to go instead.
  }
  if (context.mounted) showSnack(context, cancelInstructions(store));
});

Future<void> openLegalLink(BuildContext context, Uri url) async {
  try {
    if (await launchUrl(url, mode: LaunchMode.externalApplication)) return;
  } on Object catch (_) {
    // fall through to the toast
  }
  if (context.mounted) showSnack(context, url.toString());
}

/// An asset image with a soft gradient-and-icon stand-in when the file is missing (tests, or
/// before the artwork ships). Decorative: hidden from screen readers.
class PaywallArt extends StatelessWidget {
  const PaywallArt(
    this.asset, {
    super.key,
    required this.icon,
    this.width,
    this.height,
    this.radius = 20,
    this.fit = BoxFit.cover,
  });

  final String asset;
  final IconData icon;
  final double? width;
  final double? height;
  final double radius;
  final BoxFit fit;

  @override
  Widget build(BuildContext context) => ClipRRect(
    borderRadius: BorderRadius.circular(radius),
    child: Image.asset(
      asset,
      width: width,
      height: height,
      fit: fit,
      excludeFromSemantics: true,
      gaplessPlayback: true,
      errorBuilder: (_, _, _) =>
          ArtFallback(icon: icon, width: width, height: height),
    ),
  );
}

class ArtFallback extends StatelessWidget {
  const ArtFallback({super.key, required this.icon, this.width, this.height});
  final IconData icon;
  final double? width;
  final double? height;

  @override
  Widget build(BuildContext context) {
    final s = Theme.of(context).colorScheme;
    final g = brandGradient(s);
    return Container(
      width: width,
      height: height,
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: AlignmentDirectional.topStart,
          end: AlignmentDirectional.bottomEnd,
          colors: [
            g.colors.first.withValues(alpha: 0.26),
            g.colors.last.withValues(alpha: 0.10),
          ],
        ),
      ),
      child: LayoutBuilder(
        builder: (_, c) => Center(
          child: Icon(
            icon,
            size: math.max(20, math.min(c.maxWidth, c.maxHeight) * 0.42),
            color: s.primary,
            weight: 500,
          ),
        ),
      ),
    );
  }
}

/// Fades and lifts [child] in, a little after the previous one (index × 25 ms).
class Entrance extends StatefulWidget {
  const Entrance({
    super.key,
    required this.animation,
    required this.index,
    required this.child,
  });
  final Animation<double> animation;
  final int index;
  final Widget child;

  @override
  State<Entrance> createState() => _EntranceState();
}

class _EntranceState extends State<Entrance> {
  late CurvedAnimation _a = _curve();

  CurvedAnimation _curve() => CurvedAnimation(
    parent: widget.animation,
    curve: Interval(
      math.min(widget.index * 0.08, 0.5),
      1,
      curve: Curves.easeOutCubic,
    ),
  );

  @override
  void didUpdateWidget(Entrance old) {
    super.didUpdateWidget(old);
    if (old.animation != widget.animation || old.index != widget.index) {
      _a.dispose();
      _a = _curve();
    }
  }

  @override
  void dispose() {
    _a.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => FadeTransition(
    opacity: _a,
    child: SlideTransition(
      position: Tween(
        begin: const Offset(0, 0.06),
        end: Offset.zero,
      ).animate(_a),
      child: widget.child,
    ),
  );
}

/// One benefit: artwork tile, a short title and one concrete line.
class BenefitRow extends StatelessWidget {
  const BenefitRow({
    super.key,
    required this.asset,
    required this.icon,
    required this.title,
    required this.body,
  });
  final String asset;
  final IconData icon;
  final String title;
  final String body;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return MergeSemantics(
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Row(
          children: [
            // Opaque art on a light ground: an app-icon-like tile with a hairline outline.
            Container(
              width: 60,
              height: 60,
              foregroundDecoration: BoxDecoration(
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: theme.colorScheme.outlineVariant),
              ),
              child: PaywallArt(
                asset,
                icon: icon,
                width: 60,
                height: 60,
                radius: 16,
              ),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title, style: theme.textTheme.titleSmall),
                  const SizedBox(height: 2),
                  Text(
                    body,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// A selectable plan. Selection grows the card slightly with a spring and fills the check.
class PlanCard extends StatelessWidget {
  const PlanCard({
    super.key,
    required this.title,
    required this.lines,
    required this.selected,
    required this.onTap,
    this.highlight,
    this.badge,
  });

  final String title;
  final List<String> lines;

  /// An emphasised line (the free trial).
  final String? highlight;
  final String? badge;
  final bool selected;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final s = theme.colorScheme;
    final reduce = MediaQuery.disableAnimationsOf(context);
    final d = reduce ? Duration.zero : const Duration(milliseconds: 220);
    final radius = BorderRadius.circular(20);
    return MergeSemantics(
      child: Semantics(
        button: true,
        selected: selected,
        inMutuallyExclusiveGroup: true,
        child: AnimatedScale(
          scale: selected ? 1 : 0.98,
          duration: d,
          curve: Curves.easeOutBack,
          child: AnimatedContainer(
            duration: d,
            curve: Curves.easeOutCubic,
            decoration: BoxDecoration(
              borderRadius: radius,
              color: selected
                  ? s.primary.withValues(alpha: 0.08)
                  : s.surfaceContainerLow,
              border: Border.all(
                color: selected
                    ? s.primary
                    : s.outlineVariant.withValues(alpha: 0.6),
                width: selected ? 2 : 1,
              ),
            ),
            child: Material(
              type: MaterialType.transparency,
              child: InkWell(
                borderRadius: radius,
                onTap: onTap,
                child: Padding(
                  padding: const EdgeInsetsDirectional.fromSTEB(14, 14, 16, 14),
                  child: Row(
                    children: [
                      _Check(selected: selected, duration: d),
                      const SizedBox(width: 14),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Wrap(
                              spacing: 8,
                              runSpacing: 4,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              children: [
                                Text(title, style: theme.textTheme.titleMedium),
                                if (badge case final b?) _Badge(b),
                              ],
                            ),
                            for (final l in lines) ...[
                              const SizedBox(height: 2),
                              Text(
                                l,
                                style: theme.textTheme.bodyMedium?.copyWith(
                                  color: s.onSurfaceVariant,
                                ),
                              ),
                            ],
                            if (highlight case final h?) ...[
                              const SizedBox(height: 4),
                              Text(
                                h,
                                style: theme.textTheme.labelLarge?.copyWith(
                                  color: s.primary,
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _Check extends StatelessWidget {
  const _Check({required this.selected, required this.duration});
  final bool selected;
  final Duration duration;

  @override
  Widget build(BuildContext context) {
    final s = Theme.of(context).colorScheme;
    return AnimatedContainer(
      duration: duration,
      width: 24,
      height: 24,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        gradient: selected ? brandGradient(s) : null,
        border: selected
            ? null
            : Border.all(color: s.outline.withValues(alpha: 0.7), width: 2),
      ),
      child: selected
          ? Icon(
              Symbols.check_rounded,
              size: 16,
              weight: 700,
              color: s.onPrimary,
            )
          : null,
    );
  }
}

class _Badge extends StatelessWidget {
  const _Badge(this.text);
  final String text;

  @override
  Widget build(BuildContext context) {
    final s = Theme.of(context).colorScheme;
    return DecoratedBox(
      decoration: ShapeDecoration(
        shape: const StadiumBorder(),
        gradient: brandGradient(s),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
        child: Text(
          text,
          style: Theme.of(context).textTheme.labelMedium
              ?.copyWith(color: s.onPrimary, fontWeight: FontWeight.w700),
        ),
      ),
    );
  }
}

/// A small tinted pill with an icon (reason, trial left, trust points).
class InfoPill extends StatelessWidget {
  const InfoPill({
    super.key,
    required this.icon,
    required this.label,
    this.strong = false,
  });
  final IconData icon;
  final String label;
  final bool strong;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final s = theme.colorScheme;
    return DecoratedBox(
      decoration: ShapeDecoration(
        shape: const StadiumBorder(),
        color: strong
            ? s.primary.withValues(alpha: 0.12)
            : softFill(s).withValues(alpha: softFill(s).a * 1.6),
      ),
      child: Padding(
        padding: const EdgeInsetsDirectional.fromSTEB(10, 6, 12, 6),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              icon,
              size: 16,
              weight: 600,
              color: strong ? s.primary : s.onSurfaceVariant,
            ),
            const SizedBox(width: 6),
            Flexible(
              child: Text(
                label,
                style: theme.textTheme.labelMedium?.copyWith(
                  color: strong ? s.primary : s.onSurfaceVariant,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// "How your free trial works": today, a few days before the end, the day it ends.
class TrialTimeline extends StatelessWidget {
  const TrialTimeline({
    super.key,
    required this.trialDays,
    required this.priceAfter,
  });
  final int trialDays;

  /// The renewal price with its period ("$24.99/year").
  final String priceAfter;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final steps = <(IconData, String, String)>[
      (
        Symbols.lock_open_rounded,
        t('paywall_timeline_today'),
        t('paywall_timeline_today_desc'),
      ),
      if (trialDays >= 3)
        (
          Symbols.event_rounded,
          t('paywall_timeline_day', args: {'day': '${trialDays - 2}'}),
          t('paywall_timeline_cancel_desc'),
        ),
      (
        Symbols.payments_rounded,
        t('paywall_timeline_day', args: {'day': '$trialDays'}),
        t('paywall_timeline_end_desc', args: {'price': priceAfter}),
      ),
    ];
    return Column(
      key: const Key('paywall.timeline'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            PaywallArt(
              PaywallAssets.trialBadge,
              icon: Symbols.redeem_rounded,
              width: 36,
              height: 36,
              radius: 10,
              fit: BoxFit.contain,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                t('paywall_timeline_title'),
                style: theme.textTheme.titleSmall,
              ),
            ),
          ],
        ),
        const SizedBox(height: 12),
        for (final (i, (icon, title, body)) in steps.indexed)
          _TimelineStep(
            icon: icon,
            title: title,
            body: body,
            last: i == steps.length - 1,
          ),
      ],
    );
  }
}

class _TimelineStep extends StatelessWidget {
  const _TimelineStep({
    required this.icon,
    required this.title,
    required this.body,
    required this.last,
  });
  final IconData icon;
  final String title;
  final String body;
  final bool last;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final s = theme.colorScheme;
    return MergeSemantics(
      child: IntrinsicHeight(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Column(
              children: [
                Container(
                  width: 32,
                  height: 32,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: s.primary.withValues(alpha: 0.14),
                  ),
                  child: Icon(icon, size: 18, color: s.primary, weight: 600),
                ),
                if (!last)
                  Expanded(
                    child: Container(
                      width: 2,
                      margin: const EdgeInsets.symmetric(vertical: 4),
                      color: s.primary.withValues(alpha: 0.25),
                    ),
                  ),
              ],
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Padding(
                padding: EdgeInsets.only(top: 5, bottom: last ? 0 : 14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(title, style: theme.textTheme.labelLarge),
                    const SizedBox(height: 2),
                    Text(
                      body,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: s.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// What Free and Premium include, side by side. The numbers mirror Liso Cloud's default
/// limits; the server enforces them, this only explains them.
class PlanComparisonTable extends StatelessWidget {
  const PlanComparisonTable({super.key, this.families = false});

  /// Compare Free with Liso Families (adds the accounts row) instead of Premium.
  final bool families;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final c = theme.colorScheme;
    Widget yes() => Icon(
      Symbols.check_rounded,
      color: c.primary,
      size: 20,
      weight: 600,
      semanticLabel: t('yes'),
    );
    Widget no() => Icon(
      Symbols.remove_rounded,
      color: c.onSurfaceVariant,
      size: 20,
      semanticLabel: t('no'),
    );
    Widget text(String s) =>
        Text(s, textAlign: TextAlign.center, style: theme.textTheme.labelLarge);
    final rows = <(String, Widget, Widget)>[
      if (families) (t('paywall_compare_people'), text('1'), text('6')),
      (t('paywall_compare_sync'), yes(), yes()),
      (t('paywall_compare_basics'), yes(), yes()),
      (t('paywall_compare_totp'), no(), yes()),
      (t('paywall_compare_health'), no(), yes()),
      (t('paywall_compare_files'), no(), text('10 GB')),
      (t('paywall_compare_vaults'), text('2'), text('100')),
      (
        t('paywall_compare_members'),
        text(t('paywall_compare_you_plus_one')),
        text(t('paywall_compare_unlimited')),
      ),
      (t('paywall_compare_emergency'), no(), yes()),
      (t('paywall_compare_support'), no(), yes()),
    ];
    final head = theme.textTheme.labelLarge?.copyWith(
      color: c.onSurfaceVariant,
    );
    return Container(
      key: const Key('paywall.compare'),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: c.outlineVariant.withValues(alpha: 0.6)),
      ),
      padding: const EdgeInsets.fromLTRB(16, 12, 8, 8),
      child: Table(
        columnWidths: const {
          0: FlexColumnWidth(),
          1: FixedColumnWidth(76),
          2: FixedColumnWidth(84),
        },
        defaultVerticalAlignment: TableCellVerticalAlignment.middle,
        children: [
          TableRow(
            children: [
              Semantics(
                header: true,
                child: Text(
                  t('paywall_compare_title'),
                  style: theme.textTheme.titleSmall,
                ),
              ),
              Text(
                t('paywall_compare_free'),
                textAlign: TextAlign.center,
                style: head,
              ),
              Text(
                t(
                  families
                      ? 'paywall_compare_families'
                      : 'paywall_compare_premium',
                ),
                textAlign: TextAlign.center,
                style: head?.copyWith(color: c.primary),
              ),
            ],
          ),
          for (final (label, free, premium) in rows)
            TableRow(
              children: [
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 9),
                  child: Text(label, style: theme.textTheme.bodyMedium),
                ),
                Center(child: free),
                Center(child: premium),
              ],
            ),
        ],
      ),
    );
  }
}

/// Open source, zero-knowledge, no ads, no tracking: facts about every Liso build.
class TrustStrip extends StatelessWidget {
  const TrustStrip({super.key, this.center = true});
  final bool center;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: center
          ? CrossAxisAlignment.center
          : CrossAxisAlignment.start,
      children: [
        Wrap(
          alignment: center ? WrapAlignment.center : WrapAlignment.start,
          spacing: 8,
          runSpacing: 8,
          children: [
            InfoPill(
              icon: Symbols.code_rounded,
              label: t('paywall_trust_open_source'),
            ),
            InfoPill(
              icon: Symbols.encrypted_rounded,
              label: t('paywall_trust_zero_knowledge'),
            ),
            InfoPill(
              icon: Symbols.block_rounded,
              label: t('paywall_trust_no_ads'),
            ),
            InfoPill(
              icon: Symbols.visibility_off_rounded,
              label: t('paywall_trust_no_tracking'),
            ),
          ],
        ),
        const SizedBox(height: 10),
        Text(
          t('paywall_trust_line'),
          textAlign: center ? TextAlign.center : TextAlign.start,
          style: theme.textTheme.bodySmall?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
      ],
    );
  }
}

/// The primary action: a full-width filled button with one light sweep the first time it
/// appears (skipped with reduced motion).
class PaywallCta extends StatefulWidget {
  const PaywallCta({
    super.key,
    required this.label,
    required this.onPressed,
    this.busy = false,
  });
  final String label;
  final VoidCallback? onPressed;
  final bool busy;

  @override
  State<PaywallCta> createState() => _PaywallCtaState();
}

class _PaywallCtaState extends State<PaywallCta>
    with SingleTickerProviderStateMixin {
  late final AnimationController _sweep = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 300),
  );
  bool _started = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    if (!MediaQuery.disableAnimationsOf(context)) {
      _sweep.forward();
    }
  }

  @override
  void dispose() {
    _sweep.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final button = FilledButton(
      key: const Key('paywall.buy'),
      style: FilledButton.styleFrom(
        minimumSize: const Size.fromHeight(56),
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
      ),
      onPressed: widget.busy ? null : widget.onPressed,
      child: widget.busy
          ? SizedBox.square(
              dimension: 22,
              child: CircularProgressIndicator(
                strokeWidth: 2.4,
                semanticsLabel: widget.label,
              ),
            )
          : Text(
              widget.label,
              textAlign: TextAlign.center,
              style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
            ),
    );
    return Stack(
      children: [
        button,
        Positioned.fill(
          child: IgnorePointer(
            child: ClipRRect(
              borderRadius: BorderRadius.circular(999),
              child: AnimatedBuilder(
                animation: _sweep,
                builder: (_, _) {
                  final v = _sweep.value;
                  if (v == 0 || v == 1) return const SizedBox.shrink();
                  return DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment(-3 + 4 * v, -0.4),
                        end: Alignment(-1 + 4 * v, 0.4),
                        colors: [
                          Colors.white.withValues(alpha: 0),
                          Colors.white.withValues(alpha: 0.28),
                          Colors.white.withValues(alpha: 0),
                        ],
                      ),
                    ),
                  );
                },
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// A one-shot burst of emerald confetti behind the success art (none with reduced motion).
class ConfettiBurst extends StatefulWidget {
  const ConfettiBurst({super.key});

  @override
  State<ConfettiBurst> createState() => _ConfettiBurstState();
}

class _ConfettiBurstState extends State<ConfettiBurst>
    with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 900),
  );
  bool _started = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    if (!MediaQuery.disableAnimationsOf(context)) _c.forward();
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = Theme.of(context).colorScheme;
    final g = brandGradient(s);
    return IgnorePointer(
      child: AnimatedBuilder(
        animation: _c,
        builder: (_, _) => _c.value == 0 || _c.value == 1
            ? const SizedBox.expand()
            : CustomPaint(
                size: Size.infinite,
                painter: _ConfettiPainter(
                  progress: Curves.easeOutCubic.transform(_c.value),
                  colors: [g.colors.first, g.colors.last, s.tertiary],
                ),
              ),
      ),
    );
  }
}

class _ConfettiPainter extends CustomPainter {
  _ConfettiPainter({required this.progress, required this.colors});
  final double progress;
  final List<Color> colors;

  @override
  void paint(Canvas canvas, Size size) {
    final r = math.Random(7);
    final center = Offset(size.width / 2, size.height * 0.36);
    final reach = math.min(size.width, size.height) * 0.48;
    final paint = Paint();
    for (var i = 0; i < 36; i++) {
      final angle = r.nextDouble() * math.pi * 2;
      final dist = reach * (0.45 + r.nextDouble() * 0.55) * progress;
      final fall = 40 * progress * progress;
      final p =
          center +
          Offset(math.cos(angle) * dist, math.sin(angle) * dist + fall);
      paint.color = colors[i % colors.length].withValues(alpha: 1 - progress);
      canvas
        ..save()
        ..translate(p.dx, p.dy)
        ..rotate(angle + progress * 6)
        ..drawRRect(
          RRect.fromRectAndRadius(
            const Rect.fromLTWH(-4, -2, 8, 4),
            const Radius.circular(1.5),
          ),
          paint,
        )
        ..restore();
    }
  }

  @override
  bool shouldRepaint(_ConfettiPainter old) => old.progress != progress;
}
