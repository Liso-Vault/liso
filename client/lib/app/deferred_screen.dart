// SPDX-License-Identifier: AGPL-3.0-only
import 'package:material_ui/material_ui.dart';

import 'package:flutter/foundation.dart' show kIsWeb;

import '../l10n/l10n.dart';
import 'deferred_load.dart';
import '../ui/widgets.dart';

/// A route whose screen lives in a deferred library: rarely used screens (Cipher Tool,
/// import/export, v1 migration, packs, Liso Cloud and the paywall) download on first use on the
/// web, which keeps the startup bundle smaller. Native builds load them at once.
class DeferredScreen extends StatefulWidget {
  const DeferredScreen({super.key, required this.load, required this.builder});

  /// The library's `loadLibrary`.
  final Future<void> Function() load;

  /// Builds the screen; only called after [load] completed.
  final Widget Function() builder;

  @override
  State<DeferredScreen> createState() => _DeferredScreenState();
}

class _DeferredScreenState extends State<DeferredScreen> {
  late Future<void> _loading = widget.load();

  @override
  Widget build(BuildContext context) => FutureBuilder<void>(
    future: _loading,
    builder: (context, snap) {
      if (snap.connectionState == ConnectionState.done && !snap.hasError) {
        return widget.builder();
      }
      if (!snap.hasError) {
        return Scaffold(appBar: AppBar(), body: const SkeletonList());
      }
      return Scaffold(
        appBar: AppBar(),
        body: Center(
          child: snap.hasError
              ? Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    // On the web this is almost always a page still running an older build
                    // after a deploy: only a reload fixes it (see deferred_load.dart).
                    Text(t(kIsWeb ? 'update_available' : 'failed_to_load')),
                    if (kIsWeb) ...[
                      const SizedBox(height: 8),
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 24),
                        child: Text(
                          t('update_available_desc'),
                          textAlign: TextAlign.center,
                        ),
                      ),
                    ],
                    const SizedBox(height: 12),
                    FilledButton(
                      key: const Key('deferred.retry'),
                      onPressed: kIsWeb
                          ? reloadApp
                          : () => setState(() => _loading = widget.load()),
                      child: Text(t(kIsWeb ? 'reload' : 'retry')),
                    ),
                  ],
                )
              : const CircularProgressIndicator(),
        ),
      );
    },
  );
}
