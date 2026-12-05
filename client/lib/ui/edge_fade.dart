// SPDX-License-Identifier: AGPL-3.0-only
import 'package:flutter/widgets.dart';

/// Fades the trailing edge of a scrollable [child] (a horizontal chip row, say) while there is
/// more to scroll that way, so the row reads as scrollable instead of cut off. The fade goes
/// away at the end. It follows the scroll direction, so it sits on the left in right-to-left
/// layouts and on reversed lists.
///
/// With [fadeStart] the leading edge fades too once the row is scrolled away from its start.
/// The mask is alpha-only, so it works the same in light and dark themes.
class EdgeFade extends StatefulWidget {
  const EdgeFade({
    super.key,
    required this.child,
    this.extent = 32,
    this.fadeStart = false,
  });

  /// The scrollable (or a widget containing it as the nearest scrollable).
  final Widget child;

  /// Length of the fade in logical pixels.
  final double extent;

  final bool fadeStart;

  @override
  State<EdgeFade> createState() => _EdgeFadeState();
}

class _EdgeFadeState extends State<EdgeFade> {
  AxisDirection _direction = AxisDirection.right;
  bool _before = false;
  bool _after = false;

  bool _onMetrics(ScrollMetrics m) {
    final before = widget.fadeStart && m.extentBefore > 0.5;
    final after = m.extentAfter > 0.5;
    if (before != _before || after != _after || m.axisDirection != _direction) {
      setState(() {
        _before = before;
        _after = after;
        _direction = m.axisDirection;
      });
    }
    return false;
  }

  @override
  Widget build(BuildContext context) {
    final reduce = MediaQuery.disableAnimationsOf(context);
    return NotificationListener<ScrollMetricsNotification>(
      onNotification: (n) => n.depth == 0 && _onMetrics(n.metrics),
      child: NotificationListener<ScrollUpdateNotification>(
        onNotification: (n) => n.depth == 0 && _onMetrics(n.metrics),
        child: TweenAnimationBuilder<Offset>(
          // dx: leading fade, dy: trailing fade (0..1).
          tween: Tween(end: Offset(_before ? 1 : 0, _after ? 1 : 0)),
          duration: reduce ? Duration.zero : const Duration(milliseconds: 180),
          builder: (context, v, child) => ShaderMask(
            blendMode: BlendMode.dstIn,
            shaderCallback: (bounds) => _shader(bounds, v.dx, v.dy),
            child: child,
          ),
          child: widget.child,
        ),
      ),
    );
  }

  Shader _shader(Rect bounds, double lead, double trail) {
    final vertical = axisDirectionToAxis(_direction) == Axis.vertical;
    final length = vertical ? bounds.height : bounds.width;
    final stop = length <= 0 ? 0.0 : (widget.extent / length).clamp(0.0, 0.5);
    // Gradient runs from the scroll start to the scroll end.
    final (begin, end) = switch (_direction) {
      AxisDirection.right => (Alignment.centerLeft, Alignment.centerRight),
      AxisDirection.left => (Alignment.centerRight, Alignment.centerLeft),
      AxisDirection.down => (Alignment.topCenter, Alignment.bottomCenter),
      AxisDirection.up => (Alignment.bottomCenter, Alignment.topCenter),
    };
    const opaque = Color(0xFFFFFFFF);
    return LinearGradient(
      begin: begin,
      end: end,
      colors: [
        opaque.withValues(alpha: 1 - lead),
        opaque,
        opaque,
        opaque.withValues(alpha: 1 - trail),
      ],
      stops: [0, stop, 1 - stop, 1],
    ).createShader(bounds);
  }
}
