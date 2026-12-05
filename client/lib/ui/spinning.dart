// SPDX-License-Identifier: AGPL-3.0-only
import 'package:material_ui/material_ui.dart';

/// Turns [child] continuously while [spinning] (a sync icon while a sync runs). When it stops,
/// the current turn finishes so the icon settles upright instead of freezing at an angle.
/// With reduced motion it doesn't turn; pair it with a "Syncing" label so the state still reads.
class Spinning extends StatefulWidget {
  const Spinning({super.key, required this.spinning, required this.child});
  final bool spinning;
  final Widget child;

  @override
  State<Spinning> createState() => _SpinningState();
}

class _SpinningState extends State<Spinning>
    with SingleTickerProviderStateMixin {
  late final _turns = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 900),
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _sync();
  }

  @override
  void didUpdateWidget(Spinning old) {
    super.didUpdateWidget(old);
    if (old.spinning != widget.spinning) _sync();
  }

  void _sync() {
    final reduceMotion = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    if (widget.spinning && !reduceMotion) {
      if (!_turns.isAnimating) _turns.repeat();
    } else if (_turns.isAnimating || _turns.value != 0) {
      if (reduceMotion) {
        _turns.reset();
      } else {
        // Finish this turn, then rest at 0.
        _turns.forward().whenCompleteOrCancel(() {
          if (mounted && !widget.spinning) _turns.value = 0;
        });
      }
    }
  }

  @override
  void dispose() {
    _turns.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      RotationTransition(turns: _turns, child: widget.child);
}
