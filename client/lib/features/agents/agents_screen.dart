// SPDX-License-Identifier: AGPL-3.0-only
import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';
import 'package:material_symbols_icons/symbols.dart';

import '../../l10n/l10n.dart';
import '../../ui/dialogs.dart';
import '../../ui/humane_time.dart' show formatCount;
import '../../ui/snack.dart';
import '../../ui/widgets.dart';
import '../shell/adaptive_shell.dart' show ShellActions;
import 'agent_bridge.dart' show AgentTrustInfo, sanitizeAgentText;
import 'agents_controller.dart';
import 'approval_queue.dart';
import 'approval_sheet.dart';

/// The one-command setup shown and copied on the AI Agents page (a command, not UI text).
const _connectCommand = 'liso mcp connect';

/// AI Agents (desktop): approval requests from `liso mcp` / `liso serve` (the same queue the
/// approval sheet shows over every screen), recent approval decisions, plus the CLI's
/// profiles, agent tokens and recent audit entries. Answers go back over the CLI's
/// desktop-app approval socket (HMAC under the key from `liso mcp link-app`).
class AgentsScreen extends ConsumerStatefulWidget {
  const AgentsScreen({super.key});

  @override
  ConsumerState<AgentsScreen> createState() => _AgentsScreenState();
}

class _AgentsScreenState extends ConsumerState<AgentsScreen> {
  Timer? _tick;

  @override
  void initState() {
    super.initState();
    // countdowns on pending requests
    _tick = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted && ref.read(agentApprovalQueueProvider).isNotEmpty) {
        setState(() {});
      }
    });
  }

  @override
  void dispose() {
    _tick?.cancel();
    super.dispose();
  }

  Future<void> _answer(
    ApprovalPrompt p,
    ApprovalDecision decision, {
    bool forAWhile = false,
  }) => answerApprovalPrompt(context, ref, p, decision, forAWhile: forAWhile);

  bool _linking = false;

  Future<void> _link() async {
    if (_linking) return;
    setState(() => _linking = true);
    try {
      final c = ref.read(agentsProvider.notifier);
      if (await c.link()) return;
      if (!mounted) return;
      final pasted = await textInputDialog(
        context,
        title: t('agents_paste_key'),
        label: t('agents_paste_key_hint'),
        obscure: true,
        confirmLabel: t('agents_link'),
      );
      if (pasted == null || pasted.trim().isEmpty || !mounted) return;
      if (!await c.link(pasted: pasted)) {
        if (mounted) {
          showSnack(context, t('agents_invalid_key'), kind: SnackKind.error);
        }
      }
    } on Object catch (e) {
      if (mounted) showError(context, e);
    } finally {
      if (mounted) setState(() => _linking = false);
    }
  }

  Future<void> _unlink() async {
    final ok = await confirmDialog(
      context,
      title: t('agents_unlink'),
      message: t('agents_unlink_desc'),
      confirmLabel: t('agents_unlink'),
      destructive: true,
    );
    if (ok) await ref.read(agentsProvider.notifier).unlink();
  }

  @override
  Widget build(BuildContext context) {
    final s = ref.watch(agentsProvider);
    final queue = ref.watch(agentApprovalQueueProvider);
    final decisions = ref.watch(agentApprovalActivityProvider);
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    if (!agentApprovalsSupported) {
      return Scaffold(
        appBar: AppBar(title: Text(t('ai_agents'))),
        body: EmptyState(
          icon: Symbols.smart_toy_rounded,
          title: t('ai_agents'),
          message: t('agents_unavailable_platform'),
        ),
      );
    }
    final snap = s.snapshot;
    final dateFmt = DateFormat.yMMMd().add_Hm();
    // Profiles, tokens and the audit log live in the CLI folder: when the app can't open it,
    // say so instead of "none yet".
    final blockedNote = s.folderBlocked && snap == null
        ? t('agents_needs_folder')
        : null;
    void copyCommand(String command) {
      Clipboard.setData(ClipboardData(text: command));
      showSnack(context, t('agents_command_copied'));
    }

    final trusts = snap?.trusts ?? const <AgentTrustInfo>[];
    return Scaffold(
      appBar: AppBar(
        title: Text(t('ai_agents')),
        actions: [
          IconButton(
            tooltip: t('agents_refresh'),
            icon: const Icon(Symbols.refresh_rounded),
            onPressed: () => ref.read(agentsProvider.notifier).refresh(),
          ),
          const ShellActions(showSync: false),
        ],
      ),
      body: LayoutBuilder(
        builder: (context, box) {
          // a readable column on wide windows
          final side = box.maxWidth > 840 ? (box.maxWidth - 800) / 2 : 0.0;
          return ListView(
            padding: EdgeInsets.fromLTRB(side, 8, side, 32),
            children: [
              _Note(t('agents_desc')),
              const SizedBox(height: 8),
              _StatusCard(
                state: s,
                linking: _linking,
                onLink: _link,
                onUnlink: _unlink,
                onChooseFolder: () =>
                    ref.read(agentsProvider.notifier).chooseFolder(),
                onRetry: () => ref.read(agentsProvider.notifier).retry(),
              ),
              _Section(
                title: t('agents_pending'),
                trailing: queue.isEmpty
                    ? null
                    : _CountBadge(count: queue.length, color: scheme.primary),
                plain: true,
                children: [
                  if (queue.isEmpty)
                    _EmptyRow(
                      icon: Symbols.inbox_rounded,
                      text: t('agents_no_pending'),
                    ),
                  for (final p in queue)
                    _RequestCard(
                      key: ValueKey(p.id),
                      request: p,
                      onAllowOnce: () => _answer(p, ApprovalDecision.approve),
                      onAllowForAWhile: p.grantable
                          ? () => _answer(
                              p,
                              ApprovalDecision.approve,
                              forAWhile: true,
                            )
                          : null,
                      onDeny: () => _answer(p, ApprovalDecision.deny),
                    ),
                ],
              ),
              // Active "Trust this agent" grants, near the top so they are hard to miss.
              if (trusts.isNotEmpty)
                _Section(
                  children: [
                    for (final tr in trusts)
                      ListTile(
                        key: ValueKey('trust:${tr.profile}'),
                        leading: Icon(
                          Symbols.verified_user_rounded,
                          color: scheme.primary,
                        ),
                        title: Text(
                          t(
                            'agents_trusted_until',
                            args: {
                              'profile': tr.profile,
                              'time': dateFmt.format(tr.until),
                            },
                          ),
                        ),
                        subtitle: tr.by.isEmpty ? null : Text(tr.by),
                        trailing: TextButton(
                          key: Key('agents.trust_revoke.${tr.profile}'),
                          onPressed: () {
                            if (ref
                                .read(agentsProvider.notifier)
                                .revokeTrust(tr.profile)) {
                              showSnack(context, t('agents_trust_revoked'));
                            }
                          },
                          child: Text(t('agents_trust_revoke')),
                        ),
                      ),
                  ],
                ),
              _Section(
                title: t('agents_quick_connect'),
                description: t('agents_quick_connect_desc'),
                children: [
                  if (s.detectedClients.isNotEmpty)
                    for (final client in s.detectedClients)
                      ListTile(
                        leading: Icon(
                          client.connected
                              ? Symbols.check_circle_rounded
                              : Symbols.smart_toy_rounded,
                          color: client.connected
                              ? scheme.primary
                              : scheme.onSurfaceVariant,
                        ),
                        title: Text(client.label),
                        subtitle: client.connected
                            ? Text(t('agents_client_connected'))
                            : _Mono('liso mcp connect --client ${client.id}'),
                        trailing: client.connected
                            ? TextButton(
                                onPressed: () => copyCommand(
                                  'liso mcp connect --client ${client.id}',
                                ),
                                child: Text(t('agents_reconnect')),
                              )
                            : FilledButton.tonal(
                                onPressed: () => copyCommand(
                                  'liso mcp connect --client ${client.id}',
                                ),
                                child: Text(t('agents_copy_connect')),
                              ),
                      )
                  else
                    ListTile(
                      leading: const Icon(Symbols.terminal_rounded),
                      title: const _Mono(_connectCommand),
                      subtitle: Text(t('agents_quick_connect_fallback')),
                      trailing: FilledButton.tonal(
                        onPressed: () => copyCommand(_connectCommand),
                        child: Text(t('agents_copy_connect')),
                      ),
                    ),
                ],
              ),
              _Section(
                title: t('agent_approvals_activity'),
                description: t('agent_approvals_activity_desc'),
                children: [
                  if (decisions.isEmpty)
                    _EmptyRow(
                      icon: Symbols.history_rounded,
                      text: t('agent_approvals_activity_empty'),
                    )
                  else
                    for (final a in decisions)
                      _DecisionTile(entry: a, dateFmt: dateFmt),
                ],
              ),
              _Section(
                title: t('agents_profiles'),
                children: [
                  if (snap == null || snap.profiles.isEmpty)
                    _EmptyRow(
                      icon: Symbols.badge_rounded,
                      text: blockedNote ?? t('agents_no_profiles'),
                    )
                  else
                    for (final pr in snap.profiles)
                      ListTile(
                        leading: const Icon(Symbols.badge_rounded),
                        title: Text(pr.name),
                        subtitle: Text(
                          [
                            t(
                              'agents_permissions',
                              args: {
                                'list': pr.permissions.isEmpty
                                    ? '-'
                                    : pr.permissions.join(', '),
                              },
                            ),
                            t(
                              'agents_approval_mode',
                              args: {'mode': pr.approval},
                            ),
                            if (pr.vaults.isNotEmpty ||
                                pr.folders.isNotEmpty ||
                                pr.tags.isNotEmpty)
                              t(
                                'agents_scope',
                                args: {
                                  'scope': [
                                    ...pr.vaults,
                                    ...pr.folders,
                                    ...pr.tags.map((x) => '#$x'),
                                  ].join(', '),
                                },
                              )
                            else
                              t('agents_scope_all'),
                          ].join(' · '),
                        ),
                        trailing: pr.approval == 'none'
                            ? Tooltip(
                                message: t('agents_trusted_mode'),
                                child: Icon(
                                  Symbols.warning_rounded,
                                  color: scheme.error,
                                ),
                              )
                            : null,
                      ),
                ],
              ),
              _Section(
                title: t('agents_tokens'),
                children: [
                  if (snap == null || snap.tokens.isEmpty)
                    _EmptyRow(
                      icon: Symbols.key_rounded,
                      text: blockedNote ?? t('agents_no_tokens'),
                    )
                  else
                    for (final tk in snap.tokens)
                      ListTile(
                        leading: Icon(
                          Symbols.key_rounded,
                          color: tk.expired(DateTime.now())
                              ? scheme.onSurfaceVariant
                              : null,
                        ),
                        title: Text('${tk.profile} · ${tk.id}'),
                        subtitle: Text(
                          tk.expired(DateTime.now())
                              ? t('agents_token_expired')
                              : t(
                                  'agents_token_expires',
                                  args: {'date': dateFmt.format(tk.expiresAt)},
                                ),
                        ),
                      ),
                ],
              ),
              _Section(
                title: t('agents_activity'),
                children: [
                  if (snap == null || snap.audit.isEmpty)
                    _EmptyRow(
                      icon: Symbols.history_rounded,
                      text: blockedNote ?? t('agents_no_activity'),
                    )
                  else
                    for (final a in snap.audit)
                      ListTile(
                        dense: true,
                        leading: Icon(switch (a.outcome) {
                          'ok' => Symbols.check_circle_rounded,
                          'denied' || 'blocked' => Symbols.block_rounded,
                          'error' => Symbols.error_rounded,
                          _ => Symbols.history_rounded,
                        }),
                        title: Text(
                          [
                            a.tool ?? a.event,
                            if (a.outcome != null) a.outcome!,
                          ].join(' · '),
                        ),
                        subtitle: Text(
                          [
                            dateFmt.format(a.time),
                            if (a.profile != null) a.profile!,
                            if (a.client != null) a.client!,
                            if (a.approver != null) a.approver!,
                          ].join(' · '),
                        ),
                      ),
                ],
              ),
            ],
          );
        },
      ),
    );
  }
}

/// Secondary text under the page title.
class _Note extends StatelessWidget {
  const _Note(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
      child: Text(
        text,
        style: theme.textTheme.bodyMedium?.copyWith(
          color: theme.colorScheme.onSurfaceVariant,
        ),
      ),
    );
  }
}

/// A command or path, in a monospace face.
class _Mono extends StatelessWidget {
  const _Mono(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => Text(
    text,
    style: Theme.of(context).textTheme.bodySmall?.copyWith(
      fontFamily: 'monospace',
      fontFamilyFallback: const ['Menlo', 'Consolas', 'DejaVu Sans Mono'],
    ),
  );
}

/// A titled group of rows on one card. [plain] leaves the rows uncarded (request cards).
class _Section extends StatelessWidget {
  const _Section({
    this.title,
    this.description,
    this.trailing,
    this.plain = false,
    required this.children,
  });

  final String? title;
  final String? description;
  final Widget? trailing;
  final bool plain;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (title != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 24, 20, 8),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    title!,
                    style: theme.textTheme.titleSmall?.copyWith(
                      color: scheme.primary,
                    ),
                  ),
                ),
                ?trailing,
              ],
            ),
          )
        else
          const SizedBox(height: 12),
        if (description != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
            child: Text(
              description!,
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
          ),
        if (plain)
          ...children
        else
          Card(
            elevation: 0,
            margin: const EdgeInsets.symmetric(horizontal: 16),
            color: scheme.surfaceContainerLow,
            clipBehavior: Clip.antiAlias,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(16),
              side: BorderSide(
                color: scheme.outlineVariant.withValues(alpha: .5),
              ),
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: Column(children: children),
            ),
          ),
      ],
    );
  }
}

/// An empty list's one line.
class _EmptyRow extends StatelessWidget {
  const _EmptyRow({required this.icon, required this.text});

  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final muted = theme.colorScheme.onSurfaceVariant;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
      child: Row(
        children: [
          Icon(icon, size: 20, color: muted),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              text,
              style: theme.textTheme.bodyMedium?.copyWith(color: muted),
            ),
          ),
        ],
      ),
    );
  }
}

class _CountBadge extends StatelessWidget {
  const _CountBadge({required this.count, required this.color});

  final int count;
  final Color color;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
    decoration: BoxDecoration(
      color: color,
      borderRadius: BorderRadius.circular(999),
    ),
    child: Text(
      formatCount(count),
      style: Theme.of(context).textTheme.labelSmall?.copyWith(
        color: Theme.of(context).colorScheme.onPrimary,
        fontWeight: FontWeight.w600,
      ),
    ),
  );
}

/// The connection to the CLI, in one card: what's wrong in plain words and the one action
/// that fixes it. The raw error is behind Details.
class _StatusCard extends StatefulWidget {
  const _StatusCard({
    required this.state,
    required this.linking,
    required this.onLink,
    required this.onUnlink,
    required this.onChooseFolder,
    required this.onRetry,
  });

  final AgentsState state;
  final bool linking;
  final VoidCallback onLink;
  final VoidCallback onUnlink;
  final VoidCallback onChooseFolder;
  final VoidCallback onRetry;

  @override
  State<_StatusCard> createState() => _StatusCardState();
}

enum _Status { notLinked, needsFolder, failed, starting, ready }

class _StatusCardState extends State<_StatusCard> {
  bool _details = false;

  @override
  Widget build(BuildContext context) {
    final s = widget.state;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final status = !s.linked
        ? _Status.notLinked
        : s.listening
        ? _Status.ready
        : s.folderBlocked
        ? _Status.needsFolder
        : s.error != null
        ? _Status.failed
        : _Status.starting;
    final (icon, tint, onTint, title, body) = switch (status) {
      _Status.ready => (
        Symbols.check_circle_rounded,
        scheme.primaryContainer,
        scheme.onPrimaryContainer,
        t('agents_listening'),
        t('agents_status_ready_body'),
      ),
      _Status.notLinked => (
        Symbols.link_rounded,
        scheme.secondaryContainer,
        scheme.onSecondaryContainer,
        t('agents_not_linked'),
        t('agents_link_desc'),
      ),
      _Status.needsFolder => (
        Symbols.folder_managed_rounded,
        scheme.tertiaryContainer,
        scheme.onTertiaryContainer,
        t('agents_status_folder_title'),
        t('agents_status_folder_body'),
      ),
      _Status.failed => (
        Symbols.error_rounded,
        scheme.errorContainer,
        scheme.onErrorContainer,
        t('agents_not_listening'),
        t('agents_status_failed_body'),
      ),
      _Status.starting => (
        Symbols.hourglass_empty_rounded,
        scheme.surfaceContainerHighest,
        scheme.onSurfaceVariant,
        t('agents_not_listening'),
        t('agents_status_starting_body'),
      ),
    };
    final path = status == _Status.needsFolder ? s.configDir : s.socketPath;
    final primary = switch (status) {
      _Status.notLinked => FilledButton.icon(
        key: const Key('agents.status.link'),
        onPressed: widget.linking ? null : widget.onLink,
        icon: const Icon(Symbols.link_rounded, size: 18),
        label: Text(t('agents_link')),
      ),
      _Status.needsFolder => FilledButton.icon(
        key: const Key('agents.status.choose_folder'),
        onPressed: widget.onChooseFolder,
        icon: const Icon(Symbols.folder_open_rounded, size: 18),
        label: Text(t('agents_status_choose')),
      ),
      _Status.failed => FilledButton.icon(
        key: const Key('agents.status.retry'),
        onPressed: widget.onRetry,
        icon: const Icon(Symbols.refresh_rounded, size: 18),
        label: Text(t('try_again')),
      ),
      _ => null,
    };
    return Card(
      key: Key('agents.status.${status.name}'),
      elevation: 0,
      margin: const EdgeInsets.symmetric(horizontal: 16),
      color: scheme.surfaceContainerLow,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(20),
        side: BorderSide(color: scheme.outlineVariant.withValues(alpha: .5)),
      ),
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                  width: 44,
                  height: 44,
                  decoration: BoxDecoration(
                    color: tint,
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: Icon(icon, color: onTint, fill: 1),
                ),
                const SizedBox(width: 16),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(title, style: theme.textTheme.titleMedium),
                      const SizedBox(height: 4),
                      Text(
                        body,
                        style: theme.textTheme.bodyMedium?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            if (path != null && status != _Status.notLinked) ...[
              const SizedBox(height: 16),
              _PathChip(path: path),
            ],
            if (status == _Status.needsFolder) ...[
              const SizedBox(height: 8),
              Text(
                t('agents_status_folder_hint'),
                style: theme.textTheme.bodySmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ],
            if (_details && s.error != null) ...[
              const SizedBox(height: 12),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: scheme.surfaceContainerHighest,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: SelectableText(
                  s.error!,
                  key: const Key('agents.status.error'),
                  style: theme.textTheme.bodySmall?.copyWith(
                    fontFamily: 'monospace',
                    fontFamilyFallback: const ['Menlo', 'Consolas'],
                  ),
                ),
              ),
            ],
            const SizedBox(height: 16),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                ?primary,
                if (s.error != null && !s.listening)
                  TextButton(
                    key: const Key('agents.status.details'),
                    onPressed: () => setState(() => _details = !_details),
                    child: Text(t('details')),
                  ),
                if (s.linked)
                  TextButton(
                    key: const Key('agents.status.unlink'),
                    onPressed: widget.onUnlink,
                    child: Text(t('agents_unlink')),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// A path the user may need (to find the folder in the picker), with a copy button.
class _PathChip extends StatelessWidget {
  const _PathChip({required this.path});

  final String path;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 4, 4, 4),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Row(
        children: [
          Icon(
            Symbols.folder_rounded,
            size: 16,
            color: scheme.onSurfaceVariant,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              path,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodySmall?.copyWith(
                fontFamily: 'monospace',
                fontFamilyFallback: const ['Menlo', 'Consolas'],
                color: scheme.onSurfaceVariant,
              ),
            ),
          ),
          IconButton(
            tooltip: t('copy'),
            visualDensity: VisualDensity.compact,
            iconSize: 16,
            icon: const Icon(Symbols.content_copy_rounded),
            onPressed: () {
              Clipboard.setData(ClipboardData(text: path));
              showSnack(context, t('copied_to_clipboard'));
            },
          ),
        ],
      ),
    );
  }
}

class _RequestCard extends StatelessWidget {
  const _RequestCard({
    super.key,
    required this.request,
    required this.onAllowOnce,
    required this.onAllowForAWhile,
    required this.onDeny,
  });

  final ApprovalPrompt request;
  final VoidCallback onAllowOnce;
  final VoidCallback? onAllowForAWhile;
  final VoidCallback onDeny;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final r = request;
    final left = r.expiresAt.difference(DateTime.now()).inSeconds;
    final itemTitle = sanitizeAgentText(r.itemTitle);
    final field = sanitizeAgentText(r.field, 80);
    final vault = sanitizeAgentText(r.vault, 80);
    final folder = sanitizeAgentText(r.folder, 80);
    final detail = sanitizeAgentText(r.detail, 300);
    final reason = sanitizeAgentText(r.reason, 300);
    Widget row(String label, String? value) => value == null
        ? const SizedBox.shrink()
        : Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text.rich(
              TextSpan(
                children: [
                  TextSpan(
                    text: '$label: ',
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                  TextSpan(text: value),
                ],
              ),
            ),
          );
    return Card(
      margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(
                  Symbols.smart_toy_rounded,
                  color: r.dangerous ? theme.colorScheme.error : null,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    approvalTitle(r),
                    style: theme.textTheme.titleMedium?.copyWith(
                      color: r.dangerous ? theme.colorScheme.error : null,
                    ),
                  ),
                ),
                Text(
                  t(
                    'agents_seconds_left',
                    args: {'seconds': '${left < 0 ? 0 : left}'},
                  ),
                  style: theme.textTheme.bodySmall,
                ),
              ],
            ),
            const SizedBox(height: 8),
            row(t('agents_field_tool'), sanitizeAgentText(r.tool, 60)),
            row(t('agents_field_profile'), sanitizeAgentText(r.profile, 60)),
            row(
              t('agents_field_item'),
              itemTitle == null
                  ? null
                  : ['"$itemTitle"', if (field != null) '($field)'].join(' '),
            ),
            row(
              t('agents_field_vault'),
              vault == null ? null : [vault, ?folder].join(' / '),
            ),
            row(t('agents_field_detail'), detail),
            row(t('agents_field_reason'), reason == null ? null : '"$reason"'),
            const SizedBox(height: 8),
            Text(
              t('agents_untrusted_note'),
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              alignment: WrapAlignment.end,
              children: [
                TextButton(
                  key: const Key('agents.deny'),
                  onPressed: onDeny,
                  child: Text(t('agents_deny')),
                ),
                if (onAllowForAWhile != null)
                  OutlinedButton(
                    key: const Key('agents.allow_15m'),
                    onPressed: onAllowForAWhile,
                    child: Text(t('agent_approval_approve_for')),
                  ),
                FilledButton(
                  key: const Key('agents.allow_once'),
                  onPressed: onAllowOnce,
                  child: Text(t('agent_approval_approve')),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// One approval decision (titles only).
class _DecisionTile extends StatelessWidget {
  const _DecisionTile({required this.entry, required this.dateFmt});

  final ApprovalActivity entry;
  final DateFormat dateFmt;

  @override
  Widget build(BuildContext context) {
    final a = entry;
    final scheme = Theme.of(context).colorScheme;
    final (icon, color, label) = switch (a.outcome) {
      ApprovalOutcome.approved => (
        Symbols.check_circle_rounded,
        scheme.primary,
        t('agent_approvals_outcome_approved'),
      ),
      ApprovalOutcome.approvedForAWhile => (
        Symbols.check_circle_rounded,
        scheme.primary,
        t('agent_approvals_outcome_approved_for'),
      ),
      ApprovalOutcome.trusted => (
        Symbols.verified_user_rounded,
        scheme.primary,
        t('agent_approvals_outcome_trusted'),
      ),
      ApprovalOutcome.denied => (
        Symbols.block_rounded,
        scheme.error,
        t('agent_approvals_outcome_denied'),
      ),
      ApprovalOutcome.deniedAndPaused => (
        Symbols.pause_circle_rounded,
        scheme.error,
        t('agent_approvals_outcome_denied_paused'),
      ),
      ApprovalOutcome.expired => (
        Symbols.timer_off_rounded,
        scheme.onSurfaceVariant,
        t('agent_approvals_outcome_expired'),
      ),
      ApprovalOutcome.cancelled => (
        Symbols.cancel_rounded,
        scheme.onSurfaceVariant,
        t('agent_approvals_outcome_cancelled'),
      ),
      ApprovalOutcome.answeredElsewhere => (
        Symbols.devices_rounded,
        scheme.onSurfaceVariant,
        t('agent_approvals_outcome_answered_elsewhere'),
      ),
    };
    final title = sanitizeAgentText(a.itemTitle);
    final client = sanitizeAgentText(a.clientName, 60);
    final approver = sanitizeAgentText(a.approver, 80);
    return ListTile(
      dense: true,
      leading: Icon(icon, color: color),
      title: Text([label, ?title].join(' · ')),
      subtitle: Text(
        [
          dateFmt.format(a.time),
          ?client,
          ?sanitizeAgentText(a.tool, 60),
          ?sanitizeAgentText(a.profile, 60),
          if (approver != null)
            t('agent_approvals_by', args: {'approver': approver}),
        ].join(' · '),
      ),
    );
  }
}
