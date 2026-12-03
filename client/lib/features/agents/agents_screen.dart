// SPDX-License-Identifier: AGPL-3.0-only
import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';
import 'package:material_symbols_icons/symbols.dart';

import '../../l10n/l10n.dart';
import '../../ui/dialogs.dart';
import '../../ui/snack.dart';
import '../../ui/widgets.dart';
import '../shell/adaptive_shell.dart' show ShellActions;
import 'agent_bridge.dart';
import 'agents_controller.dart';

/// AI Agents (desktop): approval requests from `liso mcp` / `liso serve`, plus the CLI's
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
      if (mounted && ref.read(agentsProvider).pending.isNotEmpty) {
        setState(() {});
      }
    });
  }

  @override
  void dispose() {
    _tick?.cancel();
    super.dispose();
  }

  Future<void> _allow(PendingApproval e, {bool forAWhile = false}) async {
    if (!await reauthenticate(
          context,
          ref,
          reason: t('agents_approve_reason'),
        ) ||
        !mounted) {
      return;
    }
    if (e.done) return; // timed out while confirming
    await ref.read(agentsProvider.notifier).approve(e, forAWhile: forAWhile);
  }

  Future<void> _link() async {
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
    Widget header(String text) => Padding(
      padding: const EdgeInsets.fromLTRB(16, 24, 16, 8),
      child: Text(
        text,
        style: theme.textTheme.titleSmall?.copyWith(color: scheme.primary),
      ),
    );
    Widget note(String text) => Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
      child: Text(
        text,
        style: theme.textTheme.bodyMedium?.copyWith(
          color: scheme.onSurfaceVariant,
        ),
      ),
    );
    return Scaffold(
      appBar: AppBar(
        title: Text(t('ai_agents')),
        actions: [
          IconButton(
            tooltip: t('agents_refresh'),
            icon: const Icon(Symbols.refresh_rounded),
            onPressed: () => ref.read(agentsProvider.notifier).refresh(),
          ),
          const ShellActions(),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.only(bottom: 32),
        children: [
          note(t('agents_desc')),
          // link and socket status
          ListTile(
            leading: Icon(
              s.listening ? Symbols.link_rounded : Symbols.link_off_rounded,
              color: s.listening ? scheme.primary : scheme.onSurfaceVariant,
            ),
            title: Text(
              !s.linked
                  ? t('agents_not_linked')
                  : s.listening
                  ? t('agents_listening')
                  : t('agents_not_listening'),
            ),
            subtitle: Text(
              s.error != null
                  ? t('agents_socket_error', args: {'error': s.error!})
                  : !s.linked
                  ? t('agents_link_desc')
                  : (s.socketPath ?? ''),
            ),
            trailing: s.linked
                ? TextButton(
                    onPressed: _unlink,
                    child: Text(t('agents_unlink')),
                  )
                : FilledButton(onPressed: _link, child: Text(t('agents_link'))),
          ),
          if (s.folderBlocked)
            ListTile(
              leading: const Icon(Symbols.folder_open_rounded),
              title: Text(t('agents_choose_folder')),
              subtitle: Text(
                t('agents_folder_blocked', args: {'path': s.configDir ?? ''}),
              ),
              onTap: () => ref.read(agentsProvider.notifier).chooseFolder(),
            ),
          header(t('agents_pending')),
          if (s.pending.isEmpty) note(t('agents_no_pending')),
          for (final e in s.pending)
            _RequestCard(
              key: ValueKey(e.info.requestId),
              request: e.info,
              onAllowOnce: () => _allow(e),
              onAllowForAWhile: e.info.grantable
                  ? () => _allow(e, forAWhile: true)
                  : null,
              onDeny: () => ref.read(agentsProvider.notifier).deny(e),
            ),
          header(t('agents_profiles')),
          if (snap == null || snap.profiles.isEmpty)
            note(t('agents_no_profiles'))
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
                    t('agents_approval_mode', args: {'mode': pr.approval}),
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
          header(t('agents_tokens')),
          if (snap == null || snap.tokens.isEmpty)
            note(t('agents_no_tokens'))
          else
            for (final tk in snap.tokens)
              ListTile(
                leading: const Icon(Symbols.key_rounded),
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
          header(t('agents_activity')),
          if (snap == null || snap.audit.isEmpty)
            note(t('agents_no_activity'))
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
    );
  }
}

String _actionText(String action) => switch (action) {
  'read' => t('agents_action_read'),
  'write' => t('agents_action_write'),
  'create' => t('agents_action_create'),
  'delete' => t('agents_action_delete'),
  'share' => t('agents_action_share'),
  'exec' => t('agents_action_exec'),
  _ => t('agents_action_external'),
};

class _RequestCard extends StatelessWidget {
  const _RequestCard({
    super.key,
    required this.request,
    required this.onAllowOnce,
    required this.onAllowForAWhile,
    required this.onDeny,
  });

  final ApprovalRequestInfo request;
  final VoidCallback onAllowOnce;
  final VoidCallback? onAllowForAWhile;
  final VoidCallback onDeny;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final r = request;
    final left = r.expiresAt.difference(DateTime.now()).inSeconds;
    final client = [
      r.clientName ?? t('agents_unknown_client'),
      if (r.clientVersion != null) r.clientVersion!,
    ].join(' ');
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
                const Icon(Symbols.smart_toy_rounded),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    t(
                      'agents_request_title',
                      args: {'client': client, 'action': _actionText(r.action)},
                    ),
                    style: theme.textTheme.titleMedium,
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
            row(t('agents_field_tool'), r.tool),
            row(t('agents_field_profile'), r.profile),
            row(
              t('agents_field_item'),
              r.itemTitle == null
                  ? null
                  : [
                      '"${r.itemTitle}"',
                      if (r.field != null) '(${r.field})',
                    ].join(' '),
            ),
            row(
              t('agents_field_vault'),
              r.vault == null
                  ? null
                  : [r.vault!, if (r.folder != null) r.folder!].join(' / '),
            ),
            row(t('agents_field_detail'), r.detail),
            row(
              t('agents_field_reason'),
              r.reason == null ? null : '"${r.reason}"',
            ),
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
                    child: Text(t('agents_allow_15m')),
                  ),
                FilledButton(
                  key: const Key('agents.allow_once'),
                  onPressed: onAllowOnce,
                  child: Text(t('agents_allow_once')),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
