// SPDX-License-Identifier: AGPL-3.0-only
import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'quick_panel.dart';
import 'quick_panel_controller.dart';

/// Desktop: starts the tray / shortcut layer and swaps the app for the quick panel while the
/// window is in quick mode. The app's own tree stays mounted (offstage, no tickers, no focus),
/// so the router, the engine and the unlock state are the same. Elsewhere it is [child].
class QuickPanelHost extends ConsumerStatefulWidget {
  const QuickPanelHost({super.key, required this.child});
  final Widget child;

  @override
  ConsumerState<QuickPanelHost> createState() => _QuickPanelHostState();
}

class _QuickPanelHostState extends ConsumerState<QuickPanelHost> {
  Locale? _locale;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final locale = Localizations.maybeLocaleOf(context);
    final ctl = ref.read(quickPanelProvider.notifier);
    if (_locale == null) {
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => unawaited(ctl.start()),
      );
    } else if (locale != _locale) {
      unawaited(ctl.refreshLabels());
    }
    _locale = locale;
  }

  @override
  Widget build(BuildContext context) {
    if (!ref.watch(desktopBridgeProvider).isSupported) return widget.child;
    final s = ref.watch(quickPanelProvider);
    return Stack(
      fit: StackFit.expand,
      children: [
        Offstage(
          offstage: s.visible,
          child: TickerMode(
            enabled: !s.visible,
            child: ExcludeFocus(excluding: s.visible, child: widget.child),
          ),
        ),
        if (s.visible) QuickPanelWindow(key: ValueKey('quick.${s.session}')),
      ],
    );
  }
}
