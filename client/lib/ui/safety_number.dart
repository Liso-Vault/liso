// SPDX-License-Identifier: AGPL-3.0-only
import 'package:material_ui/material_ui.dart';

/// Splits a Safety Number v2 (SPEC §9.1: eight 5-digit groups) into two lines of four groups so
/// it reads the same on every screen width. Any other shape is returned unchanged.
String formatSafetyNumber(String n) {
  final groups = n.trim().split(RegExp(r'\s+'));
  if (groups.length != 8) return n;
  return '${groups.take(4).join(' ')}\n${groups.skip(4).join(' ')}';
}

/// A Safety Number in monospace, two lines of four groups, selectable for copying.
class SafetyNumberText extends StatelessWidget {
  const SafetyNumberText(this.number, {super.key, this.fontSize = 18});

  final String number;
  final double fontSize;

  @override
  Widget build(BuildContext context) => SelectableText(
    formatSafetyNumber(number),
    key: const Key('safety_number.value'),
    style: TextStyle(
      fontFamily: 'monospace',
      fontSize: fontSize,
      height: 1.4,
      fontFeatures: const [FontFeature.tabularFigures()],
    ),
  );
}
