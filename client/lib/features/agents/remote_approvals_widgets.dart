// SPDX-License-Identifier: AGPL-3.0-only
// UI for agent approvals from other devices (plan 2026-12-04 §4.3, §4.4): the Settings ›
// Security section, the phone's one-time prompt (O3) and the unlock screen's banner.
import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:liso_sdk/liso_sdk.dart' show LisoState;
import 'package:material_ui/material_ui.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../l10n/l10n.dart';
import '../../state/providers.dart';
import '../../ui/adaptive_sheet.dart';
import '../../ui/snack.dart';
import '../../ui/spring_sheet.dart';
import '../settings/settings_tiles.dart';
import 'approval_queue.dart';
import 'remote_approvals_controller.dart';

/// Where the OS lets the user turn notifications back on, when url_launcher can open it.
Uri? get notificationSettingsUri {
  if (kIsWeb) return null;
  return switch (defaultTargetPlatform) {
    TargetPlatform.iOS => Uri.parse('app-settings:'),
    TargetPlatform.macOS => Uri.parse(
      'x-apple.systempreferences:com.apple.preference.notifications',
    ),
    TargetPlatform.windows => Uri.parse('ms-settings:notifications'),
    _ => null, // Android: no URL for an app's notification settings
  };
}

/// Settings › Security › Agent approvals. Hidden for local-only vaults and servers without
/// approvals.
class AgentApprovalsSection extends ConsumerStatefulWidget {
  const AgentApprovalsSection({super.key});

  @override
  ConsumerState<AgentApprovalsSection> createState() =>
      _AgentApprovalsSectionState();
}

class _AgentApprovalsSectionState extends ConsumerState<AgentApprovalsSection> {
  @override
  void initState() {
    super.initState();
    unawaited(ref.read(remoteApprovalsProvider.notifier).refresh());
  }

  Future<void> _toggle(bool on) async {
    final ctl = ref.read(remoteApprovalsProvider.notifier);
    try {
      if (on) {
        final r = await ctl.enable();
        if (!mounted) return;
        showSnack(
          context,
          r == ApproverEnableResult.blocked
              ? t('agent_approvals_on_blocked')
              : t('agent_approvals_on'),
          kind: SnackKind.success,
        );
      } else {
        await ctl.disable();
      }
    } on Object catch (e) {
      if (mounted) showError(context, e);
    }
  }

  /// Asks for notification permission, or opens the system settings where it was denied.
  Future<void> _turnOnNotifications() async {
    final opened = await ref
        .read(remoteApprovalsProvider.notifier)
        .turnOnNotifications();
    final uri = notificationSettingsUri;
    if (!opened && uri != null) {
      await launchUrl(uri).catchError((Object _) => false);
    }
  }

  Future<void> _remove(String deviceId) async {
    try {
      await ref.read(remoteApprovalsProvider.notifier).removeApprover(deviceId);
    } on Object catch (e) {
      if (mounted) showError(context, e);
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = ref.watch(remoteApprovalsProvider);
    if (!s.available) return const SizedBox.shrink();
    final ctl = ref.read(remoteApprovalsProvider.notifier);
    final scheme = Theme.of(context).colorScheme;
    final settingsUri = notificationSettingsUri;
    return SettingsSection(
      key: const Key('agent_approvals.section'),
      title: t('agent_approvals_setting_section'),
      children: [
        // O5: the web app (and extension) approve only when the user opts in here.
        if (isWebApprover)
          SettingsNote(
            t('agent_approvals_web_note'),
            key: const Key('agent_approvals.web_note'),
          ),
        SettingsSwitchRow(
          tileKey: const Key('agent_approvals.toggle'),
          icon: Symbols.smart_toy_rounded,
          title: t('agent_approvals_setting'),
          subtitle: t('agent_approvals_setting_desc'),
          badgeColor: SettingsAccent.violet(context),
          value: s.approver,
          onChanged: s.busy ? null : _toggle,
        ),
        if (s.approver && (s.notificationsBlocked || s.notificationsUndecided))
          SettingsCallout(
            key: const Key('agent_approvals.blocked'),
            icon: Symbols.notifications_off_rounded,
            color: SettingsAccent.amber(context),
            title: t('agent_approvals_notifications_blocked'),
            message: t('agent_approvals_notifications_blocked_desc'),
            action:
                s.notificationsUndecided ||
                    drawsLocalNotifications ||
                    settingsUri != null
                ? OutlinedButton(
                    key: const Key('agent_approvals.open_settings'),
                    onPressed: () => unawaited(_turnOnNotifications()),
                    child: Text(
                      s.notificationsUndecided
                          ? t('agent_approvals_turn_on_notifications')
                          : t('agent_approvals_open_settings'),
                    ),
                  )
                : null,
          ),
        if (s.approver && s.needsPushApp)
          SettingsCallout(
            key: const Key('agent_approvals.push_app'),
            icon: Symbols.notifications_paused_rounded,
            color: SettingsAccent.slate(context),
            title: t('agent_approvals_push_app_title'),
            message: t('agent_approvals_push_app_desc'),
          ),
        if (s.approvers.isNotEmpty) ...[
          SettingsNote(t('agent_approvals_devices'), top: 12),
          for (final d in s.approvers)
            SettingsRow(
              tileKey: Key('agent_approvals.device.${d.deviceId}'),
              icon: Symbols.devices_rounded,
              badgeColor: SettingsAccent.slate(context),
              title: ctl.deviceName(d.deviceId),
              subtitle: d.deviceId == _thisDeviceId(ref)
                  ? t('this_device')
                  : null,
              showChevron: false,
              trailing: IconButton(
                key: Key('agent_approvals.remove.${d.deviceId}'),
                tooltip: t('agent_approvals_remove'),
                icon: Icon(
                  Symbols.remove_circle_outline_rounded,
                  color: scheme.error,
                ),
                onPressed: s.busy ? null : () => _remove(d.deviceId),
              ),
            ),
        ],
      ],
    );
  }

  String? _thisDeviceId(WidgetRef ref) =>
      ref.read(remoteApprovalsBackendProvider)?.thisDeviceId.toLowerCase();
}

/// The phone's one-time "Approve agent requests on this phone?" prompt (plan O3): shown on
/// the vault home when a command-line device is linked and this phone isn't an approver yet.
/// Narrow screens get a bottom sheet, opened once; tablets get an inline card. Never on the
/// unlock screen.
class AgentApproverPhoneCard extends ConsumerStatefulWidget {
  const AgentApproverPhoneCard({super.key});

  @override
  ConsumerState<AgentApproverPhoneCard> createState() =>
      _AgentApproverPhoneCardState();
}

enum _PromptChoice { turnOn, notNow, closed }

class _AgentApproverPhoneCardState
    extends ConsumerState<AgentApproverPhoneCard> {
  bool _sheetOpen = false;

  Future<void> _turnOn() async {
    final ctl = ref.read(remoteApprovalsProvider.notifier);
    try {
      final r = await ctl.enable();
      if (!mounted) return;
      showSnack(
        context,
        r == ApproverEnableResult.blocked
            ? t('agent_approvals_on_blocked')
            : t('agent_approvals_on'),
        kind: SnackKind.success,
      );
    } on Object catch (e) {
      if (mounted) showError(context, e);
    }
  }

  void _maybeOpenSheet() {
    if (_sheetOpen) return;
    _sheetOpen = true;
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted) return;
      // Wait while an agent request is on screen; the sheet opens after it.
      if (!ref.read(remoteApprovalsProvider.notifier).showPhonePrompt ||
          ref.read(agentApprovalQueueProvider).isNotEmpty) {
        _sheetOpen = false;
        return;
      }
      // A spring sheet that follows the finger; swiping it down resolves to null.
      final choice = await showSpringBottomSheet<_PromptChoice>(
        context: context,
        builder: (_) => const _ApproverPromptSheet(),
      );
      if (!mounted) return;
      switch (choice) {
        case _PromptChoice.turnOn:
          await _turnOn();
        case _PromptChoice.closed:
          _sheetOpen = false; // locked: ask again after the next unlock
        case _PromptChoice.notNow || null: // a swipe down counts as "Not now"
          ref.read(remoteApprovalsProvider.notifier).dismissPhonePrompt();
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    ref.watch(remoteApprovalsProvider);
    final queueEmpty = ref.watch(
      agentApprovalQueueProvider.select((q) => q.isEmpty),
    );
    final ctl = ref.read(remoteApprovalsProvider.notifier);
    if (!ctl.showPhonePrompt) return const SizedBox.shrink();
    if (MediaQuery.sizeOf(context).width < mediumBreakpoint) {
      if (queueEmpty) _maybeOpenSheet();
      return const SizedBox.shrink();
    }
    final busy = ref.watch(remoteApprovalsProvider.select((s) => s.busy));
    return _ApproverPromptCard(
      busy: busy,
      onTurnOn: () => unawaited(_turnOn()),
      onNotNow: ctl.dismissPhonePrompt,
    );
  }
}

/// The robot badge both layouts lead with.
class _PromptBadge extends StatelessWidget {
  const _PromptBadge({required this.size});

  final double size;

  @override
  Widget build(BuildContext context) {
    final c = Theme.of(context).colorScheme;
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [c.primaryContainer, c.tertiaryContainer],
        ),
      ),
      child: Icon(
        Symbols.smart_toy_rounded,
        size: size * 0.5,
        color: c.onPrimaryContainer,
        fill: 1,
      ),
    );
  }
}

/// Ask → notify → decide, as numbered rows (sheet) or a three-column strip (card).
class _PromptSteps extends StatelessWidget {
  const _PromptSteps({this.horizontal = false});

  final bool horizontal;

  static const _steps = [
    (Symbols.terminal_rounded, 'agent_approvals_step_ask'),
    (Symbols.notifications_active_rounded, 'agent_approvals_step_notify'),
    (Symbols.touch_app_rounded, 'agent_approvals_step_decide'),
  ];

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final c = theme.colorScheme;
    Widget icon(IconData i) => Container(
      width: 36,
      height: 36,
      decoration: BoxDecoration(
        color: c.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Icon(i, size: 20, color: c.primary),
    );
    final style = theme.textTheme.bodyMedium?.copyWith(color: c.onSurface);
    if (horizontal) {
      return Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (final (i, (ic, key)) in _steps.indexed) ...[
            if (i > 0) const SizedBox(width: 16),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  icon(ic),
                  const SizedBox(height: 8),
                  Text(
                    t(key),
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: c.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ],
      );
    }
    return Column(
      children: [
        for (final (i, (ic, key)) in _steps.indexed) ...[
          if (i > 0) const SizedBox(height: 12),
          Row(
            children: [
              icon(ic),
              const SizedBox(width: 14),
              Expanded(child: Text(t(key), style: style)),
            ],
          ),
        ],
      ],
    );
  }
}

/// The bottom sheet on narrow screens. Closes itself (as [_PromptChoice.closed]) on lock.
class _ApproverPromptSheet extends ConsumerWidget {
  const _ApproverPromptSheet();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.listen(lisoStateProvider, (_, s) {
      if (s != LisoState.unlocked && context.mounted) {
        Navigator.of(context).pop(_PromptChoice.closed);
      }
    });
    final theme = Theme.of(context);
    final c = theme.colorScheme;
    // Small and non-scrolling: a scrollable here would take the drag that closes the sheet.
    return Padding(
      key: const Key('agent_approvals.phone_sheet'),
      padding: const EdgeInsets.fromLTRB(24, 0, 24, 16),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Center(child: _PromptBadge(size: 72)),
          const SizedBox(height: 16),
          Text(
            t('agent_approvals_phone_prompt_title'),
            textAlign: TextAlign.center,
            style: theme.textTheme.titleLarge?.copyWith(
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 8),
          Text(
            t('agent_approvals_phone_prompt_desc'),
            textAlign: TextAlign.center,
            style: theme.textTheme.bodyMedium?.copyWith(
              color: c.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 24),
          const _PromptSteps(),
          const SizedBox(height: 28),
          FilledButton(
            key: const Key('agent_approvals.phone_sheet.turn_on'),
            style: FilledButton.styleFrom(
              minimumSize: const Size.fromHeight(52),
            ),
            onPressed: () => Navigator.of(context).pop(_PromptChoice.turnOn),
            child: Text(t('agent_approvals_turn_on')),
          ),
          const SizedBox(height: 4),
          TextButton(
            key: const Key('agent_approvals.phone_sheet.not_now'),
            style: TextButton.styleFrom(minimumSize: const Size.fromHeight(48)),
            onPressed: () => Navigator.of(context).pop(_PromptChoice.notNow),
            child: Text(t('agent_approvals_not_now')),
          ),
        ],
      ),
    );
  }
}

/// The inline card on tablets.
class _ApproverPromptCard extends StatelessWidget {
  const _ApproverPromptCard({
    required this.busy,
    required this.onTurnOn,
    required this.onNotNow,
  });

  final bool busy;
  final VoidCallback onTurnOn;
  final VoidCallback onNotNow;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final c = theme.colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
      child: Container(
        key: const Key('agent_approvals.phone_card'),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(24),
          border: Border.all(color: c.outlineVariant.withValues(alpha: 0.5)),
          gradient: LinearGradient(
            begin: AlignmentDirectional.topStart,
            end: AlignmentDirectional.bottomEnd,
            colors: [
              c.primaryContainer.withValues(alpha: 0.55),
              c.surfaceContainerLow,
            ],
          ),
        ),
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const _PromptBadge(size: 52),
                const SizedBox(width: 16),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        t('agent_approvals_phone_prompt_title'),
                        style: theme.textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        t('agent_approvals_phone_prompt_desc'),
                        style: theme.textTheme.bodyMedium?.copyWith(
                          color: c.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 20),
            LayoutBuilder(
              // The vault list can be a narrow pane next to the item view.
              builder: (_, box) =>
                  _PromptSteps(horizontal: box.maxWidth >= 420),
            ),
            const SizedBox(height: 20),
            Align(
              alignment: AlignmentDirectional.centerEnd,
              child: Wrap(
                alignment: WrapAlignment.end,
                spacing: 8,
                runSpacing: 4,
                children: [
                  TextButton(
                    key: const Key('agent_approvals.phone_card.dismiss'),
                    onPressed: onNotNow,
                    child: Text(t('agent_approvals_not_now')),
                  ),
                  FilledButton(
                    key: const Key('agent_approvals.phone_card.turn_on'),
                    onPressed: busy ? null : onTurnOn,
                    child: Text(t('agent_approvals_turn_on')),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// "An agent is waiting. Unlock to review." on the unlock screen while a remote request waits.
class AgentWaitingBanner extends ConsumerWidget {
  const AgentWaitingBanner({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (!ref.watch(agentWaitingForUnlockProvider)) {
      return const SizedBox.shrink();
    }
    final theme = Theme.of(context);
    final c = theme.colorScheme;
    return Padding(
      padding: const EdgeInsets.only(top: 16),
      child: Container(
        key: const Key('agent_approvals.unlock_banner'),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        decoration: BoxDecoration(
          color: c.primaryContainer,
          borderRadius: BorderRadius.circular(14),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Symbols.smart_toy_rounded,
              size: 20,
              color: c.onPrimaryContainer,
            ),
            const SizedBox(width: 10),
            Flexible(
              child: Text(
                t('agent_approval_unlock_to_review'),
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: c.onPrimaryContainer,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
