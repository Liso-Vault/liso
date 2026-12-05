// Agent approvals in the Mac's notch (macos/Runner/ApprovalIsland.swift). Native code only draws
// the waiting requests and reports clicks; this side owns the queue, confirms it's the user and
// answers. Approving from the notch takes Touch ID; without it (or when it fails) the Liso window
// comes forward, where the approval sheet is already open with the PIN, passkey and password.
import 'dart:async';

import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform, kIsWeb;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/l10n.dart';
import '../../state/providers.dart';
import '../../ui/humane_time.dart' show formatCount;
import '../tray/quick_panel_controller.dart';
import 'agent_bridge.dart' show sanitizeAgentText;
import 'approval_queue.dart';
import 'approval_sheet.dart' show approvalClientName, approvalHeadline;

/// Whether the notch shows the approval requests on this Mac (then no notification is shown and
/// the window is not brought forward for a new request). False on other platforms.
final approvalIslandProvider = NotifierProvider<ApprovalIsland, bool>(
  ApprovalIsland.new,
);

/// The most requests the notch lists; the rest are counted.
const islandMaxRows = 3;

class ApprovalIsland extends Notifier<bool> {
  static const channel = MethodChannel('com.liso.app/island');

  final _busy = <String>{};
  final _errors = <String, String>{};

  @override
  bool build() {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.macOS) return false;
    channel.setMethodCallHandler(_onCall);
    ref.onDispose(() => channel.setMethodCallHandler(null));
    ref.listen<List<ApprovalPrompt>>(
      agentApprovalQueueProvider,
      (_, next) => unawaited(_push(next)),
    );
    scheduleMicrotask(() => unawaited(_push()));
    // On a Mac until the native side says otherwise, so the first request doesn't also pop
    // the window.
    return true;
  }

  /// Sends the waiting requests and the words to draw them with.
  Future<void> _push([List<ApprovalPrompt>? list]) async {
    final List<ApprovalPrompt> prompts =
        list ?? ref.read(agentApprovalQueueProvider);
    final now = DateTime.now();
    final live = [
      for (final p in prompts)
        if (!p.expired(now)) p,
    ];
    _errors.removeWhere((id, _) => !live.any((p) => p.id == id));
    final hidden = live.length - islandMaxRows;
    try {
      final ok = await channel.invokeMethod<bool>('state', {
        'requests': [for (final p in live) _request(p)],
        'labels': {
          'approve': t('agent_approval_approve'),
          'deny': t('agent_approval_deny'),
          'approve_for': t('agent_approval_approve_for'),
          'trust_3600': t('agent_approval_trust_1h'),
          'trust_28800': t('agent_approval_trust_8h'),
          'trust_86400': t('agent_approval_trust_24h'),
          'deny_pause': t('agent_approval_deny_pause'),
          'open': t('open'),
          'more': t('agent_approval_trust_desc'),
          'reason_label': t('agent_approval_reason_label'),
          'what_label': t('agent_approval_what'),
          'more_waiting': hidden > 0
              ? t(
                  'agent_approval_more_waiting',
                  args: {'n': formatCount(hidden)},
                )
              : '',
        },
      });
      if (ref.mounted) state = ok ?? false;
    } on Object {
      // no native side (tests, an older build): the notification and window take over
      if (ref.mounted) state = false;
    }
  }

  /// The same facts as the approval sheet: who asks from where, the item, vault › folder and
  /// field, the agent's reason, what the call will do, and the profile and tool.
  Map<String, Object?> _request(ApprovalPrompt p) {
    final machine =
        sanitizeAgentText(p.machine, 60) ?? t('agent_approval_this_device');
    final field = sanitizeAgentText(p.field, 80);
    final location = [
      ?sanitizeAgentText(p.vault, 80),
      ?sanitizeAgentText(p.folder, 80),
    ].join(' › ');
    return {
      'id': p.id,
      'headline': approvalHeadline(p),
      'subtitle': [
        approvalClientName(p),
        t('agent_approval_from', args: {'machine': machine}),
      ].join(' · '),
      'item': [
        ?sanitizeAgentText(p.itemTitle, 80),
        if (location.isNotEmpty) location,
        if (field != null) t('agent_approval_field', args: {'field': field}),
      ].join(' · '),
      'reason': sanitizeAgentText(p.reason, 300) ?? '',
      'what': sanitizeAgentText(p.detail, 300) ?? '',
      'profile_tool': t(
        'agent_approval_profile_tool',
        args: {
          'profile': sanitizeAgentText(p.profile, 60) ?? '?',
          'tool': sanitizeAgentText(p.tool, 60) ?? '?',
        },
      ),
      'dangerous': p.dangerous,
      'expires_at': p.expiresAt.millisecondsSinceEpoch,
      'grantable': p.grantable,
      'trust': p.canTrust ? p.trustChoices : const <int>[],
      'can_pause': p.canPause,
      'busy': _busy.contains(p.id),
      'error': _errors[p.id],
    };
  }

  Future<Object?> _onCall(MethodCall call) async {
    if (call.method != 'action') return null;
    final a = (call.arguments as Map?)?.cast<String, Object?>() ?? const {};
    final id = a['id'] as String? ?? '';
    switch (a['kind']) {
      case 'open':
        await _openMain();
      case 'answer':
        await answer(
          id,
          approve: a['decision'] == 'approve',
          forAWhile: a['grant'] == true,
          pause: a['pause'] == true,
          trustSeconds: (a['trust'] as num?)?.toInt() ?? 0,
        );
    }
    return null;
  }

  /// Answers [id] from the notch. Approving takes Touch ID first; without a usable fingerprint
  /// slot the window comes forward instead, where the sheet asks.
  Future<void> answer(
    String id, {
    required bool approve,
    bool forAWhile = false,
    bool pause = false,
    int trustSeconds = 0,
  }) async {
    final queue = ref.read(agentApprovalQueueProvider.notifier);
    final p = queue.byId(id);
    if (p == null || _busy.contains(id)) return;
    _busy.add(id);
    _errors.remove(id);
    unawaited(_push());
    try {
      if (approve) {
        final liso = ref.read(lisoProvider).value;
        if (liso == null || !liso.biometricUsable) {
          await _openMain();
          return;
        }
        var ok = false;
        try {
          ok = await liso.verifyBiometric(reason: t('agents_approve_reason'));
        } on Object {
          ok = false;
        }
        if (!ok) {
          _errors[id] = t('agent_approval_reauth_failed');
          return;
        }
      }
      final result = await queue.answer(
        id,
        approve ? ApprovalDecision.approve : ApprovalDecision.deny,
        forAWhile: forAWhile,
        pause: pause,
        trustSeconds: trustSeconds,
      );
      if (result == ApprovalAnswerResult.failed) {
        _errors[id] = t('agent_approval_send_failed');
      }
    } finally {
      _busy.remove(id);
      if (ref.mounted) unawaited(_push());
    }
  }

  Future<void> _openMain() async {
    try {
      await ref.read(quickPanelProvider.notifier).openMain();
    } on Object {
      // the window stays where it is
    }
  }
}
