// SPDX-License-Identifier: AGPL-3.0-only
import 'package:cupertino_ui/cupertino_ui.dart'
    show CupertinoSlidingSegmentedControl;
import 'package:material_ui/material_ui.dart';

/// The app's segmented control: an iOS-style sliding thumb on a soft track, themed with the
/// app colors on every platform. Use it for a choice among 2-4 short options.
class Segmented<T extends Object> extends StatelessWidget {
  const Segmented({
    super.key,
    required this.segments,
    required this.value,
    required this.onChanged,
    this.expand = true,
  });

  /// Value → label, in display order.
  final Map<T, String> segments;
  final T value;
  final ValueChanged<T> onChanged;

  /// Fill the available width (default); otherwise size to the labels.
  final bool expand;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final dark = theme.brightness == Brightness.dark;
    final control = CupertinoSlidingSegmentedControl<T>(
      groupValue: value,
      backgroundColor: dark
          ? scheme.onSurface.withValues(alpha: 0.10)
          : scheme.onSurface.withValues(alpha: 0.06),
      thumbColor: dark ? scheme.surfaceContainerHighest : scheme.surface,
      padding: const EdgeInsets.all(3),
      onValueChanged: (v) {
        if (v != null) onChanged(v);
      },
      children: {
        for (final MapEntry(:key, :value) in segments.entries)
          key: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            child: Text(
              value,
              key: ValueKey('segment.$key'),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.labelLarge?.copyWith(
                fontWeight: key == this.value
                    ? FontWeight.w700
                    : FontWeight.w500,
                color: key == this.value
                    ? scheme.onSurface
                    : scheme.onSurfaceVariant,
              ),
            ),
          ),
      },
    );
    return expand ? SizedBox(width: double.infinity, child: control) : control;
  }
}
