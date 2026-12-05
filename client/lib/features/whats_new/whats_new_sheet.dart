// SPDX-License-Identifier: AGPL-3.0-only
// "What's new" after an update: the first unlock on a new app version shows what changed
// since the last version this device saw, once. A bottom sheet on phones, a dialog on wider
// screens. Never on the unlock screen, never over an agent approval, never on a fresh install.
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:liso_sdk/liso_sdk.dart' show LisoState;
import 'package:material_ui/material_ui.dart';
import 'package:material_symbols_icons/symbols.dart';

import '../../app/config.dart';
import '../../l10n/l10n.dart';
import '../../state/providers.dart';
import '../../ui/adaptive_sheet.dart';
import '../agents/approval_queue.dart';
import 'whats_new_changelog.dart';

/// Mount once anywhere under the unlocked shell (below ProviderScope and a Navigator). Renders
/// nothing; opens the sheet after a frame when there is something new to show.
class WhatsNewHost extends ConsumerStatefulWidget {
  const WhatsNewHost({
    super.key,
    this.currentVersion = appBuildName,
    this.changelog = whatsNewChangelog,
  });

  /// The running version (tests pass their own).
  final String currentVersion;
  final Map<String, List<WhatsNewLine>> changelog;

  @override
  ConsumerState<WhatsNewHost> createState() => _WhatsNewHostState();
}

class _WhatsNewHostState extends ConsumerState<WhatsNewHost> {
  /// Shown and dismissed, or nothing to show: done for this app run.
  bool _done = false;
  bool _open = false;

  void _maybeOpen() {
    if (_done || _open) return;
    _open = true;
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted) return;
      if (ref.read(lisoStateProvider) != LisoState.unlocked ||
          ref.read(agentApprovalQueueProvider).isNotEmpty) {
        _open = false; // the next rebuild (unlock, queue drained) tries again
        return;
      }
      final prefs = ref.read(prefsProvider);
      final lines = pendingWhatsNew(
        prefs,
        widget.currentVersion,
        changelog: widget.changelog,
      );
      if (lines.isEmpty) {
        _done = true;
        _open = false;
        return;
      }
      final seen = await showAdaptiveSheet<bool>(
        context,
        builder: (_) => WhatsNewSheet(
          version: widget.currentVersion.split(RegExp('[-+]')).first,
          lines: lines,
        ),
      );
      _open = false;
      // false: closed by a lock, so show it again after the next unlock. A swipe down or a
      // tap outside (null) counts as seen.
      if (seen == false) return;
      markWhatsNewSeen(prefs, widget.currentVersion);
      _done = true;
    });
  }

  @override
  Widget build(BuildContext context) {
    final unlocked = ref.watch(
      lisoStateProvider.select((s) => s == LisoState.unlocked),
    );
    final queueEmpty = ref.watch(
      agentApprovalQueueProvider.select((q) => q.isEmpty),
    );
    if (unlocked && queueEmpty) _maybeOpen();
    return const SizedBox.shrink();
  }
}

/// The sheet / dialog body: a badge, "What's new in Liso {version}", one row per change and
/// "Got it". Pops `true` on Got it and `false` when the vault locks underneath it.
class WhatsNewSheet extends ConsumerWidget {
  const WhatsNewSheet({super.key, required this.version, required this.lines});

  final String version;
  final List<WhatsNewLine> lines;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.listen(lisoStateProvider, (_, s) {
      if (s != LisoState.unlocked && context.mounted) {
        Navigator.of(context).pop(false);
      }
    });
    final theme = Theme.of(context);
    final c = theme.colorScheme;
    final wide = MediaQuery.sizeOf(context).width >= mediumBreakpoint;
    final rowStyle = theme.textTheme.bodyMedium?.copyWith(color: c.onSurface);
    return SingleChildScrollView(
      key: const Key('whats_new.sheet'),
      padding: EdgeInsets.fromLTRB(24, wide ? 28 : 0, 24, wide ? 24 : 16),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Center(
            child: Container(
              width: 64,
              height: 64,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                gradient: LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: [c.primaryContainer, c.tertiaryContainer],
                ),
              ),
              child: Icon(
                Symbols.auto_awesome_rounded,
                size: 32,
                color: c.onPrimaryContainer,
                fill: 1,
              ),
            ),
          ),
          const SizedBox(height: 16),
          Semantics(
            header: true,
            child: Text(
              t('whats_new_title', args: {'version': version}),
              textAlign: TextAlign.center,
              style: theme.textTheme.titleLarge?.copyWith(
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
          const SizedBox(height: 24),
          for (final (i, (icon, key)) in lines.indexed) ...[
            if (i > 0) const SizedBox(height: 12),
            Row(
              children: [
                Container(
                  width: 36,
                  height: 36,
                  decoration: BoxDecoration(
                    color: c.surfaceContainerHigh,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Icon(icon, size: 20, color: c.primary),
                ),
                const SizedBox(width: 14),
                Expanded(child: Text(t(key), style: rowStyle)),
              ],
            ),
          ],
          const SizedBox(height: 28),
          FilledButton(
            key: const Key('whats_new.got_it'),
            style: FilledButton.styleFrom(
              minimumSize: const Size.fromHeight(52),
            ),
            onPressed: () => Navigator.of(context).pop(true),
            child: Text(t('whats_new_got_it')),
          ),
        ],
      ),
    );
  }
}
