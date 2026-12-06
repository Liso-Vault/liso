// SPDX-License-Identifier: AGPL-3.0-only
import 'dart:async';

import 'package:flutter/foundation.dart' show defaultTargetPlatform, kIsWeb;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:liso_sdk/liso_sdk.dart';
import 'package:material_ui/material_ui.dart';
import 'package:material_symbols_icons/symbols.dart';

import '../app/config.dart' show appVersionLabel;
import '../features/cloud/billing.dart' show billingProvider;
import '../features/cloud/cloud_plan.dart';
import '../l10n/l10n.dart';

enum SnackKind { info, success, error }

/// One toast at a time: a floating rounded card with a tinted icon badge per kind, centered
/// and width-capped on wide screens. Error toasts carry a copy button that copies
/// [errorReport]: the message, the optional technical [details], the app version and platform.
void showSnack(
  BuildContext context,
  String message, {
  SnackKind kind = SnackKind.info,
  String? actionLabel,
  VoidCallback? onAction,
  String? details,
}) {
  final m = ScaffoldMessenger.maybeOf(context);
  if (m == null) return;
  // A felt cue on phones (no-op on desktop and web): a firm tap for errors, a light one for
  // successes, none for plain info.
  if (kind == SnackKind.error) {
    unawaited(HapticFeedback.heavyImpact());
  } else if (kind == SnackKind.success) {
    unawaited(HapticFeedback.lightImpact());
  }
  final theme = Theme.of(context);
  final scheme = theme.colorScheme;
  final dark = theme.brightness == Brightness.dark;
  final accent = switch (kind) {
    SnackKind.info => dark ? scheme.onSurfaceVariant : scheme.onInverseSurface,
    SnackKind.success => dark ? scheme.primary : scheme.inversePrimary,
    SnackKind.error => dark ? scheme.error : const Color(0xFFFF8A80),
  };
  final screen = MediaQuery.sizeOf(context).width;
  m
    ..hideCurrentSnackBar()
    ..showSnackBar(
      SnackBar(
        behavior: SnackBarBehavior.floating,
        width: screen > 640 ? 440 : null,
        duration: kind == SnackKind.error || onAction != null
            ? const Duration(seconds: 5)
            : const Duration(seconds: 3),
        action: onAction == null
            ? null
            : SnackBarAction(
                label: actionLabel ?? t('undo'),
                onPressed: onAction,
              ),
        padding: const EdgeInsets.fromLTRB(12, 12, 16, 12),
        content: Row(
          children: [
            Container(
              width: 32,
              height: 32,
              decoration: BoxDecoration(
                color: accent.withValues(alpha: 0.16),
                shape: BoxShape.circle,
              ),
              child: Icon(
                switch (kind) {
                  SnackKind.info => Symbols.info_rounded,
                  SnackKind.success => Symbols.check_rounded,
                  SnackKind.error => Symbols.error_rounded,
                },
                size: 19,
                weight: 600,
                color: accent,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(child: Text(message)),
            if (kind == SnackKind.error)
              _CopyErrorButton(
                report: errorReport(message, details: details),
                color: accent,
              ),
          ],
        ),
      ),
    );
}

void showError(BuildContext context, Object error) {
  // A Liso Cloud plan limit: offer the plans, with the reason, when billing is shown at all
  // (never on self-hosted or This Device Only).
  final reason = paywallReasonFor(error);
  final router = GoRouter.maybeOf(context);
  if (reason != null && router != null && _billingShown(context)) {
    final to = paywallLocation(context, reason: reason);
    showSnack(
      context,
      t(paywallReasonKey(reason)),
      kind: SnackKind.error,
      actionLabel: t('see_plans'),
      onAction: () => router.go(to),
    );
    return;
  }
  showSnack(
    context,
    describeError(error),
    kind: SnackKind.error,
    details: errorDetails(error),
  );
}

/// The technical side of [error] for the copy button: its type and full text. SDK and
/// platform errors carry no secrets (see [describeError]).
String errorDetails(Object error) {
  final text = error.toString();
  final type = error.runtimeType.toString();
  return text.startsWith(type) ? text : '$type: $text';
}

/// The text an error toast's copy button puts on the clipboard.
String errorReport(String message, {String? details}) {
  final platform = kIsWeb ? 'web' : defaultTargetPlatform.name;
  return [
    message,
    if (details != null && details.isNotEmpty && details != message)
      'Details: $details',
    'Liso $appVersionLabel · $platform · '
        '${DateTime.now().toUtc().toIso8601String()}',
  ].join('\n');
}

/// Copies an error report; the icon turns into a check for a moment so the toast stays up.
class _CopyErrorButton extends StatefulWidget {
  const _CopyErrorButton({required this.report, required this.color});

  final String report;
  final Color color;

  @override
  State<_CopyErrorButton> createState() => _CopyErrorButtonState();
}

class _CopyErrorButtonState extends State<_CopyErrorButton> {
  bool _copied = false;
  Timer? _reset;

  @override
  void dispose() {
    _reset?.cancel();
    super.dispose();
  }

  Future<void> _copy() async {
    await Clipboard.setData(ClipboardData(text: widget.report));
    if (!mounted) return;
    setState(() => _copied = true);
    _reset?.cancel();
    _reset = Timer(const Duration(seconds: 2), () {
      if (mounted) setState(() => _copied = false);
    });
  }

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsetsDirectional.only(start: 8),
    child: IconButton(
      tooltip: _copied ? t('copied_to_clipboard') : t('copy'),
      visualDensity: VisualDensity.compact,
      onPressed: _copy,
      icon: Icon(
        _copied ? Symbols.check_rounded : Symbols.content_copy_rounded,
        size: 18,
        color: widget.color,
      ),
    ),
  );
}

bool _billingShown(BuildContext context) {
  try {
    return ProviderScope.containerOf(
          context,
          listen: false,
        ).read(billingProvider) !=
        null;
  } on Object catch (_) {
    return false; // no ProviderScope above this context
  }
}

/// A user-facing message for an exception (never includes secrets: SDK errors carry none).
String describeError(Object e) => switch (e) {
  LisoAuthException(:final message) when message.contains('wrong password') =>
    t('incorrect_master_password'),
  LisoAuthException() => t('error_auth'),
  LisoClientOutdatedException() => t('error_outdated'),
  LisoApiException() when quotaReasonOf(e) == 'owner_needs_plan_sharing' => t(
    'error_owner_member_limit',
  ),
  LisoApiException() when quotaReasonOf(e) == 'daily_limit' => t(
    'error_daily_limit',
  ),
  LisoApiException(:final message) => t(
    'error_server',
    args: {'detail': _short(message)},
  ),
  LisoNetworkException() => t('no_internet_connection_desc'),
  LisoLockedException() => t('error_locked'),
  LisoDeviceRevokedException() => t('error_device_revoked'),
  LisoLegacyDataClearedException() => t('legacy_2_0_data_cleared_desc'),
  LisoSdkException(:final message) => t(
    'error_generic',
    args: {'detail': _short(message)},
  ),
  _ => t('error_generic', args: {'detail': _short(e.toString())}),
};

String _short(String s) {
  final i = s.indexOf(':');
  final m = i >= 0 && i < 40 ? s.substring(i + 1).trim() : s;
  return m.length > 160 ? '${m.substring(0, 160)}…' : m;
}
