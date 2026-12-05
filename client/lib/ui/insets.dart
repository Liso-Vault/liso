// SPDX-License-Identifier: AGPL-3.0-only
import 'package:flutter/widgets.dart';

/// Bottom padding for a full-page scrollable that runs to the bottom of the screen: the
/// system navigation bar / home indicator plus [extra] breathing room.
///
/// Use it instead of wrapping the list in a `SafeArea` (which shrinks the viewport, so rows
/// are cut off at an invisible line) or a fixed bottom padding (which the system bar covers).
/// Tab screens shown with the phone's floating tab bar use `FloatingTabBar.listInset` instead.
double bottomInset(BuildContext context, {double extra = 16}) =>
    MediaQuery.viewPaddingOf(context).bottom + extra;
