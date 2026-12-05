// SPDX-License-Identifier: AGPL-3.0-only
// The agent approval sheet (plan §4.1): who asks, from which machine, for which item and
// field, the agent's own (untrusted) reason, a countdown, and Approve / Approve for 15 min /
// Deny (with "Deny and pause" for remote requests). Approving re-authenticates first.
import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:liso_sdk/liso_sdk.dart' show LisoState;
import 'package:material_ui/material_ui.dart';
import 'package:material_symbols_icons/symbols.dart';

import '../../core/recent_auth.dart';
import '../../l10n/l10n.dart';
import '../../state/providers.dart';
import '../../ui/dialogs.dart';
import '../../ui/humane_time.dart' show formatCount;
import '../../ui/snack.dart';
import 'agent_bridge.dart' show sanitizeAgentText;
import 'approval_queue.dart';

/// How a sheet closed.
enum ApprovalSheetResult {
  /// The user answered here.
  answered,

  /// The countdown ran out.
  expired,

  /// The source closed the request (the agent withdrew it, or another device answered).
  closed,
}

/// The request as one line with the client, e.g. "Claude Code wants to read a secret"
/// (notifications, the activity list).
String approvalTitle(ApprovalPrompt p) {
  final client = approvalClientName(p);
  final args = {'client': client};
  return switch (p.action) {
    'read' => t('agent_approval_title_read', args: args),
    'write' => t('agent_approval_title_write', args: args),
    'create' => t('agent_approval_title_create', args: args),
    'delete' => t('agent_approval_title_delete', args: args),
    'share' => t('agent_approval_title_share', args: args),
    'exec' => t('agent_approval_title_exec', args: args),
    _ => t('agent_approval_title_external', args: args),
  };
}

/// Tools whose own headline says more than their action's (the CLI picks the tool, never the
/// agent: `sign_data` travels as `exec`, `check_breach` as `external`, ...).
const _toolHeadlines = {
  'sign_data': 'agent_approval_do_sign',
  'encrypt_text': 'agent_approval_do_encrypt',
  'decrypt_text': 'agent_approval_do_decrypt',
  'inject_secrets': 'agent_approval_do_inject',
  'http_with_secrets': 'agent_approval_do_http',
  'run_with_secrets': 'agent_approval_do_exec',
  'create_email_alias': 'agent_approval_do_alias',
  'get_totp': 'agent_approval_do_totp',
  'check_breach': 'agent_approval_do_breach',
  'health_report': 'agent_approval_do_health',
  'upload_file': 'agent_approval_do_upload',
  'get_file': 'agent_approval_do_get_file',
  'delete_file': 'agent_approval_do_delete_file',
  'delete_item_permanently': 'agent_approval_do_delete_item',
  'trash_item': 'agent_approval_do_trash',
  'delete_folder': 'agent_approval_do_delete_folder',
  'invite_member': 'agent_approval_do_invite',
  'remove_member': 'agent_approval_do_remove_member',
  'change_role': 'agent_approval_do_change_role',
  'restore_item_version': 'agent_approval_do_restore_version',
};

/// What the agent wants to do, without the client: the sheet's headline, e.g. "Sign a
/// message with your Liso identity".
String approvalHeadline(ApprovalPrompt p) {
  final byTool = _toolHeadlines[p.tool];
  if (byTool != null) return t(byTool);
  return t(switch (p.action) {
    'read' => 'agent_approval_do_read',
    'write' => 'agent_approval_do_write',
    'create' => 'agent_approval_do_create',
    'delete' => 'agent_approval_do_delete',
    'share' => 'agent_approval_do_share',
    'exec' => 'agent_approval_do_exec',
    _ => 'agent_approval_do_external',
  });
}

/// The client name, sanitized, or "An agent" (the version is shown apart from it).
String approvalClientName(ApprovalPrompt p) =>
    sanitizeAgentText(p.clientName, 60) ?? t('agents_unknown_client');

/// The client name and version, sanitized, or "An agent".
String approvalClientLabel(ApprovalPrompt p) {
  final name = approvalClientName(p);
  final version = sanitizeAgentText(p.clientVersion, 40);
  return version == null || p.clientName == null ? name : '$name $version';
}

/// "m:ss" until [p] expires.
String approvalTimeLeft(ApprovalPrompt p, DateTime now) {
  var s = p.expiresAt.difference(now).inSeconds;
  if (s < 0) s = 0;
  return '${s ~/ 60}:${(s % 60).toString().padLeft(2, '0')}';
}

String _quote(String s) => '"$s"';

/// Actions whose approval may use the grace after an unlock ([approvalReauthGrace]). Known
/// `any`-level actions only: anything else, known or not, asks again.
const _graceActions = {'read', 'write', 'create'};

/// The one answer path for the sheet and the AI Agents page: approving re-authenticates
/// first (strong for exec, delete, share and external), then the queue answers. Returns
/// whether an answer was sent; when sending failed it says so and the prompt stays.
Future<bool> answerApprovalPrompt(
  BuildContext context,
  WidgetRef ref,
  ApprovalPrompt p,
  ApprovalDecision decision, {
  bool forAWhile = false,
  bool pause = false,
  int trustSeconds = 0,
  void Function(String message)? onError,
}) async {
  final queue = ref.read(agentApprovalQueueProvider.notifier);
  // The sheet passes [onError] to show failures inside itself: a snack bar would sit behind
  // the modal sheet, unseen.
  void fail(String message) {
    if (onError != null) {
      onError(message);
    } else if (context.mounted) {
      showSnack(context, message, kind: SnackKind.error);
    }
  }

  final trusting = trustSeconds > 0 && p.canTrust;
  if (decision == ApprovalDecision.approve) {
    var ok = false;
    try {
      // Sensitive actions and "Trust this agent" (hours without asking) take biometrics, the
      // device passcode, a passkey or the password, whichever is fastest, never the Liso
      // PIN or the after-unlock grace.
      final level = p.dangerous || trusting
          ? ReauthLevel.approval
          : ReauthLevel.any;
      // Reads and writes right after an unlock or re-authentication (< 10 s, e.g. the unlock
      // that a notification tap led to) skip the second prompt, once. exec, delete, share and
      // external always ask (plan §4.3 step 3).
      ok =
          (level == ReauthLevel.any &&
              _graceActions.contains(p.action) &&
              ref
                  .read(recentAuthProvider)
                  .consumeWithin(approvalReauthGrace)) ||
          await reauthenticate(
            context,
            ref,
            reason: t('agents_approve_reason'),
            level: level,
          );
    } on Object {
      // no engine or no account: cannot confirm, so no approval
      ok = false;
    }
    if (!ok) {
      if (queue.byId(p.id) != null) fail(t('agent_approval_reauth_failed'));
      return false;
    }
  }
  final result = await queue.answer(
    p.id,
    decision,
    forAWhile: forAWhile,
    pause: pause,
    trustSeconds: trusting ? trustSeconds : 0,
  );
  if (result == ApprovalAnswerResult.failed) {
    // The prompt stays queued: the user can answer again.
    fail(t('agent_approval_send_failed'));
  }
  final sent = result == ApprovalAnswerResult.sent;
  if (sent) {
    // A felt confirmation on phones: light for approve, firmer for deny.
    unawaited(
      decision == ApprovalDecision.approve
          ? HapticFeedback.lightImpact()
          : HapticFeedback.mediumImpact(),
    );
  }
  return sent;
}

/// The sheet's content for [prompt]. Shown in a dialog by the presenter; pops itself with an
/// [ApprovalSheetResult] when answered, expired or closed by its source. [onGone] runs when it
/// leaves the tree for any reason (also when a route change removed it).
class AgentApprovalSheet extends ConsumerStatefulWidget {
  const AgentApprovalSheet({
    super.key,
    required this.prompt,
    this.onGone,
    this.asBottomSheet = false,
  });

  final ApprovalPrompt prompt;
  final VoidCallback? onGone;

  /// Drawn inside a modal bottom sheet (phones) instead of as a centered dialog.
  final bool asBottomSheet;

  @override
  ConsumerState<AgentApprovalSheet> createState() => _AgentApprovalSheetState();
}

class _AgentApprovalSheetState extends ConsumerState<AgentApprovalSheet> {
  Timer? _tick;
  bool _busy = false;
  bool _closed = false;
  ApprovalSheetResult? _deferred;

  /// Why the last answer did not go through, shown above the buttons.
  String? _error;

  ApprovalPrompt get _p => widget.prompt;
  AgentApprovalQueue get _queue =>
      ref.read(agentApprovalQueueProvider.notifier);

  @override
  void initState() {
    super.initState();
    _tick = Timer.periodic(const Duration(seconds: 1), (_) => _onTick());
  }

  @override
  void dispose() {
    _tick?.cancel();
    widget.onGone?.call();
    super.dispose();
  }

  void _onTick() {
    if (!mounted || _closed) return;
    if (_p.expired(_queue.now())) {
      _queue.remove(_p.id, outcome: ApprovalOutcome.expired);
      _close(ApprovalSheetResult.expired);
    } else {
      setState(() {});
    }
  }

  /// Pops once. While a re-authentication dialog is on top, waits for it (popping now would
  /// close that dialog instead).
  void _close(ApprovalSheetResult result) {
    if (_closed) return;
    if (_busy) {
      _deferred ??= result;
      return;
    }
    _closed = true;
    _tick?.cancel();
    if (mounted) Navigator.of(context).pop(result);
  }

  /// The source dropped the request: say why (from the activity list).
  void _closedBySource() {
    final a = ref.read(agentApprovalActivityProvider.notifier).forPrompt(_p.id);
    _close(
      a?.outcome == ApprovalOutcome.expired
          ? ApprovalSheetResult.expired
          : ApprovalSheetResult.closed,
    );
  }

  Future<void> _answer(
    ApprovalDecision decision, {
    bool forAWhile = false,
    bool pause = false,
    int trustSeconds = 0,
  }) async {
    if (_busy || _closed) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    bool sent;
    try {
      sent = await answerApprovalPrompt(
        context,
        ref,
        _p,
        decision,
        onError: (message) => _error = message,
        forAWhile: forAWhile,
        pause: pause,
        trustSeconds: trustSeconds,
      );
    } finally {
      _busy = false;
    }
    if (!mounted) return;
    final deferred = _deferred;
    if (sent) {
      _close(ApprovalSheetResult.answered);
    } else if (deferred != null) {
      _close(deferred);
    } else if (_queue.byId(_p.id) == null) {
      _closedBySource();
    } else {
      setState(() {});
    }
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(agentApprovalQueueProvider, (_, next) {
      if (_closed || next.any((x) => x.id == _p.id)) return;
      _closedBySource();
    });
    final queue = ref.watch(agentApprovalQueueProvider);
    final locked = ref.watch(
      lisoStateProvider.select((s) => s == LisoState.locked),
    );
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final text = theme.textTheme;
    final p = _p;
    final now = _queue.now();
    final others = queue.where((x) => x.id != p.id).length;
    final machine =
        sanitizeAgentText(p.machine, 80) ?? t('agent_approval_this_device');
    final profile = sanitizeAgentText(p.profile, 60) ?? '?';
    final version = p.clientName == null
        ? null
        : sanitizeAgentText(p.clientVersion, 40);
    final itemTitle = sanitizeAgentText(p.itemTitle);
    final field = sanitizeAgentText(p.field, 80);
    final location = [
      ?sanitizeAgentText(p.vault, 80),
      ?sanitizeAgentText(p.folder, 80),
    ].join(' › ');
    final reason = sanitizeAgentText(p.reason, 300);
    final detail = sanitizeAgentText(p.detail, 300);
    final tool = sanitizeAgentText(p.tool, 60) ?? '?';
    final muted = text.bodySmall?.copyWith(color: scheme.onSurfaceVariant);
    final accent = p.dangerous ? scheme.error : scheme.primary;
    final accentContainer = p.dangerous
        ? scheme.errorContainer
        : scheme.primaryContainer;
    final onAccentContainer = p.dangerous
        ? scheme.onErrorContainer
        : scheme.onPrimaryContainer;

    final total = p.expiresAt.difference(p.receivedAt).inMilliseconds;
    final left = p.expiresAt.difference(now).inMilliseconds;
    final fraction = total <= 0 ? 0.0 : (left / total).clamp(0.0, 1.0);
    final urgent = left < 15000;

    Widget section(String label, Widget child) => Padding(
      padding: const EdgeInsets.only(top: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            style: text.labelMedium?.copyWith(color: scheme.onSurfaceVariant),
          ),
          const SizedBox(height: 6),
          child,
        ],
      ),
    );

    final header = Row(
      children: [
        Container(
          width: 44,
          height: 44,
          decoration: BoxDecoration(
            color: accentContainer,
            borderRadius: BorderRadius.circular(14),
          ),
          child: Icon(
            Symbols.smart_toy_rounded,
            color: onAccentContainer,
            fill: 1,
          ),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text.rich(
                TextSpan(
                  children: [
                    TextSpan(
                      text: approvalClientName(p),
                      style: text.titleSmall?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    if (version != null)
                      TextSpan(text: '  $version', style: muted),
                  ],
                ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              const SizedBox(height: 2),
              Text(
                t('agent_approval_from', args: {'machine': machine}),
                style: muted,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
            ],
          ),
        ),
        const SizedBox(width: 12),
        Semantics(
          label: t(
            'agent_approval_time_left',
            args: {'time': approvalTimeLeft(p, now)},
          ),
          excludeSemantics: true,
          child: SizedBox(
            width: 52,
            height: 52,
            child: Stack(
              alignment: Alignment.center,
              children: [
                SizedBox.expand(
                  child: CircularProgressIndicator(
                    value: fraction,
                    strokeWidth: 3,
                    backgroundColor: scheme.surfaceContainerHighest,
                    color: urgent ? scheme.error : scheme.primary,
                  ),
                ),
                Text(
                  approvalTimeLeft(p, now),
                  key: const Key('agent_approval.countdown'),
                  style: text.labelMedium?.copyWith(
                    fontFeatures: const [FontFeature.tabularFigures()],
                    color: urgent ? scheme.error : null,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );

    final headline = Padding(
      padding: const EdgeInsets.only(top: 20),
      child: Text(
        approvalHeadline(p),
        key: const Key('agent_approval.title'),
        style: text.headlineSmall?.copyWith(
          fontWeight: FontWeight.w600,
          height: 1.2,
        ),
      ),
    );

    final sensitive = !p.dangerous
        ? null
        : Padding(
            padding: const EdgeInsets.only(top: 10),
            child: Container(
              key: const Key('agent_approval.sensitive'),
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              decoration: BoxDecoration(
                color: scheme.errorContainer,
                borderRadius: BorderRadius.circular(999),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Symbols.shield_rounded,
                    size: 16,
                    color: scheme.onErrorContainer,
                  ),
                  const SizedBox(width: 6),
                  Flexible(
                    child: Text(
                      t('agent_approval_sensitive'),
                      style: text.labelMedium?.copyWith(
                        color: scheme.onErrorContainer,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          );

    final item = itemTitle == null && field == null
        ? null
        : Container(
            margin: const EdgeInsets.only(top: 16),
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: scheme.surfaceContainerHigh,
              borderRadius: BorderRadius.circular(16),
            ),
            child: Row(
              children: [
                Container(
                  width: 36,
                  height: 36,
                  decoration: BoxDecoration(
                    color: scheme.surfaceContainerHighest,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Icon(Symbols.key_rounded, size: 20, color: accent),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (itemTitle != null)
                        Text(
                          itemTitle,
                          key: const Key('agent_approval.item'),
                          style: text.bodyLarge?.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      if (location.isNotEmpty || field != null)
                        Text(
                          [
                            if (location.isNotEmpty) location,
                            if (field != null)
                              t('agent_approval_field', args: {'field': field}),
                          ].join(' · '),
                          style: muted,
                        ),
                    ],
                  ),
                ),
              ],
            ),
          );

    final detailBlock = detail == null
        ? null
        : section(
            t('agent_approval_what'),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              decoration: BoxDecoration(
                color: scheme.surfaceContainerHighest,
                borderRadius: BorderRadius.circular(12),
              ),
              child: SelectableText(
                detail,
                style: text.bodyMedium?.copyWith(
                  fontFamily: 'monospace',
                  fontFamilyFallback: const ['Menlo', 'Consolas', 'monospace'],
                ),
              ),
            ),
          );

    final reasonBlock = reason == null
        ? null
        : section(
            t('agent_approval_reason_label'),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.fromLTRB(12, 6, 8, 6),
              decoration: BoxDecoration(
                border: Border(
                  left: BorderSide(color: scheme.outlineVariant, width: 3),
                ),
              ),
              child: Text(
                _quote(reason),
                style: text.bodyMedium?.copyWith(fontStyle: FontStyle.italic),
              ),
            ),
          );

    final lockedNote = !locked
        ? null
        : Padding(
            padding: const EdgeInsets.only(top: 16),
            child: Row(
              children: [
                Icon(
                  Symbols.lock_rounded,
                  size: 18,
                  color: scheme.onSurfaceVariant,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    t('agent_approval_locked_note'),
                    key: const Key('agent_approval.locked'),
                    style: muted,
                  ),
                ),
              ],
            ),
          );

    final footer = Padding(
      padding: const EdgeInsets.only(top: 16),
      child: Text(
        t(
          'agent_approval_profile_tool',
          args: {'profile': profile, 'tool': tool},
        ),
        key: const Key('agent_approval.profile_tool'),
        style: text.labelSmall?.copyWith(color: scheme.onSurfaceVariant),
      ),
    );

    const tall = Size.fromHeight(48);
    final approve = FilledButton.icon(
      key: const Key('agent_approval.approve'),
      style: FilledButton.styleFrom(
        minimumSize: tall,
        backgroundColor: p.dangerous ? scheme.error : null,
        foregroundColor: p.dangerous ? scheme.onError : null,
      ),
      onPressed: _busy ? null : () => _answer(ApprovalDecision.approve),
      icon: const Icon(Symbols.check_rounded),
      label: Text(t('agent_approval_approve')),
    );
    final approveFor = !p.grantable
        ? null
        : OutlinedButton(
            key: const Key('agent_approval.approve_for'),
            style: OutlinedButton.styleFrom(minimumSize: tall),
            onPressed: _busy
                ? null
                : () => _answer(ApprovalDecision.approve, forAWhile: true),
            child: Text(t('agent_approval_approve_for'), maxLines: 1),
          );
    final trust = !p.canTrust
        ? null
        : PopupMenuButton<int>(
            key: const Key('agent_approval.trust'),
            enabled: !_busy,
            tooltip: t('agent_approval_trust_desc'),
            position: PopupMenuPosition.under,
            onSelected: (secs) =>
                _answer(ApprovalDecision.approve, trustSeconds: secs),
            itemBuilder: (_) => [
              PopupMenuItem<int>(
                enabled: false,
                child: Text(t('agent_approval_trust_desc'), style: muted),
              ),
              for (final secs in p.trustChoices)
                PopupMenuItem(
                  key: Key('agent_approval.trust_$secs'),
                  value: secs,
                  child: Text(
                    t(switch (secs) {
                      3600 => 'agent_approval_trust_1h',
                      28800 => 'agent_approval_trust_8h',
                      _ => 'agent_approval_trust_24h',
                    }),
                  ),
                ),
            ],
            child: IgnorePointer(
              child: OutlinedButton.icon(
                style: OutlinedButton.styleFrom(minimumSize: tall),
                onPressed: _busy ? null : () {},
                icon: const Icon(Symbols.verified_user_rounded),
                label: Text(t('agent_approval_trust'), maxLines: 1),
              ),
            ),
          );
    final deny = OutlinedButton(
      key: const Key('agent_approval.deny'),
      style: OutlinedButton.styleFrom(
        minimumSize: tall,
        foregroundColor: scheme.error,
        side: BorderSide(color: scheme.error.withValues(alpha: 0.5)),
      ),
      onPressed: _busy ? null : () => _answer(ApprovalDecision.deny),
      child: Text(t('agent_approval_deny')),
    );
    // Remote requests only: a quiet link under Deny, centered, no menu to discover.
    final denyPause = !p.canPause
        ? null
        : Center(
            child: TextButton.icon(
              key: const Key('agent_approval.deny_pause'),
              style: TextButton.styleFrom(
                foregroundColor: scheme.onSurfaceVariant,
                textStyle: text.labelMedium,
              ),
              onPressed: _busy
                  ? null
                  : () => _answer(ApprovalDecision.deny, pause: true),
              icon: const Icon(Symbols.pause_circle_rounded, size: 18),
              label: Text(t('agent_approval_deny_pause')),
            ),
          );

    final secondary = [?approveFor, ?trust];
    final actions = Padding(
      padding: const EdgeInsets.only(top: 20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (_error case final error?)
            Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: Row(
                key: const Key('agent_approval.error'),
                children: [
                  Icon(Symbols.error_rounded, size: 18, color: scheme.error),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      error,
                      style: text.bodyMedium?.copyWith(color: scheme.error),
                    ),
                  ),
                ],
              ),
            ),
          approve,
          if (secondary.isNotEmpty)
            LayoutBuilder(
              builder: (context, box) {
                // Side by side when both labels fit, else one per row (phones).
                final stack = secondary.length > 1 && box.maxWidth < 420;
                return Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: stack
                      ? Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            for (var i = 0; i < secondary.length; i++) ...[
                              if (i > 0) const SizedBox(height: 8),
                              secondary[i],
                            ],
                          ],
                        )
                      : Row(
                          children: [
                            for (var i = 0; i < secondary.length; i++) ...[
                              if (i > 0) const SizedBox(width: 8),
                              Expanded(child: secondary[i]),
                            ],
                          ],
                        ),
                );
              },
            ),
          const SizedBox(height: 8),
          deny,
          if (denyPause != null) ...[const SizedBox(height: 4), denyPause],
        ],
      ),
    );

    final content = SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(20, 20, 20, 12),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          header,
          headline,
          ?sensitive,
          ?item,
          ?detailBlock,
          ?reasonBlock,
          ?lockedNote,
          footer,
          actions,
          if (others > 0)
            Padding(
              padding: const EdgeInsets.only(top: 4, bottom: 4),
              child: Center(
                child: Text(
                  t(
                    'agent_approval_more_waiting',
                    args: {'n': formatCount(others)},
                  ),
                  key: const Key('agent_approval.more_waiting'),
                  style: muted,
                ),
              ),
            ),
        ],
      ),
    );

    if (widget.asBottomSheet) {
      return SafeArea(
        key: const Key('agent_approval.sheet'),
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.only(top: 10, bottom: 2),
              child: Container(
                width: 36,
                height: 4,
                decoration: BoxDecoration(
                  color: scheme.outlineVariant,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ),
            Flexible(child: content),
          ],
        ),
      );
    }
    return Dialog(
      key: const Key('agent_approval.sheet'),
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(28)),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 460),
        child: content,
      ),
    );
  }
}
