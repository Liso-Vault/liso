// SPDX-License-Identifier: AGPL-3.0-only
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:liso_contracts/liso_contracts.dart';
import 'package:liso_sdk/liso_sdk.dart';
import 'package:material_ui/material_ui.dart';
import 'package:material_symbols_icons/symbols.dart';

import '../../l10n/l10n.dart';
import '../../state/providers.dart';
import '../../ui/adaptive_sheet.dart';
import '../../ui/dialogs.dart';
import '../../ui/snack.dart';
import '../../ui/widgets.dart';
import '../onboarding/onboarding_layout.dart';
import 'move_state.dart';
import '../../ui/insets.dart';

/// Banner shown while this account moved on another device and this one hasn't followed.
/// Tapping it opens [showFollowSheet].
class MovedBanner extends ConsumerWidget {
  const MovedBanner({
    super.key,
    this.padding = const EdgeInsets.fromLTRB(16, 8, 16, 8),
  });

  final EdgeInsets padding;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final n = ref.watch(movedNoticeProvider);
    if (n == null) return const SizedBox.shrink();
    return Padding(
      padding: padding,
      child: Callout(
        key: const Key('move.banner'),
        icon: Symbols.cloud_sync_rounded,
        title: t('move_follow_title', args: {'host': _targetName(ref, n)}),
        text: t('move_follow_banner'),
        action: FilledButton(
          onPressed: () => showFollowSheet(context, ref, n),
          child: Text(t('move_follow_switch')),
        ),
      ),
    );
  }
}

String _targetName(WidgetRef ref, MovedNotice n) =>
    n.toServer == cloudUrlOf(ref.read(appConfigProvider))
    ? t('liso_cloud')
    : hostOf(n.toServer);

/// "Your vault moved to Liso Cloud": switch this device, or later.
Future<void> showFollowSheet(
  BuildContext context,
  WidgetRef ref,
  MovedNotice n,
) async {
  final official = n.toServer == cloudUrlOf(ref.read(appConfigProvider));
  final when = DateTime.fromMillisecondsSinceEpoch(n.movedAt);
  final go = await showAdaptiveSheet<bool>(
    context,
    title: t('move_follow_title', args: {'host': _targetName(ref, n)}),
    builder: (c) => Padding(
      padding: const EdgeInsets.fromLTRB(20, 4, 20, 20),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            n.fromDevice == null
                ? t(
                    'move_follow_when',
                    args: {
                      'date': MaterialLocalizations.of(c)
                          .formatMediumDate(when),
                    },
                  )
                : t(
                    'move_follow_from',
                    args: {
                      'device': n.fromDevice!,
                      'date': MaterialLocalizations.of(c)
                          .formatMediumDate(when),
                    },
                  ),
          ),
          const SizedBox(height: 8),
          Text(t('move_follow_same_phrase')),
          if (!official) ...[
            const SizedBox(height: 12),
            Callout(
              icon: Symbols.warning_rounded,
              tone: CalloutTone.warning,
              text: t(
                'move_follow_other_server',
                args: {'host': hostOf(n.toServer)},
              ),
            ),
          ],
          const SizedBox(height: 20),
          FilledButton(
            key: const Key('move.follow'),
            onPressed: () => Navigator.pop(c, true),
            child: Text(t('move_follow_switch')),
          ),
          const SizedBox(height: 8),
          TextButton(
            onPressed: () => Navigator.pop(c, false),
            child: Text(t('move_later')),
          ),
        ],
      ),
    ),
  );
  if (go != true || !context.mounted) return;
  if (!official &&
      !await reauthenticate(
        context,
        ref,
        reason: t('move_follow_switch'),
        level: ReauthLevel.strong,
      )) {
    return;
  }
  if (!context.mounted) return;
  try {
    await runWithProgress(
      context,
      t('move_follow_switching'),
      () => followMove(ref, n),
    );
    if (context.mounted) {
      showSnack(
        context,
        t('move_follow_done', args: {'host': _targetName(ref, n)}),
        kind: SnackKind.success,
      );
    }
  } on Object catch (e) {
    if (context.mounted) showError(context, e);
  }
}

/// `/account/move/remove-old`: deletes the account on the old server after a move.
class RemoveOldCopyScreen extends ConsumerStatefulWidget {
  const RemoveOldCopyScreen({super.key});

  @override
  ConsumerState<RemoveOldCopyScreen> createState() =>
      _RemoveOldCopyScreenState();
}

class _RemoveOldCopyScreenState extends ConsumerState<RemoveOldCopyScreen> {
  Future<void> _remove() async {
    final liso = ref.read(lisoProvider).requireValue;
    final host = hostOf((await liso.moves.state())?.sourceUrl);
    if (!mounted) return;
    final ok = await confirmDialog(
      context,
      title: t('move_remove_title', args: {'host': host}),
      message: t('move_remove_confirm', args: {'host': host}),
      confirmLabel: t('delete'),
      destructive: true,
    );
    if (!ok || !mounted) return;
    if (!await reauthenticate(
      context,
      ref,
      reason: t('move_remove_title', args: {'host': host}),
    )) {
      return;
    }
    try {
      await liso.moves.removeOldCopy();
    } on LisoApiException catch (e) {
      if (e.code != ErrorCode.ownerTransferRequired || !mounted) rethrow;
      final all = await confirmDialog(
        context,
        title: t('owner_transfer_required'),
        message: t('move_remove_shared', args: {'host': host}),
        confirmLabel: t('delete_everything'),
        destructive: true,
      );
      if (!all) return;
      await liso.moves.removeOldCopy(deleteOwnedSharedVaults: true);
    }
    ref.invalidate(moveStateProvider);
    if (mounted) {
      showSnack(
        context,
        t('move_removed', args: {'host': host}),
        kind: SnackKind.success,
      );
      context.go('/account');
    }
  }

  @override
  Widget build(BuildContext context) {
    final st = ref.watch(moveStateProvider).value;
    final host = hostOf(st?.sourceUrl);
    final admin = ref.watch(lisoOrNullProvider)?.account?.info.isAdmin ?? false;
    return Scaffold(
      appBar: AppBar(title: Text(t('move_remove_title', args: {'host': host}))),
      body: PageBody(
        maxWidth: 560,
        child: ListView(
          padding: EdgeInsets.fromLTRB(
            20,
            8,
            20,
            bottomInset(context, extra: 40),
          ),
          children: [
            Text(t('move_remove_desc', args: {'host': host})),
            const SizedBox(height: 12),
            for (final k in [
              'move_remove_vaults',
              'move_remove_history',
              'move_remove_sends',
              'move_remove_devices',
            ])
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Icon(Symbols.remove_rounded, size: 20),
                    const SizedBox(width: 10),
                    Expanded(child: Text(t(k))),
                  ],
                ),
              ),
            if (admin) ...[
              const SizedBox(height: 12),
              Callout(icon: Symbols.dns_rounded, text: t('move_remove_admin')),
            ],
            const SizedBox(height: 24),
            Wrap(
              spacing: 8,
              alignment: WrapAlignment.end,
              children: [
                TextButton(
                  onPressed: () async {
                    await ref
                        .read(lisoProvider)
                        .requireValue
                        .moves
                        .clearState();
                    ref.invalidate(moveStateProvider);
                    if (context.mounted) context.go('/account');
                  },
                  child: Text(t('move_keep_old')),
                ),
                BusyButton(
                  key: const Key('move.remove_old'),
                  label: t('move_remove_button'),
                  onPressed: () async {
                    try {
                      await _remove();
                    } on Object catch (e) {
                      if (context.mounted) showError(context, e);
                    }
                  },
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// Account-page entry: "Move to Liso Cloud", a running move, or "Finish moving".
class MoveAccountRows extends ConsumerWidget {
  const MoveAccountRows({super.key, required this.rowBuilder});

  /// Builds a settings row (keeps the Account page's look).
  final Widget Function({
    required Key key,
    required IconData icon,
    required String title,
    required String subtitle,
    required VoidCallback onTap,
  })
  rowBuilder;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final liso = ref.watch(lisoOrNullProvider);
    final config = ref.watch(appConfigProvider);
    final run = ref.watch(moveRunProvider);
    final st = ref.watch(moveStateProvider).value;
    if (liso == null) return const SizedBox.shrink();
    if (run.running || run.error != null) {
      final f = run.progress?.fraction ?? 0;
      return rowBuilder(
        key: const Key('account.move_running'),
        icon: Symbols.cloud_upload_rounded,
        title: run.error != null ? t('move_paused') : t('move_moving'),
        subtitle: run.error != null
            ? t('move_tap_to_resume')
            : '${(f * 100).round()}%',
        onTap: () => context.go('/account/move'),
      );
    }
    if (st != null && st.isDone && st.sourceUrl != null) {
      return rowBuilder(
        key: const Key('account.move_finish'),
        icon: Symbols.task_alt_rounded,
        title: t('move_finish'),
        subtitle: t(
          'move_done_remove_old',
          args: {'host': hostOf(st.sourceUrl)},
        ),
        onTap: () => context.go('/account/move/remove-old'),
      );
    }
    if (!canMoveToCloud(config, liso)) return const SizedBox.shrink();
    return rowBuilder(
      key: const Key('account.move'),
      icon: Symbols.cloud_upload_rounded,
      title: t('move_title'),
      subtitle: liso.isLocalOnly
          ? t('move_entry_local')
          : t('move_entry_selfhosted'),
      onTap: () => context.go('/account/move'),
    );
  }
}

/// A secondary "Move to Liso Cloud" button for screens that need a sync server.
class MoveToCloudButton extends ConsumerWidget {
  const MoveToCloudButton({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (!canMoveToCloud(
      ref.watch(appConfigProvider),
      ref.watch(lisoOrNullProvider),
    )) {
      return const SizedBox.shrink();
    }
    return TextButton.icon(
      key: const Key('move.wall_button'),
      onPressed: () => context.go('/account/move'),
      icon: const Icon(Symbols.cloud_upload_rounded),
      label: Text(t('move_title')),
    );
  }
}
