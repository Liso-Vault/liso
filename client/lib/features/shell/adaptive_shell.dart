// SPDX-License-Identifier: AGPL-3.0-only
import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:liso_sdk/liso_sdk.dart';
import 'package:material_ui/material_ui.dart';
import 'package:material_symbols_icons/symbols.dart';

import '../../l10n/l10n.dart';
import '../../state/providers.dart';
import '../../ui/adaptive_sheet.dart';
import '../../ui/floating_tab_bar.dart';
import '../../ui/snack.dart';
import '../../ui/spinning.dart';
import '../whats_new/whats_new_sheet.dart';
import 'command_palette.dart';
import 'sidebar.dart';

/// A destination; the selected state fills the icon (navigation themes set `fill: 1`).
class _Dest {
  const _Dest(this.icon, this.labelKey);
  final IconData icon;
  final String labelKey;
}

const List<_Dest> _destinations = [
  _Dest(Symbols.shield_lock_rounded, 'vault'),
  _Dest(Symbols.pin_rounded, 'two_factor'),
  _Dest(Symbols.folder_rounded, 'files'),
  _Dest(Symbols.ecg_heart_rounded, 'health'),
  _Dest(Symbols.settings_rounded, 'settings'),
];

/// Branch indexes of the shell routes (see `router.dart`).
abstract final class ShellBranch {
  static const int vault = 0;
  static const int otp = 1;
  static const int files = 2;
  static const int health = 3;
  static const int settings = 4;

  /// Tools with their own place in the tablet/desktop sidebar (on phones they open from
  /// Settings).
  static const int generator = 5;
  static const int cipher = 6;
  static const int account = 7;

  /// AI Agents (desktop apps only; see `features/agents`).
  static const int agents = 8;

  /// Tabs in the phone's floating bar: Vault, 2FA, Files. Health lives in Settings there and
  /// Settings opens from the gear at the top right of each tab.
  static const int phoneTabs = 3;

  /// The phone tab Settings returns to.
  static int lastPhoneTab = vault;
}

const Set<String> _phoneTabRoots = {'/vault', '/otp', '/files'};

/// Root path of each shell branch (see `router.dart`), indexed by [ShellBranch].
const List<String> shellBranchRoots = [
  '/vault',
  '/otp',
  '/files',
  '/health',
  '/settings',
  '/generator',
  '/cipher',
  '/account',
  '/agents',
];

/// "Tap the current tab again to go to the top": one scroll controller per shell branch for
/// that branch's main list. A screen attaches [controllerFor] its branch to its main
/// scrollable; tapping the selected tab (or sidebar entry) while the branch is at its root
/// scrolls it to the top. The controllers live as long as the app, like the shell.
abstract final class TabReselect {
  static final Map<int, ScrollController> _controllers = {};

  static ScrollController controllerFor(int branch) =>
      _controllers.putIfAbsent(branch, ScrollController.new);

  /// Whether a tap on [branch] is a reselect: it is the current branch and showing its root.
  static bool isReselect(int branch, int currentBranch, String location) =>
      branch == currentBranch &&
      branch < shellBranchRoots.length &&
      location == shellBranchRoots[branch];

  /// Scrolls every list attached to [branch] to the top.
  static void scrollToTop(int branch, {bool reduceMotion = false}) {
    final c = _controllers[branch];
    if (c == null) return;
    for (final p in [...c.positions]) {
      if (p.pixels <= p.minScrollExtent) continue;
      if (reduceMotion) {
        p.jumpTo(p.minScrollExtent);
      } else {
        p.animateTo(
          p.minScrollExtent,
          duration: const Duration(milliseconds: 300),
          curve: Curves.easeOutCubic,
        );
      }
    }
  }
}

/// True on phones, where the floating tab bar replaces the navigation rail.
/// Width of the list column in list + detail screens (Vault, 2FA, Files) on wide screens.
const double masterListWidth = 400;

bool isPhoneLayout(BuildContext context) =>
    MediaQuery.sizeOf(context).width < mediumBreakpoint;

/// Back from Settings on phones: to the tab it was opened from.
void leaveSettings(BuildContext context) =>
    StatefulNavigationShell.maybeOf(context)
        ?.goBranch(ShellBranch.lastPhoneTab);

/// Cloud/self-host sync status button in the main screens' app bars. Hidden in local-only mode.
class SyncIndicator extends ConsumerWidget {
  const SyncIndicator({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final liso = ref.watch(lisoOrNullProvider);
    if (liso == null || liso.isLocalOnly) return const SizedBox.shrink();
    final s = ref.watch(syncStatusProvider).socket;
    final (icon, key) = switch (s) {
      AccountSocketStatus.connected => (Symbols.cloud_done_rounded, 'synced'),
      AccountSocketStatus.connecting => (Symbols.cloud_sync_rounded, 'syncing'),
      _ => (Symbols.cloud_off_rounded, 'offline'),
    };
    final syncing = ref.watch(manualSyncProvider);
    final offline = !syncing && s != AccountSocketStatus.connected && s != AccountSocketStatus.connecting;
    return IconButton(
      key: const Key('vault.sync'),
      tooltip: syncing ? t('syncing') : t(key),
      icon: syncing
          ? const Spinning(
              spinning: true,
              child: Icon(Symbols.sync_rounded, size: 22),
            )
          : Icon(
              icon,
              size: 22,
              color: offline ? Theme.of(context).colorScheme.error : null,
            ),
      onPressed: syncing
          ? null
          : () => ref
                .read(manualSyncProvider.notifier)
                .run(liso.syncNow)
                .catchError((Object _) {}),
    );
  }
}

/// Top-right actions of the main screens: Sync status (when syncing with a server) plus the
/// Settings gear on phones (Settings has no tab there) or Lock on tablets and desktops.
class ShellActions extends ConsumerWidget {
  const ShellActions({super.key, this.showSync = true});

  final bool showSync;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final phone = isPhoneLayout(context);
    return Padding(
      padding: const EdgeInsetsDirectional.only(end: 4),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (showSync) const SyncIndicator(),
          if (phone)
            IconButton(
              key: const Key('shell.settings'),
              tooltip: t('settings'),
              icon: const Icon(Symbols.settings_rounded),
              onPressed: () => StatefulNavigationShell.maybeOf(
                context,
              )?.goBranch(ShellBranch.settings),
            )
          else
            IconButton(
              key: const Key('shell.lock'),
              tooltip: t('lock_vault'),
              icon: const Icon(Symbols.lock_rounded),
              onPressed: () => ref.read(lisoOrNullProvider)?.lock(),
            ),
        ],
      ),
    );
  }
}

/// Floating tab bar on phones (Vault, 2FA, Files; Settings and Health from the top-right gear);
/// navigation rail on tablets and desktops, plus Cmd/Ctrl+K (palette), Cmd/Ctrl+N (new item) and
/// Cmd/Ctrl+L (lock).
class AdaptiveShell extends ConsumerWidget {
  const AdaptiveShell({super.key, required this.shell, required this.location});
  final StatefulNavigationShell shell;

  /// The current path, to show the phone tab bar only on the tab screens themselves.
  final String location;

  void _go(BuildContext context, int i) {
    if (TabReselect.isReselect(i, shell.currentIndex, location)) {
      TabReselect.scrollToTop(
        i,
        reduceMotion: MediaQuery.disableAnimationsOf(context),
      );
      return;
    }
    shell.goBranch(i, initialLocation: i == shell.currentIndex);
  }

  void _onSyncEvent(BuildContext context, SyncEvent? e) {
    if (e is SyncUnverifiedEpochSigner) {
      // C6d (D3): warn, don't block. The vault screen keeps a callout until verified.
      showSnack(
        context,
        t('sync_unverified_signer'),
        actionLabel: t('open'),
        onAction: () {
          if (context.mounted) context.go('/settings/vaults/${e.vaultId}');
        },
      );
      return;
    }
    final msg = switch (e) {
      SyncRollbackDetected() => t('sync_rollback_warning'),
      SyncMutationRejected() => t('sync_change_rejected'),
      SyncRecordMerged() => t('sync_merged'),
      SyncInviteReceived() => t('sync_invite_received'),
      SyncOtherDeviceRevoked() => t('sync_other_device_revoked'),
      _ => null,
    };
    if (msg != null) showSnack(context, msg);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.listen(syncStatusProvider, (prev, next) {
      if (!identical(prev?.lastEvent, next.lastEvent)) {
        _onSyncEvent(context, next.lastEvent);
      }
    });
    final liso = ref.watch(lisoOrNullProvider);
    if (liso == null || !liso.isUnlocked) return const Scaffold();
    final width = MediaQuery.sizeOf(context).width;
    final meta =
        defaultTargetPlatform == TargetPlatform.macOS ||
        defaultTargetPlatform == TargetPlatform.iOS;
    SingleActivator key(LogicalKeyboardKey k) =>
        SingleActivator(k, meta: meta, control: !meta);
    final body = CallbackShortcuts(
      bindings: {
        key(LogicalKeyboardKey.keyK): () =>
            unawaited(showCommandPalette(context, ref)),
        key(LogicalKeyboardKey.keyL): () => unawaited(liso.lock()),
        key(LogicalKeyboardKey.keyN): () => context.go('/vault/new'),
      },
      child: Focus(
        autofocus: true,
        // What's new after an update: once, over whichever tab is open.
        child: Stack(
          fit: StackFit.passthrough,
          children: [shell, const WhatsNewHost()],
        ),
      ),
    );
    if (width < mediumBreakpoint) {
      if (shell.currentIndex < ShellBranch.phoneTabs) {
        ShellBranch.lastPhoneTab = shell.currentIndex;
      }
      final keyboard = MediaQuery.viewInsetsOf(context).bottom > 0;
      final showBar = _phoneTabRoots.contains(location) && !keyboard;
      return Scaffold(
        extendBody: true,
        body: FloatingTabScope(
          visible: showBar,
          bottomGap: math.max(
            MediaQuery.paddingOf(context).bottom,
            FloatingTabBarMetrics.minBottomGap,
          ),
          endInset: Directionality.of(context) == TextDirection.rtl
              ? MediaQuery.paddingOf(context).left
              : MediaQuery.paddingOf(context).right,
          child: body,
        ),
        bottomNavigationBar: showBar
            ? FloatingTabBar(
                currentIndex: shell.currentIndex,
                onSelected: (i) => _go(context, i),
                destinations: [
                  for (var i = 0; i < ShellBranch.phoneTabs; i++)
                    FloatingTabDestination(
                      key: Key('tab.${_destinations[i].labelKey}'),
                      icon: _destinations[i].icon,
                      label: t(_destinations[i].labelKey),
                    ),
                ],
              )
            : null,
      );
    }
    return Scaffold(
      body: Row(
        children: [
          Sidebar(
            extended: width >= 1200,
            shell: shell,
            location: location,
            onCommandPalette: () => showCommandPalette(context, ref),
            shortcut: meta ? 'Cmd K' : 'Ctrl K',
          ),
          const VerticalDivider(width: 1),
          Expanded(child: body),
        ],
      ),
    );
  }
}
