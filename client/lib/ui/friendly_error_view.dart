// SPDX-License-Identifier: AGPL-3.0-only
import 'package:flutter/foundation.dart' show kDebugMode;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:material_symbols_icons/symbols.dart';

import '../l10n/l10n.dart';

/// Replaces Flutter's red screen (debug) and empty grey box (release) when a widget fails to
/// build. Installed with [ErrorWidget.builder] in `main`.
///
/// Release builds show no technical details: exception text can quote data from the vault.
/// Debug builds add the exception and stack trace, and a long press copies them.
class FriendlyErrorView extends StatelessWidget {
  const FriendlyErrorView({super.key, required this.details});

  final FlutterErrorDetails details;

  String _text(String key, String fallback) {
    try {
      final s = t(key);
      return s == key ? fallback : s;
    } on Object {
      return fallback; // translations not loaded yet
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final title = _text('error_view_title', 'Something went wrong');
    final body = _text(
      'error_view_body',
      'Go back and try again. If it keeps happening, restart Liso.',
    );
    // It can land where there is no Directionality or Material above it.
    return Directionality(
      textDirection: Directionality.maybeOf(context) ?? TextDirection.ltr,
      child: Material(
        type: MaterialType.transparency,
        child: Semantics(
          container: true,
          label: '$title. $body',
          child: ExcludeSemantics(
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onLongPress: kDebugMode
                  ? () => Clipboard.setData(
                      ClipboardData(
                        text:
                            '${details.exceptionAsString()}\n\n'
                            '${details.stack}',
                      ),
                    )
                  : null,
              child: LayoutBuilder(
                builder: (context, c) {
                  final full =
                      c.hasBoundedHeight &&
                      c.maxHeight >= 240 &&
                      c.hasBoundedWidth &&
                      c.maxWidth >= 260;
                  final box = Container(
                    width: c.hasBoundedWidth ? c.maxWidth : null,
                    height: c.hasBoundedHeight ? c.maxHeight : null,
                    decoration: BoxDecoration(
                      color: cs.surfaceContainerHigh,
                      borderRadius: BorderRadius.circular(full ? 0 : 16),
                    ),
                    alignment: Alignment.center,
                    child: full
                        ? SingleChildScrollView(
                            padding: const EdgeInsets.all(32),
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Container(
                                  width: 72,
                                  height: 72,
                                  decoration: BoxDecoration(
                                    color: cs.errorContainer,
                                    shape: BoxShape.circle,
                                  ),
                                  child: Icon(
                                    Symbols.sentiment_dissatisfied_rounded,
                                    size: 36,
                                    color: cs.onErrorContainer,
                                  ),
                                ),
                                const SizedBox(height: 20),
                                Text(
                                  title,
                                  textAlign: TextAlign.center,
                                  style: theme.textTheme.titleLarge?.copyWith(
                                    color: cs.onSurface,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                                const SizedBox(height: 8),
                                Text(
                                  body,
                                  textAlign: TextAlign.center,
                                  style: theme.textTheme.bodyMedium?.copyWith(
                                    color: cs.onSurfaceVariant,
                                  ),
                                ),
                                if (kDebugMode) ...[
                                  const SizedBox(height: 24),
                                  Text(
                                    '${details.exceptionAsString()}\n\n'
                                    '${details.stack}',
                                    style: theme.textTheme.bodySmall?.copyWith(
                                      fontFamily: 'monospace',
                                      color: cs.onSurfaceVariant,
                                    ),
                                  ),
                                ],
                              ],
                            ),
                          )
                        : Padding(
                            padding: const EdgeInsets.all(8),
                            child: Icon(
                              Symbols.error_rounded,
                              size: 24,
                              color: cs.error,
                            ),
                          ),
                  );
                  return box;
                },
              ),
            ),
          ),
        ),
      ),
    );
  }
}
