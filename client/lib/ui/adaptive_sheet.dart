// SPDX-License-Identifier: AGPL-3.0-only
import 'package:material_ui/material_ui.dart';

/// Width at which the app switches from the phone layout to the tablet/desktop layout.
const double wideBreakpoint = 840;
const double mediumBreakpoint = 600;

bool isWide(BuildContext context) =>
    MediaQuery.sizeOf(context).width >= wideBreakpoint;

bool isCompact(BuildContext context) =>
    MediaQuery.sizeOf(context).width < mediumBreakpoint;

/// A bottom sheet on phones, a centered dialog on wider screens. Any focused field is unfocused
/// first, so closing the sheet does not bring the keyboard back for a field the user had
/// finished with.
Future<T?> showAdaptiveSheet<T>(
  BuildContext context, {
  required WidgetBuilder builder,
  String? title,
  bool barrierDismissible = true,
  double maxWidth = 520,
  double maxHeight = 720,
}) {
  FocusManager.instance.primaryFocus?.unfocus();
  Widget body(BuildContext c, {required bool isSheet}) => Column(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      if (title != null)
        Padding(
          padding: EdgeInsets.fromLTRB(
            24,
            isSheet && barrierDismissible ? 4 : 20,
            24,
            8,
          ),
          child: Text(title, style: Theme.of(c).textTheme.titleLarge),
        ),
      Flexible(child: builder(c)),
    ],
  );
  if (!isCompact(context)) {
    return showDialog<T>(
      context: context,
      barrierDismissible: barrierDismissible,
      builder: (c) => Dialog(
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: maxWidth, maxHeight: maxHeight),
          child: body(c, isSheet: false),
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
    isDismissible: barrierDismissible,
    enableDrag: barrierDismissible,
    showDragHandle: barrierDismissible,
    builder: (c) {
      final sheet = Padding(
        padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(c).bottom),
        child: SafeArea(top: false, child: body(c, isSheet: true)),
      );
      return barrierDismissible
          ? sheet
          : PopScope(canPop: false, child: sheet);
    },
  );
}

/// Shows a bottom sheet on phones (`< mediumBreakpoint`) and a centered dialog on wider screens.
/// Passes `isSheet` to [builder], which typically returns an [AdaptiveDialogSurface].
Future<T?> showResponsiveDialog<T>(
  BuildContext context, {
  required Widget Function(BuildContext context, bool isSheet) builder,
  bool barrierDismissible = true,
}) {
  FocusManager.instance.primaryFocus?.unfocus();
  if (!isCompact(context)) {
    return showDialog<T>(
      context: context,
      barrierDismissible: barrierDismissible,
      builder: (c) => builder(c, false),
    );
  }
  return showModalBottomSheet<T>(
    context: context,
    useRootNavigator: true,
    isScrollControlled: true,
    useSafeArea: true,
    isDismissible: barrierDismissible,
    enableDrag: barrierDismissible,
    showDragHandle: barrierDismissible,
    builder: (c) {
      final sheet = Padding(
        padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(c).bottom),
        child: SafeArea(top: false, child: builder(c, true)),
      );
      return barrierDismissible
          ? sheet
          : PopScope(canPop: false, child: sheet);
    },
  );
}

/// Renders an [AlertDialog] on wide screens (`isSheet == false`) or a padded bottom-sheet
/// layout with title, flexible content, and an action bar on phones (`isSheet == true`).
class AdaptiveDialogSurface extends StatelessWidget {
  const AdaptiveDialogSurface({
    super.key,
    required this.isSheet,
    this.dialogKey,
    this.title,
    this.content,
    this.actions = const [],
    this.dialogWidth,
    this.dialogMaxWidth,
    this.showTopPaddingWhenSheet = false,
  });

  final bool isSheet;
  final Key? dialogKey;
  final Widget? title;
  final Widget? content;
  final List<Widget> actions;
  final double? dialogWidth;
  final double? dialogMaxWidth;
  final bool showTopPaddingWhenSheet;

  @override
  Widget build(BuildContext context) {
    if (!isSheet) {
      var body = content;
      if (body != null && dialogWidth != null) {
        body = SizedBox(width: dialogWidth, child: body);
      } else if (body != null && dialogMaxWidth != null) {
        body = ConstrainedBox(
          constraints: BoxConstraints(maxWidth: dialogMaxWidth!),
          child: body,
        );
      }
      return AlertDialog(
        key: dialogKey,
        title: title,
        content: body,
        actions: actions.isEmpty ? null : actions,
      );
    }

    final theme = Theme.of(context);
    return KeyedSubtree(
      key: dialogKey,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (title != null)
            Padding(
              padding: EdgeInsets.fromLTRB(
                24,
                showTopPaddingWhenSheet ? 20 : 4,
                24,
                12,
              ),
              child: DefaultTextStyle(
                style:
                    theme.textTheme.titleLarge ??
                    const TextStyle(fontSize: 22, fontWeight: FontWeight.w500),
                child: title!,
              ),
            )
          else if (showTopPaddingWhenSheet)
            const SizedBox(height: 16),
          if (content != null)
            Flexible(
              child: SingleChildScrollView(
                padding: const EdgeInsets.symmetric(horizontal: 24),
                child: content!,
              ),
            ),
          if (actions.isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 16, 24, 16),
              child: OverflowBar(
                alignment: MainAxisAlignment.end,
                spacing: 8,
                overflowSpacing: 8,
                children: actions,
              ),
            )
          else
            const SizedBox(height: 16),
        ],
      ),
    );
  }
}
