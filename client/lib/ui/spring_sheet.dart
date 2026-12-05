// SPDX-License-Identifier: AGPL-3.0-only
// A spring-driven modal bottom sheet for small, non-scrolling content: it enters and exits on
// smooth springs, and dragging drives the route animation directly, so a released fling
// carries its speed into the open or close spring. Build the content on a Column with
// MainAxisSize.min; a scrollable inside steals the drag.
import 'package:flutter/physics.dart';
import 'package:material_ui/material_ui.dart';

/// Shows [builder]'s content in a [SpringSheetRoute] anchored to the bottom edge. Same
/// contract as `showModalBottomSheet`: resolves to the value passed to [Navigator.pop], or
/// null when dismissed (barrier tap, swipe down, back).
///
/// Any focused field is unfocused first, so closing the sheet does not bring the keyboard
/// back for a field the user had finished with.
Future<T?> showSpringBottomSheet<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  bool useRootNavigator = true,
  RouteSettings? settings,
}) {
  FocusManager.instance.primaryFocus?.unfocus();
  return Navigator.of(context, rootNavigator: useRootNavigator).push(
    SpringSheetRoute<T>(
      builder: builder,
      settings: settings,
      barrierLabel: MaterialLocalizations.of(context).modalBarrierDismissLabel,
    ),
  );
}

/// A route that shows a spring-driven modal sheet at the bottom of the screen.
class SpringSheetRoute<T> extends PopupRoute<T> {
  SpringSheetRoute({required this.builder, this.barrierLabel, super.settings});

  /// Builds the content of the sheet.
  final WidgetBuilder builder;

  @override
  final String? barrierLabel;

  // SwiftUI's .smooth spring written out as plain numbers: critically damped, stiffness
  // 4pi^2 / duration^2, at 300ms in and 200ms out.
  static const SpringDescription _enterSpring = SpringDescription(
    mass: 1,
    stiffness: 438.6,
    damping: 41.9,
  );
  static const SpringDescription _exitSpring = SpringDescription(
    mass: 1,
    stiffness: 987.0,
    damping: 62.8,
  );

  // Resistance applied when dragging past fully open.
  static const double _overdragResistance = 100;

  // Thresholds past which a released drag closes the sheet: fling speed in sheet heights per
  // second, or resting position as a fraction of height.
  static const double _closeVelocity = 0.9;
  static const double _closePosition = 0.5;

  // Release velocity in sheet heights per second (positive is downward), carried from the
  // drag into the close simulation.
  double? _releaseVelocity;

  bool _popped = false;

  @override
  Color? get barrierColor => Colors.black54;

  @override
  bool get barrierDismissible => true;

  @override
  Duration get transitionDuration => const Duration(milliseconds: 300);

  @override
  Duration get reverseTransitionDuration => const Duration(milliseconds: 200);

  // The scrim fades with the clamped animation so that dragging past fully open does not push
  // the barrier curve out of range. The slide reads the raw controller.
  @override
  Animation<double>? get animation {
    final raw = super.animation;
    if (raw == null) return null;
    return _ClampedAnimation(raw);
  }

  @override
  AnimationController createAnimationController() =>
      AnimationController.unbounded(
        duration: transitionDuration,
        reverseDuration: reverseTransitionDuration,
        vsync: navigator!,
      );

  @override
  Simulation? createSimulation({required bool forward}) {
    final velocity = _releaseVelocity ?? 0;
    _releaseVelocity = null;
    return SpringSimulation(
      forward ? _enterSpring : _exitSpring,
      controller?.value ?? 0,
      forward ? 1 : 0,
      -velocity,
      snapToEnd: true,
    );
  }

  @override
  bool didPop(T? result) {
    _popped = true;
    return super.didPop(result);
  }

  void _dragBy(double relativeDelta) {
    if (_popped) return;
    final controller = this.controller!;
    var delta = relativeDelta;
    if (controller.value > 1) {
      final overshoot = controller.value - 1;
      delta *= 1 / (1 + overshoot * _overdragResistance);
    }
    controller.value -= delta;
  }

  void _endDrag(double relativeVelocity) {
    if (_popped) return;
    final controller = this.controller!;
    final value = controller.value;

    if (value > 1) {
      // Dragged past fully open. Settle back, damping the velocity by the same resistance
      // that was applied while dragging.
      final overshoot = value - 1;
      final damped = relativeVelocity / (1 + overshoot * _overdragResistance);
      controller.animateWith(
        SpringSimulation(_enterSpring, value, 1, -damped, snapToEnd: true),
      );
      return;
    }

    final close = switch (relativeVelocity) {
      > _closeVelocity => true,
      < -_closeVelocity => false,
      _ => value < _closePosition,
    };

    if (close) {
      _releaseVelocity = relativeVelocity;
      navigator?.pop();
    } else {
      controller.animateWith(
        SpringSimulation(
          _enterSpring,
          value,
          1,
          -relativeVelocity,
          snapToEnd: true,
        ),
      );
    }
  }

  @override
  Widget buildPage(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
  ) => Align(
    alignment: Alignment.bottomCenter,
    child: AnimatedBuilder(
      animation: controller!,
      builder: (context, child) => FractionalTranslation(
        translation: Offset(0, 1 - controller!.value),
        child: child,
      ),
      child: Builder(
        builder: (context) {
          // Drag deltas are normalized by the sheet's own height, so the gesture and the
          // route animation share one coordinate space.
          double height() => context.size?.height ?? 1;
          return GestureDetector(
            excludeFromSemantics: true,
            onVerticalDragUpdate: (details) =>
                _dragBy(details.primaryDelta! / height()),
            onVerticalDragEnd: (details) =>
                _endDrag(details.velocity.pixelsPerSecond.dy / height()),
            onVerticalDragCancel: () => _endDrag(0),
            child: SizedBox(
              width: double.infinity,
              child: SheetContainer(child: builder(context)),
            ),
          );
        },
      ),
    ),
  );
}

/// The surface for sheets shown with [showSpringBottomSheet]: the app's bottom-sheet color,
/// 28 px top corners, a Material-style drag handle, room for the keyboard and the bottom
/// safe area. Capped at 640 px wide (centered) like Material sheets on large screens.
class SheetContainer extends StatelessWidget {
  const SheetContainer({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final media = MediaQuery.of(context);
    return Padding(
      // Keep the sheet clear of the status bar and lift it above the keyboard.
      padding: EdgeInsets.only(
        top: media.padding.top,
        bottom: media.viewInsets.bottom,
      ),
      child: Center(
        heightFactor: 1,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 640),
          child: Material(
            color: scheme.surfaceContainerLow,
            clipBehavior: Clip.antiAlias,
            shape: const RoundedRectangleBorder(
              borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
            ),
            child: SafeArea(
              top: false,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  // Matches Material 3's drag handle: 32 x 4, onSurfaceVariant at 40%.
                  Center(
                    child: Container(
                      margin: const EdgeInsets.symmetric(vertical: 22),
                      width: 32,
                      height: 4,
                      decoration: BoxDecoration(
                        color: scheme.onSurfaceVariant.withValues(alpha: 0.4),
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                  ),
                  Flexible(child: child),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// [parent] with its value clamped to 0..1, for consumers such as the modal barrier that
/// should not see values past fully open.
class _ClampedAnimation extends Animation<double>
    with AnimationWithParentMixin<double> {
  _ClampedAnimation(this.parent);

  @override
  final Animation<double> parent;

  @override
  double get value => parent.value.clamp(0.0, 1.0);
}
