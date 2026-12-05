// SPDX-License-Identifier: AGPL-3.0-only
import 'package:material_ui/material_ui.dart';

/// Width at which the app switches from the phone layout to the tablet/desktop layout.
const double wideBreakpoint = 840;
const double mediumBreakpoint = 600;

bool isWide(BuildContext context) =>
    MediaQuery.sizeOf(context).width >= wideBreakpoint;

/// A bottom sheet on phones, a centered dialog on wider screens. Any focused field is unfocused
/// first, so closing the sheet does not bring the keyboard back for a field the user had
/// finished with.
Future<T?> showAdaptiveSheet<T>(
  BuildContext context, {
  required WidgetBuilder builder,
  String? title,
}) {
  FocusManager.instance.primaryFocus?.unfocus();
  Widget body(BuildContext c) => Column(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      if (title != null)
        Padding(
          padding: const EdgeInsets.fromLTRB(24, 20, 24, 8),
          child: Text(title, style: Theme.of(c).textTheme.titleLarge),
        ),
      Flexible(child: builder(c)),
    ],
  );
  if (MediaQuery.sizeOf(context).width >= mediumBreakpoint) {
    return showDialog<T>(
      context: context,
      builder: (c) => Dialog(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 520, maxHeight: 720),
          child: body(c),
        ),
      ),
    );
  }
  return showModalBottomSheet<T>(
    context: context,
    // Above the shell, so the phone tab bar never covers the sheet.
    useRootNavigator: true,
    isScrollControlled: true,
    useSafeArea: true,
    showDragHandle: true,
    builder: (c) => Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(c).bottom),
      child: body(c),
    ),
  );
}
