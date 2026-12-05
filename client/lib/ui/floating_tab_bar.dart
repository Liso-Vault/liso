// SPDX-License-Identifier: AGPL-3.0-only
import 'dart:ui' show ImageFilter;

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

/// Phone navigation: a floating, rounded tab bar with the screen's main action (its
/// [GradientFab]) as a circle to its right. The bar shows only on the tab screens themselves;
/// screens opened from a tab, Settings and an open keyboard hide it.
abstract final class FloatingTabBarMetrics {
  static const double height = 64;
  static const double sideMargin = 16;
  static const double minBottomGap = 12;
  static const double actionGap = 10;
}

/// Tells the tab screens below the shell that the floating bar is showing: their FAB turns into
/// a round button beside it ([FloatingTabBar.fabLocation]) and lists leave room for both.
class FloatingTabScope extends InheritedWidget {
  const FloatingTabScope({
    super.key,
    required this.visible,
    this.bottomGap = FloatingTabBarMetrics.minBottomGap,
    this.endInset = 0,
    required super.child,
  });

  final bool visible;

  /// Space under the pill (the safe area, at least [FloatingTabBarMetrics.minBottomGap]), measured
  /// by the shell: screens below it no longer see the system padding.
  final double bottomGap;

  /// Safe-area inset at the end side (landscape notches).
  final double endInset;

  static FloatingTabScope? _of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<FloatingTabScope>();

  static bool visibleOf(BuildContext context) => _of(context)?.visible ?? false;

  @override
  bool updateShouldNotify(FloatingTabScope old) =>
      old.visible != visible ||
      old.bottomGap != bottomGap ||
      old.endInset != endInset;
}

class FloatingTabDestination {
  const FloatingTabDestination({
    required this.icon,
    required this.label,
    this.key,
  });
  final IconData icon;
  final String label;
  final Key? key;
}

class FloatingTabBar extends StatelessWidget {
  const FloatingTabBar({
    super.key,
    required this.destinations,
    required this.currentIndex,
    required this.onSelected,
  });

  final List<FloatingTabDestination> destinations;
  final int currentIndex;
  final ValueChanged<int> onSelected;

  /// FAB position for a tab screen's Scaffold: beside the bar while it shows, else the default.
  static FloatingActionButtonLocation? fabLocation(BuildContext context) {
    final scope = FloatingTabScope._of(context);
    if (scope == null || !scope.visible) return null;
    return _BesideBarFabLocation(
      bottomGap: scope.bottomGap,
      endInset: scope.endInset,
    );
  }

  /// Bottom padding for a tab screen's list: clears the bar (inside the Scaffold's padding while
  /// it shows) or the regular floating action button above the system navigation bar.
  static double listInset(BuildContext context) =>
      FloatingTabScope.visibleOf(context)
      ? MediaQuery.paddingOf(context).bottom + 16
      : MediaQuery.viewPaddingOf(context).bottom + 88;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final dark = Theme.of(context).brightness == Brightness.dark;
    final background = dark
        ? scheme.surfaceContainerHigh
        : scheme.surfaceContainerLowest;
    return SafeArea(
      top: false,
      minimum: const EdgeInsets.only(
        bottom: FloatingTabBarMetrics.minBottomGap,
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(
          FloatingTabBarMetrics.sideMargin,
          8,
          FloatingTabBarMetrics.sideMargin,
          0,
        ),
        child: Row(
          children: [
            Expanded(
              child: DecoratedBox(
                decoration: ShapeDecoration(
                  shape: const StadiumBorder(),
                  // Soft and close: the pill is slightly see-through, so a heavy shadow would
                  // show through it as a grey band.
                  shadows: [
                    BoxShadow(
                      color: Colors.black.withValues(alpha: dark ? 0.30 : 0.06),
                      blurRadius: 20,
                      offset: const Offset(0, 4),
                    ),
                  ],
                ),
                child: _frosted(
                  Material(
                    color: background.withValues(alpha: kIsWeb ? 1 : 0.96),
                    shape: StadiumBorder(
                      side: BorderSide(
                        color: scheme.outlineVariant.withValues(
                          alpha: dark ? 0.6 : 0.5,
                        ),
                      ),
                    ),
                    child: SizedBox(
                      height: FloatingTabBarMetrics.height,
                      child: Padding(
                        padding: const EdgeInsets.all(6),
                        child: _Tabs(
                          destinations: destinations,
                          currentIndex: currentIndex,
                          onSelected: onSelected,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
            // The tab screen's own FAB sits here (see _BesideBarFabLocation).
            const SizedBox(
              width:
                  FloatingTabBarMetrics.actionGap +
                  FloatingTabBarMetrics.height,
            ),
          ],
        ),
      ),
    );
  }

  /// The pill's frosted glass: a backdrop blur of what scrolls beneath it. Skipped on the web,
  /// where a backdrop filter re-blurs the region on every scroll frame (costly on phones) and
  /// the pill is opaque anyway; Material's StadiumBorder already shapes the fill there.
  static Widget _frosted(Widget child) => kIsWeb
      ? child
      : ClipPath(
          clipper: const ShapeBorderClipper(shape: StadiumBorder()),
          child: BackdropFilter(
            filter: ImageFilter.blur(sigmaX: 18, sigmaY: 18),
            child: child,
          ),
        );
}

class _Tabs extends StatelessWidget {
  const _Tabs({
    required this.destinations,
    required this.currentIndex,
    required this.onSelected,
  });

  final List<FloatingTabDestination> destinations;
  final int currentIndex;
  final ValueChanged<int> onSelected;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final reduce = MediaQuery.disableAnimationsOf(context);
    final duration = reduce ? Duration.zero : const Duration(milliseconds: 280);
    final n = destinations.length;
    final selected = currentIndex >= 0 && currentIndex < n;
    return Stack(
      children: [
        // The selected tab's soft pill glides between slots.
        if (selected)
          AnimatedAlign(
            duration: duration,
            curve: Curves.easeOutCubic,
            alignment: Alignment(
              n == 1 ? 0 : -1 + 2 * currentIndex / (n - 1),
              0,
            ),
            child: FractionallySizedBox(
              widthFactor: 1 / n,
              heightFactor: 1,
              child: DecoratedBox(
                decoration: ShapeDecoration(
                  shape: const StadiumBorder(),
                  color: scheme.primary.withValues(alpha: 0.14),
                ),
              ),
            ),
          ),
        Row(
          children: [
            for (var i = 0; i < n; i++)
              Expanded(
                child: _Tab(
                  spec: destinations[i],
                  selected: i == currentIndex,
                  duration: duration,
                  onTap: () {
                    HapticFeedback.selectionClick();
                    onSelected(i);
                  },
                ),
              ),
          ],
        ),
      ],
    );
  }
}

class _Tab extends StatelessWidget {
  const _Tab({
    required this.spec,
    required this.selected,
    required this.duration,
    required this.onTap,
  });

  final FloatingTabDestination spec;
  final bool selected;
  final Duration duration;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final color = selected ? scheme.primary : scheme.onSurfaceVariant;
    return Semantics(
      button: true,
      selected: selected,
      label: spec.label,
      excludeSemantics: true,
      child: InkWell(
        key: spec.key,
        onTap: onTap,
        customBorder: const StadiumBorder(),
        child: TweenAnimationBuilder<double>(
          tween: Tween(end: selected ? 1 : 0),
          duration: duration,
          curve: Curves.easeOutCubic,
          builder: (context, v, _) {
            final tint = Color.lerp(scheme.onSurfaceVariant, color, v)!;
            return Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Transform.scale(
                  scale: 0.94 + 0.06 * v,
                  child: Icon(spec.icon, size: 24, fill: v, color: tint),
                ),
                const SizedBox(height: 2),
                Text(
                  spec.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: tint,
                    fontSize: 11.5,
                    height: 1.1,
                    fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}

/// Puts a tab screen's FAB at the end of the floating bar, centered on it.
class _BesideBarFabLocation extends FloatingActionButtonLocation {
  const _BesideBarFabLocation({
    required this.bottomGap,
    required this.endInset,
  });

  final double bottomGap;
  final double endInset;

  @override
  bool operator ==(Object other) =>
      other is _BesideBarFabLocation &&
      other.bottomGap == bottomGap &&
      other.endInset == endInset;

  @override
  int get hashCode => Object.hash(bottomGap, endInset);

  @override
  Offset getOffset(ScaffoldPrelayoutGeometry g) {
    final fab = g.floatingActionButtonSize;
    final x = switch (g.textDirection) {
      TextDirection.rtl => FloatingTabBarMetrics.sideMargin + endInset,
      TextDirection.ltr =>
        g.scaffoldSize.width -
            FloatingTabBarMetrics.sideMargin -
            endInset -
            fab.width,
    };
    final y =
        g.scaffoldSize.height -
        bottomGap -
        (FloatingTabBarMetrics.height + fab.height) / 2;
    return Offset(x, y);
  }
}
