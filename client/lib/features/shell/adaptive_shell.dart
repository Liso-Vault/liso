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

/// True on phones, where the floating tab bar replaces the navigation rail.
/// Width of the list column in list + detail screens (Vault, 2FA, Files) on wide screens.
const double masterListWidth = 400;

bool isPhoneLayout(BuildContext context) =>
    MediaQuery.sizeOf(context).width < mediumBreakpoint;

/// Back from Settings on phones: to the tab it was opened from.
void leaveSettings(BuildContext context) =>
    StatefulNavigationShell.maybeOf(context)
        ?.goBranch(ShellBranch.lastPhoneTab);

/// Top-right actions of the main screens: the Settings gear on phones (Settings has no tab
/// there) and Lock on tablets and desktops (the sidebar has no room for it at the bottom).
class ShellActions extends ConsumerWidget {
  const ShellActions({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (!isPhoneLayout(context)) {
      return Padding(
        padding: const EdgeInsetsDirectional.only(end: 8),
        child: IconButton(
          key: const Key('shell.lock'),
          tooltip: t('lock_vault'),
          icon: const Icon(Symbols.lock_rounded),
          onPressed: () => ref.read(lisoOrNullProvider)?.lock(),
        ),
      );
    }
    return Padding(
      padding: const EdgeInsetsDirectional.only(end: 8),
      child: IconButton(
        key: const Key('shell.settings'),
        tooltip: t('settings'),
        icon: const Icon(Symbols.settings_rounded),
        onPressed: () =>
            StatefulNavigationShell.maybeOf(context)
                ?.goBranch(ShellBranch.settings),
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

  void _go(int i) =>
      shell.goBranch(i, initialLocation: i == shell.currentIndex);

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
      child: Focus(autofocus: true, child: shell),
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
                onSelected: _go,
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
