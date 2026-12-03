// SPDX-License-Identifier: AGPL-3.0-only
// On the web, deferred libraries are separate files fetched on first use. After a new version
// is deployed, a page that is still running the old build cannot load the new build's parts
// (for example "LinkError: WebAssembly.instantiate(): table import 0 is smaller than ...").
// Retrying never helps; reloading the page does.
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:material_symbols_icons/symbols.dart';
import 'package:material_ui/material_ui.dart';

import '../l10n/l10n.dart';
import 'reload_stub.dart' if (dart.library.js_interop) 'reload_web.dart';

/// Reloads the page (web only).
void reloadApp() => reloadPage();

/// Loads a deferred library. On the web, a failure asks the user to reload and returns false.
Future<bool> loadDeferred(
  BuildContext context,
  Future<void> Function() load,
) async {
  try {
    await load();
    return true;
  } on Object {
    if (!kIsWeb) rethrow;
    if (context.mounted) await showReloadDialog(context);
    return false;
  }
}

/// "A newer version of Liso is available" with a Reload button.
Future<void> showReloadDialog(BuildContext context) => showDialog<void>(
  context: context,
  builder: (c) => AlertDialog(
    icon: const Icon(Symbols.refresh_rounded),
    title: Text(t('update_available')),
    content: Text(t('update_available_desc')),
    actions: [
      TextButton(onPressed: () => Navigator.pop(c), child: Text(t('cancel'))),
      FilledButton(
        key: const Key('reload.app'),
        onPressed: reloadApp,
        child: Text(t('reload')),
      ),
    ],
  ),
);
