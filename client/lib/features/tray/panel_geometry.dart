// SPDX-License-Identifier: AGPL-3.0-only
import 'dart:ui' show Offset, Rect, Size;

/// The quick panel's size in logical pixels.
const Size quickPanelSize = Size(380, 520);

/// Where the quick panel opens: under the menu bar icon on macOS, next to the notification
/// area icon on Windows (whichever screen edge the taskbar is on), near the pointer when the
/// platform does not report the icon (Linux StatusNotifierItem), else the top right corner of
/// the primary work area. Always inside one display's work area, [margin] from its edges.
///
/// [workAreas] exclude the menu bar, dock and taskbars; the first is the primary display.
Rect quickPanelRect({
  required Size size,
  required List<Rect> workAreas,
  Rect? trayIcon,
  Offset? cursor,
  double margin = 8,
  double gap = 6,
}) {
  final icon = (trayIcon != null && !trayIcon.isEmpty) ? trayIcon : null;
  final anchor = icon?.center ?? cursor;
  final work = _workAreaFor(anchor, workAreas, size);
  double x;
  double y;
  if (icon != null) {
    final c = icon.center;
    if (c.dy <= work.top) {
      // Menu bar or a taskbar at the top: below the icon.
      x = c.dx - size.width / 2;
      y = icon.bottom + gap;
    } else if (c.dy >= work.bottom) {
      // Taskbar at the bottom (Windows default): above the icon.
      x = c.dx - size.width / 2;
      y = icon.top - gap - size.height;
    } else if (c.dx <= work.left) {
      x = icon.right + gap;
      y = c.dy - size.height / 2;
    } else if (c.dx >= work.right) {
      x = icon.left - gap - size.width;
      y = c.dy - size.height / 2;
    } else {
      // Inside the work area (the Windows overflow flyout): open toward the screen's middle.
      x = c.dx - size.width / 2;
      y = c.dy > work.center.dy
          ? icon.top - gap - size.height
          : icon.bottom + gap;
    }
  } else if (cursor != null) {
    // Pointer near a panel at the bottom: open above it; otherwise below it.
    x = cursor.dx - size.width / 2;
    y = cursor.dy > work.center.dy
        ? cursor.dy - gap - size.height
        : cursor.dy + gap;
  } else {
    x = work.right - margin - size.width;
    y = work.top + margin;
  }
  return Rect.fromLTWH(
    _clamp(x, work.left + margin, work.right - margin - size.width),
    _clamp(y, work.top + margin, work.bottom - margin - size.height),
    size.width,
    size.height,
  );
}

/// The work area holding [point], else the closest one, else the primary one.
Rect _workAreaFor(Offset? point, List<Rect> areas, Size size) {
  if (areas.isEmpty) {
    return Rect.fromLTWH(0, 0, size.width + 32, size.height + 32);
  }
  if (point == null) return areas.first;
  for (final a in areas) {
    if (a.contains(point)) return a;
  }
  // A menu bar or taskbar icon sits just outside its display's work area.
  var best = areas.first;
  var bestDist = double.infinity;
  for (final a in areas) {
    final dx = point.dx < a.left
        ? a.left - point.dx
        : point.dx > a.right
        ? point.dx - a.right
        : 0.0;
    final dy = point.dy < a.top
        ? a.top - point.dy
        : point.dy > a.bottom
        ? point.dy - a.bottom
        : 0.0;
    final d = dx * dx + dy * dy;
    if (d < bestDist) {
      bestDist = d;
      best = a;
    }
  }
  return best;
}

/// [v] within [lo, hi]; [lo] when the range is empty (a work area smaller than the panel).
double _clamp(double v, double lo, double hi) {
  if (hi < lo) return lo;
  return v < lo ? lo : (v > hi ? hi : v);
}
