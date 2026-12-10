// SPDX-License-Identifier: AGPL-3.0-only
// Shows "Saved X to Liso" / "Updated the password for X" over any route when a login from a
// native AutoFill save (Android "Save to Liso", Credential Manager) lands in the vault.
import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/router.dart' show routerProvider;
import '../../ui/snack.dart';
import 'autofill_controller.dart';

class AutofillNoticeHost extends ConsumerStatefulWidget {
  const AutofillNoticeHost({super.key, required this.child});
  final Widget child;

  @override
  ConsumerState<AutofillNoticeHost> createState() => _AutofillNoticeHostState();
}

class _AutofillNoticeHostState extends ConsumerState<AutofillNoticeHost> {
  StreamSubscription<String>? _sub;

  @override
  void initState() {
    super.initState();
    _sub = ref.read(autofillNoticesProvider).stream.listen(_show);
  }

  @override
  void dispose() {
    unawaited(_sub?.cancel());
    super.dispose();
  }

  void _show(String message) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      BuildContext? nav;
      try {
        nav = ref
            .read(routerProvider)
            .routerDelegate
            .navigatorKey
            .currentContext;
      } on Object {
        nav = null;
      }
      if (nav == null || !nav.mounted) return;
      showSnack(nav, message, kind: SnackKind.success);
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
