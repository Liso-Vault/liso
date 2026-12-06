// SPDX-License-Identifier: AGPL-3.0-only
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:liso_sdk/liso_sdk.dart';
import 'package:material_ui/material_ui.dart';
import 'package:material_symbols_icons/symbols.dart';

import '../../l10n/l10n.dart';
import '../../state/providers.dart';
import '../../state/vault_repository.dart';
import '../../ui/snack.dart';
import '../../ui/theme.dart';
import '../../ui/widgets.dart';
import '../agents/agents_controller.dart';
import '../cloud/billing.dart' show billingStatusProvider;
import '../cloud/cloud_plan.dart';
import '../vault/folder_actions.dart';
import '../vault/vault_state.dart';
import 'adaptive_shell.dart';

/// Tablet and desktop navigation, like a Finder sidebar. Extended (≥1200 px): sections with
/// labels: the main places, Favorites and the folders, the tools, then Account and Settings.
/// Compact: the same places as icons with short labels (folders are in the vault's filter).
class Sidebar extends ConsumerWidget {
  const Sidebar({
    super.key,
    required this.extended,
    required this.shell,
    required this.location,
    required this.onCommandPalette,
    required this.shortcut,
  });

  final bool extended;
  final StatefulNavigationShell shell;
  final String location;
  final VoidCallback onCommandPalette;
  final String shortcut;

  void _branch(int i) {
    if (TabReselect.isReselect(i, shell.currentIndex, location)) {
      TabReselect.scrollToTop(i);
      return;
    }
    shell.goBranch(i, initialLocation: i == shell.currentIndex);
  }

  /// Opens the vault list with a filter (all items, favorites or a folder).
  void _vault(WidgetRef ref, {bool favorites = false, FolderNode? folder}) {
    final n = ref.read(vaultFilterProvider.notifier);
    final f = ref.read(vaultFilterProvider);
    // The place already showing (same filter, list at its root): back to the top instead.
    if (f.favorites == favorites &&
        f.folderId == folder?.id &&
        TabReselect.isReselect(
          ShellBranch.vault,
          shell.currentIndex,
          location,
        )) {
      TabReselect.scrollToTop(ShellBranch.vault);
    }
    n.set(
      f.copyWith(
        favorites: favorites,
        folderId: folder?.id,
        clearFolder: folder == null,
        vaultId: folder?.vaultId,
        clearVault: folder == null && f.folderId != null,
      ),
    );
    ref.read(selectedItemProvider.notifier).select(null);
    shell.goBranch(ShellBranch.vault, initialLocation: true);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final branch = shell.currentIndex;
    final filter = ref.watch(vaultFilterProvider);
    final onVault = branch == ShellBranch.vault;
    final vaultAll = onVault && !filter.favorites && filter.folderId == null;
    final onAccount = branch == ShellBranch.account;
    final onSettings = branch == ShellBranch.settings;
    final agentsWaiting = agentsPageAvailable
        ? ref.watch(pendingAgentApprovalsProvider)
        : 0;

    if (!extended) {
      Widget icon(
        String key,
        IconData icon,
        String label,
        bool selected,
        VoidCallback onTap,
      ) => _RailButton(
        key: Key('nav.$key'),
        icon: icon,
        label: label,
        selected: selected,
        onTap: onTap,
      );
      return SizedBox(
        width: 88,
        child: Material(
          color: scheme.surface,
          child: SafeArea(
            right: false,
            child: Column(
              children: [
                const SizedBox(height: 12),
                const LisoLogo(size: 32),
                const SizedBox(height: 8),
                IconButton(
                  tooltip: '${t('command_palette')} ($shortcut)',
                  icon: const Icon(Symbols.search_rounded),
                  onPressed: onCommandPalette,
                ),
                const SizedBox(height: 4),
                Expanded(
                  child: ListView(
                    padding: EdgeInsets.zero,
                    children: [
                      icon(
                        'vault',
                        Symbols.shield_lock_rounded,
                        t('vault'),
                        onVault,
                        () => _vault(ref),
                      ),
                      icon(
                        'two_factor',
                        Symbols.pin_rounded,
                        t('two_factor'),
                        branch == ShellBranch.otp,
                        () => _branch(ShellBranch.otp),
                      ),
                      icon(
                        'files',
                        Symbols.folder_rounded,
                        t('files'),
                        branch == ShellBranch.files,
                        () => _branch(ShellBranch.files),
                      ),
                      icon(
                        'health',
                        Symbols.ecg_heart_rounded,
                        t('health'),
                        branch == ShellBranch.health,
                        () => _branch(ShellBranch.health),
                      ),
                      const Padding(
                        padding: EdgeInsets.symmetric(
                          horizontal: 24,
                          vertical: 8,
                        ),
                        child: Divider(height: 1),
                      ),
                      icon(
                        'generator',
                        Symbols.password_rounded,
                        t('generator'),
                        branch == ShellBranch.generator,
                        () => _branch(ShellBranch.generator),
                      ),
                      icon(
                        'cipher',
                        Symbols.enhanced_encryption_rounded,
                        t('encrypt'),
                        branch == ShellBranch.cipher,
                        () => _branch(ShellBranch.cipher),
                      ),
                      if (agentsPageAvailable)
                        Badge(
                          isLabelVisible: agentsWaiting > 0,
                          label: Text('$agentsWaiting'),
                          offset: const Offset(-20, 4),
                          child: icon(
                            'agents',
                            Symbols.smart_toy_rounded,
                            t('ai_agents'),
                            branch == ShellBranch.agents,
                            () => _branch(ShellBranch.agents),
                          ),
                        ),
                    ],
                  ),
                ),
                icon(
                  'account',
                  Symbols.account_circle_rounded,
                  t('account'),
                  onAccount,
                  () => _branch(ShellBranch.account),
                ),
                icon(
                  'settings',
                  Symbols.settings_rounded,
                  t('settings'),
                  onSettings,
                  () => _branch(ShellBranch.settings),
                ),
                const SizedBox(height: 12),
              ],
            ),
          ),
        ),
      );
    }

    // Liso Cloud Free and trial: a quiet, always-there way to the plans (PLAN §10.2). Hidden
    // once store billing reports an active purchase, even before the server has recorded it
    // (the server can still say `trial` for a while after a purchase or restore).
    final planInfo = ref.watch(cloudPlanProvider).value;
    final storeActive = ref.watch(billingStatusProvider).value?.active == true;
    final upgrade =
        planInfo != null &&
        !storeActive &&
        (planInfo.isFree || planInfo.inTrial);
    final folders = ref.watch(folderTreeProvider);
    final multiVault = ref.watch(vaultsProvider).length > 1;
    final repo = ref.watch(vaultRepositoryProvider);
    return SizedBox(
      width: 264,
      child: Material(
        color: scheme.surface,
        child: SafeArea(
          right: false,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 16, 16, 12),
                child: Row(
                  children: [
                    const LisoLogo(size: 32),
                    const SizedBox(width: 12),
                    Text(
                      t('app_name'),
                      style: theme.textTheme.titleLarge?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
                child: SearchPill(
                  label: t('search'),
                  shortcut: shortcut,
                  onTap: onCommandPalette,
                ),
              ),
              Expanded(
                child: ListView(
                  padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
                  children: [
                    _NavRow(
                      key: const Key('nav.vault'),
                      icon: Symbols.shield_lock_rounded,
                      label: t('all_items'),
                      selected: vaultAll,
                      onTap: () => _vault(ref),
                    ),
                    _NavRow(
                      key: const Key('nav.two_factor'),
                      icon: Symbols.pin_rounded,
                      label: t('two_factor'),
                      selected: branch == ShellBranch.otp,
                      onTap: () => _branch(ShellBranch.otp),
                    ),
                    _NavRow(
                      key: const Key('nav.files'),
                      icon: Symbols.folder_rounded,
                      label: t('files'),
                      selected: branch == ShellBranch.files,
                      onTap: () => _branch(ShellBranch.files),
                    ),
                    _NavRow(
                      key: const Key('nav.health'),
                      icon: Symbols.ecg_heart_rounded,
                      label: t('password_health'),
                      selected: branch == ShellBranch.health,
                      onTap: () => _branch(ShellBranch.health),
                    ),
                    _Header(
                      t('collections'),
                      action: IconButton(
                        key: const Key('nav.new_folder'),
                        tooltip: t('new_folder'),
                        visualDensity: VisualDensity.compact,
                        iconSize: 20,
                        icon: const Icon(Symbols.create_new_folder_rounded),
                        onPressed: () async {
                          final liso = ref.read(lisoProvider).requireValue;
                          final vaultId =
                              filter.vaultId ??
                              ref
                                  .read(vaultRepositoryProvider)
                                  ?.defaultVaultId() ??
                              liso.personalVaultId;
                          final id = await newFolderDialog(
                            context,
                            ref,
                            vaultId: vaultId,
                          );
                          if (id == null) return;
                          final node = ref
                              .read(folderTreeProvider)
                              .where((n) => n.id == id)
                              .firstOrNull;
                          if (node != null) _vault(ref, folder: node);
                        },
                      ),
                    ),
                    _NavRow(
                      key: const Key('nav.favorites'),
                      icon: Symbols.star_rounded,
                      label: t('favorites'),
                      selected:
                          onVault &&
                          filter.favorites &&
                          filter.folderId == null,
                      onTap: () => _vault(ref, favorites: true),
                    ),
                    for (final n in folders)
                      _FolderRow(
                        node: n,
                        subtitle: multiVault && n.depth == 0
                            ? repo?.vaultName(n.vaultId)
                            : null,
                        selected: onVault && filter.folderId == n.id,
                        onTap: () => _vault(ref, folder: n),
                      ),
                    if (folders.isEmpty)
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                        child: Text(
                          t('no_folders_hint'),
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                    _Header(t('tools')),
                    _NavRow(
                      key: const Key('nav.generator'),
                      icon: Symbols.password_rounded,
                      label: t('password_generator'),
                      selected: branch == ShellBranch.generator,
                      onTap: () => _branch(ShellBranch.generator),
                    ),
                    _NavRow(
                      key: const Key('nav.cipher'),
                      icon: Symbols.enhanced_encryption_rounded,
                      label: t('encryption_tool'),
                      selected: branch == ShellBranch.cipher,
                      onTap: () => _branch(ShellBranch.cipher),
                    ),
                    if (agentsPageAvailable)
                      _NavRow(
                        key: const Key('nav.agents'),
                        icon: Symbols.smart_toy_rounded,
                        label: t('ai_agents'),
                        subtitle: agentsWaiting > 0
                            ? t(
                                'agents_waiting',
                                args: {'count': '$agentsWaiting'},
                              )
                            : null,
                        selected: branch == ShellBranch.agents,
                        onTap: () => _branch(ShellBranch.agents),
                      ),
                  ],
                ),
              ),
              const Divider(height: 1),
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
                child: Column(
                  children: [
                    if (upgrade) ...[
                      SidebarUpgradeCard(
                        key: const Key('nav.upgrade'),
                        info: planInfo,
                        onTap: () => context.go(
                          paywallLocation(
                            context,
                            reason: PaywallReason.upgradeButton,
                          ),
                        ),
                      ),
                      const SizedBox(height: 8),
                    ],
                    _NavRow(
                      key: const Key('nav.account'),
                      icon: Symbols.account_circle_rounded,
                      label: t('account'),
                      selected: onAccount,
                      onTap: () => _branch(ShellBranch.account),
                    ),
                    _NavRow(
                      key: const Key('nav.settings'),
                      icon: Symbols.settings_rounded,
                      label: t('settings'),
                      selected: onSettings,
                      onTap: () => _branch(ShellBranch.settings),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Header extends StatelessWidget {
  const _Header(this.label, {this.action});
  final String label;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsetsDirectional.fromSTEB(16, 18, 4, 4),
      child: SizedBox(
        height: 32,
        child: Row(
          children: [
            Expanded(
              child: Text(
                label,
                style: theme.textTheme.labelMedium?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
            ?action,
          ],
        ),
      ),
    );
  }
}

/// The Premium upsell at the foot of the extended sidebar: a tinted card with the crown, the
/// call to action, and on a trial the days left with a bar that drains as the trial runs out.
class SidebarUpgradeCard extends StatelessWidget {
  const SidebarUpgradeCard({
    super.key,
    required this.info,
    required this.onTap,
  });

  final CloudPlanInfo info;
  final VoidCallback onTap;

  /// Trial length the bar measures against (the server's default trial).
  static const _trialDays = 14;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final daysLeft = info.trialDaysLeft(DateTime.now());
    final total = daysLeft == null || daysLeft <= _trialDays
        ? _trialDays
        : daysLeft;
    final urgent = daysLeft != null && daysLeft <= 3;
    final accent = urgent ? scheme.error : scheme.primary;
    return Material(
      color: Color.alphaBlend(
        accent.withValues(alpha: 0.10),
        scheme.surfaceContainerLow,
      ),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: accent.withValues(alpha: 0.28)),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 12, 12, 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Container(
                    width: 36,
                    height: 36,
                    decoration: BoxDecoration(
                      color: accent.withValues(alpha: 0.16),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Icon(
                      Symbols.workspace_premium_rounded,
                      size: 22,
                      fill: 1,
                      color: accent,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          t('upgrade_to_premium'),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodyMedium?.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        if (daysLeft != null)
                          Text(
                            tp('plan_trial_days', daysLeft),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: urgent
                                  ? scheme.error
                                  : scheme.onSurfaceVariant,
                              fontWeight: urgent ? FontWeight.w700 : null,
                            ),
                          ),
                      ],
                    ),
                  ),
                  Icon(
                    Symbols.chevron_right_rounded,
                    size: 20,
                    color: scheme.onSurfaceVariant,
                  ),
                ],
              ),
              if (daysLeft != null) ...[
                const SizedBox(height: 10),
                ClipRRect(
                  borderRadius: BorderRadius.circular(99),
                  child: LinearProgressIndicator(
                    value: daysLeft / total,
                    minHeight: 4,
                    color: accent,
                    backgroundColor: accent.withValues(alpha: 0.14),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// A sidebar row: icon and label, a soft pill when selected.
class _NavRow extends StatelessWidget {
  const _NavRow({
    super.key,
    required this.icon,
    required this.label,
    required this.selected,
    required this.onTap,
    this.subtitle,
    this.indent = 0,
    this.highlight = false,
    this.onSecondaryTapUp,
    this.onLongPress,
  });

  final IconData icon;
  final String label;
  final String? subtitle;
  final bool selected;
  final VoidCallback onTap;
  final double indent;

  /// A drop target under the pointer.
  final bool highlight;
  final GestureTapUpCallback? onSecondaryTapUp;
  final VoidCallback? onLongPress;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final fg = selected ? scheme.primary : scheme.onSurface;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 1),
      child: Material(
        color: selected
            ? scheme.primary.withValues(alpha: 0.12)
            : highlight
            ? scheme.primary.withValues(alpha: 0.08)
            : Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
          side: highlight
              ? BorderSide(color: scheme.primary, width: 1.5)
              : BorderSide.none,
        ),
        clipBehavior: Clip.antiAlias,
        child: GestureDetector(
          onSecondaryTapUp: onSecondaryTapUp,
          child: InkWell(
            onTap: onTap,
            onLongPress: onLongPress,
            child: Padding(
              padding: EdgeInsetsDirectional.fromSTEB(14 + indent, 10, 12, 10),
              child: Row(
                children: [
                  Icon(icon, size: 22, color: fg, fill: selected ? 1 : 0),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodyMedium?.copyWith(
                            color: fg,
                            fontWeight: selected
                                ? FontWeight.w700
                                : FontWeight.w500,
                          ),
                        ),
                        if (subtitle != null && subtitle!.isNotEmpty)
                          Text(
                            subtitle!,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: scheme.onSurfaceVariant,
                            ),
                          ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// A folder in the sidebar: opens it, right-click or long-press for Rename/Delete, and items
/// dragged from the list drop into it.
class _FolderRow extends ConsumerWidget {
  const _FolderRow({
    required this.node,
    required this.selected,
    required this.onTap,
    this.subtitle,
  });
  final FolderNode node;
  final bool selected;
  final VoidCallback onTap;
  final String? subtitle;

  @override
  Widget build(BuildContext context, WidgetRef ref) => DragTarget<VaultItem>(
    onWillAcceptWithDetails: (d) =>
        d.data.vaultId == node.vaultId && d.data.item.folderId != node.id,
    onAcceptWithDetails: (d) async {
      try {
        await ref
            .read(lisoProvider)
            .requireValue
            .items
            .moveToFolder(d.data.vaultId, d.data.item.id, node.id);
        if (context.mounted) {
          showSnack(context, t('moved_to_folder', args: {'name': node.name}));
        }
      } on Object catch (e) {
        if (context.mounted) showError(context, e);
      }
    },
    builder: (context, candidates, _) => _NavRow(
      key: Key('nav.folder.${node.id}'),
      icon: selected ? Symbols.folder_open_rounded : Symbols.folder_rounded,
      label: node.name,
      subtitle: subtitle,
      indent: node.depth * 16.0,
      selected: selected,
      highlight: candidates.isNotEmpty,
      onTap: onTap,
      onSecondaryTapUp: (d) => showFolderMenuAt(
        context,
        ref,
        d.globalPosition,
        node.vaultId,
        node.folder,
      ),
      onLongPress: () async {
        final box = context.findRenderObject()! as RenderBox;
        await showFolderMenuAt(
          context,
          ref,
          box.localToGlobal(box.size.centerRight(Offset.zero)),
          node.vaultId,
          node.folder,
        );
      },
    ),
  );
}

/// A compact-rail destination: icon in a pill with a short label below.
class _RailButton extends StatelessWidget {
  const _RailButton({
    super.key,
    required this.icon,
    required this.label,
    required this.selected,
    required this.onTap,
  });
  final IconData icon;
  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final fg = selected ? scheme.primary : scheme.onSurfaceVariant;
    return Tooltip(
      message: label,
      waitDuration: const Duration(milliseconds: 600),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(16),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 6),
          child: Column(
            children: [
              AnimatedContainer(
                duration: const Duration(milliseconds: 180),
                width: 56,
                height: 32,
                decoration: BoxDecoration(
                  color: selected
                      ? scheme.primary.withValues(alpha: 0.14)
                      : null,
                  borderRadius: BorderRadius.circular(16),
                ),
                child: Icon(icon, color: fg, fill: selected ? 1 : 0),
              ),
              const SizedBox(height: 4),
              Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
                style: theme.textTheme.labelSmall?.copyWith(
                  color: fg,
                  fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Mouse-driven desktops and the web drag items onto sidebar folders; touch screens keep
/// their drag gestures for scrolling and swiping.
bool get pointerDragsItems =>
    kIsWeb ||
    defaultTargetPlatform == TargetPlatform.macOS ||
    defaultTargetPlatform == TargetPlatform.windows ||
    defaultTargetPlatform == TargetPlatform.linux;

/// The search field look-alike at the top of the sidebar; opens the command palette.
class SearchPill extends StatelessWidget {
  const SearchPill({
    super.key,
    required this.label,
    required this.shortcut,
    required this.onTap,
  });
  final String label;
  final String shortcut;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final muted = scheme.onSurfaceVariant;
    return Material(
      color: softFill(scheme),
      shape: const StadiumBorder(),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
          child: Row(
            children: [
              Icon(Symbols.search_rounded, size: 20, color: muted),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  label,
                  style: theme.textTheme.bodyMedium?.copyWith(color: muted),
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                decoration: BoxDecoration(
                  color: scheme.onSurface.withValues(alpha: 0.08),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  shortcut,
                  style: theme.textTheme.labelSmall?.copyWith(color: muted),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
