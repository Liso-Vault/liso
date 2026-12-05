// SPDX-License-Identifier: AGPL-3.0-only
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

/// The app's scroll behavior:
/// - scrollbars on phones too (Flutter already draws them on desktop and in desktop browsers;
///   adding our own there would clash with those), so users see where they are in a list;
/// - scrolling a list closes the keyboard, since a scroll means the user is done typing.
///   Liso has no chat-style screens where the user scrolls while still typing.
class AppScrollBehavior extends MaterialScrollBehavior {
  const AppScrollBehavior();

  static bool get _touchPlatform =>
      defaultTargetPlatform == TargetPlatform.iOS ||
      defaultTargetPlatform == TargetPlatform.android;

  @override
  Widget buildScrollbar(
    BuildContext context,
    Widget child,
    ScrollableDetails details,
  ) {
    if (!_touchPlatform) return super.buildScrollbar(context, child, details);
    // Vertical lists only: a bar under a chip row or a breadcrumb is noise.
    if (axisDirectionToAxis(details.direction) != Axis.vertical) return child;
    return Scrollbar(controller: details.controller, child: child);
  }

  @override
  ScrollViewKeyboardDismissBehavior getKeyboardDismissBehavior(
    BuildContext context,
  ) => ScrollViewKeyboardDismissBehavior.onDrag;
}
