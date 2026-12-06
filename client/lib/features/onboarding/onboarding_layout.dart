// SPDX-License-Identifier: AGPL-3.0-only
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:material_symbols_icons/symbols.dart';

import '../../l10n/l10n.dart';
import '../../ui/theme.dart';
import '../../ui/vault_orb.dart';
import '../../ui/widgets.dart';
import '../cloud/paywall_widgets.dart' show InfoPill;
import '../support/support.dart';

/// Width from which the welcome, setup and unlock screens split into a brand panel and a form.
const double authSplitWidth = 900;

bool isAuthSplit(BuildContext context) {
  final s = MediaQuery.sizeOf(context);
  return s.width >= authSplitWidth && s.height >= 520;
}

/// The frame of every first-run and unlock screen.
///
/// Wide: the brand panel on the left, the form centred in a 440px column on the right, actions
/// right under the form. Narrow: one column, actions pinned to the bottom within thumb reach.
/// A step bar shows where the user is in a multi-step setup.
class AuthScaffold extends StatelessWidget {
  const AuthScaffold({
    super.key,
    this.children = const [],
    this.title,
    this.subtitle,
    this.icon,
    this.header,
    this.step,
    this.steps = 5,
    this.actions = const [],
    this.showBack = true,
    this.onBack,
    this.centered = false,
    this.orb = false,
    this.showSupport = true,
  });

  final List<Widget> children;
  final String? title;
  final String? subtitle;
  final IconData? icon;

  /// Replaces the icon, title and subtitle.
  final Widget? header;

  /// 1-based position in the setup, or null for no step bar.
  final int? step;
  final int steps;
  final List<Widget> actions;
  final bool showBack;
  final VoidCallback? onBack;

  /// Centre the content vertically on narrow screens too (unlock), instead of top-aligned.
  final bool centered;

  /// Brand panel shows the live vault orb (see [BrandPanel.orb]).
  final bool orb;

  /// The (?) help button in the top bar and the app version at the bottom.
  final bool showSupport;

  static const double formWidth = 440;

  @override
  Widget build(BuildContext context) {
    final split = isAuthSplit(context);
    final head =
        header ?? _Header(icon: icon, title: title, subtitle: subtitle);
    final body = <Widget>[head, ...children];
    final topBar = _TopBar(
      step: step,
      steps: steps,
      showHelp: showSupport,
      onBack:
          onBack ?? (showBack && context.canPop() ? () => context.pop() : null),
    );

    // One tree shape at every width, so resizing a desktop window across the breakpoint
    // keeps focus and typed text: the brand panel is inserted before a keyed pane, and the
    // form column only gains the actions at its end.
    final narrowWidth = centered ? formWidth : 520.0;
    return Scaffold(
      body: Row(
        children: [
          if (split) Expanded(flex: 5, child: BrandPanel(orb: orb)),
          Expanded(
            key: const ValueKey('auth.pane'),
            flex: 6,
            child: SafeArea(
              child: Column(
                children: [
                  Padding(
                    padding: split
                        ? const EdgeInsets.fromLTRB(16, 12, 24, 0)
                        : const EdgeInsets.fromLTRB(8, 8, 20, 0),
                    child: topBar,
                  ),
                  Expanded(
                    child: Align(
                      alignment: split || centered
                          ? Alignment.center
                          : Alignment.topCenter,
                      child: SingleChildScrollView(
                        padding: split
                            ? const EdgeInsets.fromLTRB(40, 24, 40, 48)
                            : const EdgeInsets.fromLTRB(24, 12, 24, 24),
                        child: ConstrainedBox(
                          constraints: BoxConstraints(
                            maxWidth: split ? formWidth : narrowWidth,
                          ),
                          child: FadeInUp(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                ...body,
                                if (split && actions.isNotEmpty) ...[
                                  const SizedBox(height: 28),
                                  ..._spaced(actions),
                                ],
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                  if (!split && actions.isNotEmpty)
                    ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 520),
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(24, 8, 24, 16),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: _spaced(actions),
                        ),
                      ),
                    ),
                  if (showSupport)
                    const Padding(
                      padding: EdgeInsets.only(bottom: 8),
                      child: AppVersionLabel(),
                    ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  static List<Widget> _spaced(List<Widget> items) => [
    for (var i = 0; i < items.length; i++) ...[
      if (i > 0) const SizedBox(height: 12),
      items[i],
    ],
  ];
}

class _Header extends StatelessWidget {
  const _Header({this.icon, this.title, this.subtitle});
  final IconData? icon;
  final String? title;
  final String? subtitle;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final s = theme.colorScheme;
    final split = isAuthSplit(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 28),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (icon != null) ...[
            IconTile(icon: icon!, size: 56),
            const SizedBox(height: 20),
          ],
          if (title != null)
            Text(
              title!,
              style:
                  (split
                          ? theme.textTheme.headlineMedium
                          : theme.textTheme.headlineSmall)
                      ?.copyWith(
                        fontWeight: FontWeight.w700,
                        letterSpacing: -0.3,
                      ),
            ),
          if (subtitle != null) ...[
            const SizedBox(height: 8),
            Text(
              subtitle!,
              style: theme.textTheme.bodyLarge?.copyWith(
                color: s.onSurfaceVariant,
                height: 1.45,
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// Back button plus the step bar ("Step 2 of 5"). Keeps its height when both are absent so
/// content doesn't jump between steps.
class _TopBar extends StatelessWidget {
  const _TopBar({
    this.step,
    required this.steps,
    this.onBack,
    this.showHelp = true,
  });
  final int? step;
  final int steps;
  final VoidCallback? onBack;
  final bool showHelp;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return SizedBox(
      height: 48,
      child: Row(
        children: [
          if (onBack != null)
            IconButton(
              tooltip: MaterialLocalizations.of(context).backButtonTooltip,
              onPressed: onBack,
              icon: const Icon(Symbols.arrow_back_rounded),
            )
          else
            const SizedBox(width: 16),
          if (step != null) ...[
            const SizedBox(width: 8),
            Expanded(
              child: StepBar(step: step!, steps: steps),
            ),
            const SizedBox(width: 12),
            Text(
              t('step_of', args: {'current': '$step', 'total': '$steps'}),
              style: theme.textTheme.labelMedium?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ] else
            const Spacer(),
          if (showHelp) ...[
            if (step != null) const SizedBox(width: 4),
            const SupportHelpButton(),
          ],
        ],
      ),
    );
  }
}

/// Segmented progress: done and current segments filled with the brand gradient.
class StepBar extends StatelessWidget {
  const StepBar({super.key, required this.step, required this.steps});
  final int step;
  final int steps;

  @override
  Widget build(BuildContext context) {
    final s = Theme.of(context).colorScheme;
    return Semantics(
      label: t('step_of', args: {'current': '$step', 'total': '$steps'}),
      child: ExcludeSemantics(
        child: Row(
          children: [
            for (var i = 0; i < steps; i++) ...[
              if (i > 0) const SizedBox(width: 4),
              Expanded(
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 300),
                  height: 4,
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(2),
                    gradient: i < step ? brandGradient(s) : null,
                    color: i < step
                        ? null
                        : softFill(s).withValues(alpha: 0.14),
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// The left half of wide auth screens: logo, the hero artwork and what Liso promises.
/// Always dark, whatever the app theme, so it reads as one brand surface.
class BrandPanel extends StatelessWidget {
  const BrandPanel({super.key, this.orb = false});

  /// Show the live, draggable vault orb instead of the still artwork (the welcome screen).
  final bool orb;

  @override
  Widget build(BuildContext context) => Theme(
    data: buildTheme(null, brightness: Brightness.dark),
    child: Builder(
      builder: (context) {
        final theme = Theme.of(context);
        return DecoratedBox(
          decoration: const BoxDecoration(
            gradient: RadialGradient(
              center: Alignment(0, -0.25),
              radius: 1.15,
              colors: [Color(0xFF0D3426), Color(0xFF07140F)],
            ),
          ),
          child: SafeArea(
            right: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(40, 32, 40, 40),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      const LisoLogo(size: 36),
                      const SizedBox(width: 12),
                      Text(
                        t('app_name'),
                        style: theme.textTheme.titleLarge?.copyWith(
                          fontWeight: FontWeight.w700,
                          color: Colors.white,
                        ),
                      ),
                    ],
                  ),
                  Expanded(
                    child: Center(
                      child: ConstrainedBox(
                        constraints: BoxConstraints(maxWidth: orb ? 440 : 560),
                        child: orb
                            ? const VaultOrb(dark: true)
                            : const HeroArt(dark: true),
                      ),
                    ),
                  ),
                  Text(
                    t('brand_panel_title'),
                    style: theme.textTheme.headlineMedium?.copyWith(
                      fontWeight: FontWeight.w700,
                      color: Colors.white,
                      letterSpacing: -0.3,
                    ),
                  ),
                  const SizedBox(height: 10),
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 480),
                    child: Text(
                      t('paywall_trust_line'),
                      style: theme.textTheme.bodyLarge?.copyWith(
                        color: Colors.white.withValues(alpha: 0.72),
                        height: 1.45,
                      ),
                    ),
                  ),
                  const SizedBox(height: 20),
                  const TrustPills(),
                ],
              ),
            ),
          ),
        );
      },
    ),
  );
}

/// Open source, zero-knowledge, no ads, no tracking.
class TrustPills extends StatelessWidget {
  const TrustPills({super.key, this.center = false});
  final bool center;

  @override
  Widget build(BuildContext context) => Wrap(
    alignment: center ? WrapAlignment.center : WrapAlignment.start,
    spacing: 8,
    runSpacing: 8,
    children: [
      InfoPill(
        icon: Symbols.encrypted_rounded,
        label: t('paywall_trust_zero_knowledge'),
      ),
      InfoPill(
        icon: Symbols.code_rounded,
        label: t('paywall_trust_open_source'),
      ),
      InfoPill(icon: Symbols.block_rounded, label: t('paywall_trust_no_ads')),
      InfoPill(
        icon: Symbols.visibility_off_rounded,
        label: t('paywall_trust_no_tracking'),
      ),
    ],
  );
}

/// The glass-shield hero, its edges faded into whatever is behind it. Decorative.
class HeroArt extends StatelessWidget {
  const HeroArt({super.key, required this.dark});
  final bool dark;

  @override
  Widget build(BuildContext context) => _edgeFade(
    Axis.vertical,
    _edgeFade(
      Axis.horizontal,
      AspectRatio(
        aspectRatio: 4 / 3,
        child: Image.asset(
          dark
              ? 'assets/paywall/hero_dark.webp'
              : 'assets/paywall/hero_light.webp',
          fit: BoxFit.cover,
          excludeFromSemantics: true,
          gaplessPlayback: true,
          errorBuilder: (context, _, _) => Center(
            child: Icon(
              Symbols.shield_lock_rounded,
              size: 96,
              color: Theme.of(context).colorScheme.primary,
            ),
          ),
        ),
      ),
    ),
  );

  /// Fades both ends of [axis] to transparent, so the artwork's own background melts away.
  static Widget _edgeFade(Axis axis, Widget child) => ShaderMask(
    blendMode: BlendMode.dstIn,
    shaderCallback: (r) => LinearGradient(
      begin: axis == Axis.vertical ? Alignment.topCenter : Alignment.centerLeft,
      end: axis == Axis.vertical
          ? Alignment.bottomCenter
          : Alignment.centerRight,
      colors: const [
        Colors.transparent,
        Colors.white,
        Colors.white,
        Colors.transparent,
      ],
      stops: const [0, 0.16, 0.84, 1],
    ).createShader(r),
    child: child,
  );
}

/// A rounded square holding an icon in the primary tone.
class IconTile extends StatelessWidget {
  const IconTile({
    super.key,
    required this.icon,
    this.size = 44,
    this.selected = true,
  });
  final IconData icon;
  final double size;
  final bool selected;

  @override
  Widget build(BuildContext context) {
    final s = Theme.of(context).colorScheme;
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(size * 0.32),
        color: selected
            ? s.primary.withValues(alpha: 0.14)
            : softFill(s).withValues(alpha: softFill(s).a * 1.6),
      ),
      child: Icon(
        icon,
        size: size * 0.5,
        color: selected ? s.primary : s.onSurfaceVariant,
      ),
    );
  }
}

/// A tappable card: icon tile, title, description and a trailing widget (a chevron by default).
class ChoiceCard extends StatelessWidget {
  const ChoiceCard({
    super.key,
    required this.icon,
    required this.title,
    required this.description,
    required this.onTap,
    this.selected = false,
    this.badge,
    this.trailing,
  });
  final IconData icon;
  final String title;
  final String description;
  final VoidCallback? onTap;
  final bool selected;
  final String? badge;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final s = theme.colorScheme;
    final enabled = onTap != null;
    return Opacity(
      opacity: enabled ? 1 : 0.5,
      child: Material(
        color: selected
            ? s.primary.withValues(alpha: 0.06)
            : softFill(s).withValues(alpha: softFill(s).a * 0.8),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(18),
          side: BorderSide(
            color: selected
                ? s.primary
                : s.outlineVariant.withValues(alpha: 0.5),
            width: selected ? 2 : 1,
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Row(
              children: [
                IconTile(icon: icon, selected: selected || trailing == null),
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
                          Text(
                            title,
                            style: theme.textTheme.titleMedium?.copyWith(
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          if (badge != null)
                            DecoratedBox(
                              decoration: ShapeDecoration(
                                shape: const StadiumBorder(),
                                gradient: brandGradient(s),
                              ),
                              child: Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 8,
                                  vertical: 2,
                                ),
                                child: Text(
                                  badge!,
                                  style: theme.textTheme.labelSmall?.copyWith(
                                    color: Brand.ink,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                              ),
                            ),
                        ],
                      ),
                      const SizedBox(height: 2),
                      Text(
                        description,
                        style: theme.textTheme.bodyMedium?.copyWith(
                          color: s.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                trailing ??
                    Icon(
                      Symbols.chevron_right_rounded,
                      color: s.onSurfaceVariant,
                    ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

enum CalloutTone { info, warning }

/// A soft, tinted note: an icon, an optional bold title and the text.
class Callout extends StatelessWidget {
  const Callout({
    super.key,
    required this.icon,
    required this.text,
    this.title,
    this.tone = CalloutTone.info,
    this.action,
  });
  final IconData icon;
  final String text;
  final String? title;
  final CalloutTone tone;

  /// Optional button shown under the text.
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final s = theme.colorScheme;
    final c = tone == CalloutTone.warning ? s.error : s.primary;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: c.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: c.withValues(alpha: 0.22)),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 14, 16, 14),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(icon, size: 22, color: c),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (title != null) ...[
                    Text(
                      title!,
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 2),
                  ],
                  Text(
                    text,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: s.onSurfaceVariant,
                      height: 1.4,
                    ),
                  ),
                  if (action != null) ...[const SizedBox(height: 10), action!],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// A thin rule with a word in the middle ("or").
class OrDivider extends StatelessWidget {
  const OrDivider({super.key, required this.label});
  final String label;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final line = Expanded(
      child: Divider(
        color: theme.colorScheme.outlineVariant.withValues(alpha: 0.6),
      ),
    );
    // The label takes only its natural width (capped at two thirds, so long labels and
    // longer locales wrap), and the two lines split the rest equally, keeping it centered.
    return LayoutBuilder(
      builder: (context, constraints) => Row(
        children: [
          line,
          ConstrainedBox(
            constraints: BoxConstraints(maxWidth: constraints.maxWidth * 2 / 3),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: Text(
                label,
                textAlign: TextAlign.center,
                style: theme.textTheme.labelMedium?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ),
          ),
          line,
        ],
      ),
    );
  }
}

/// Fades and lifts its child in once, on first build (skipped with reduced motion).
class FadeInUp extends StatelessWidget {
  const FadeInUp({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (MediaQuery.disableAnimationsOf(context)) return child;
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: 1),
      duration: const Duration(milliseconds: 380),
      curve: Curves.easeOutCubic,
      child: child,
      builder: (_, v, child) => Opacity(
        opacity: v,
        child: Transform.translate(
          offset: Offset(0, (1 - v) * 14),
          child: child,
        ),
      ),
    );
  }
}
