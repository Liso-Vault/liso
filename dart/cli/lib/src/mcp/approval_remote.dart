// SPDX-License-Identifier: Apache-2.0
import 'dart:async';

import 'package:liso_contracts/liso_contracts.dart';
import 'package:liso_sdk/liso_sdk.dart';

import '../config.dart' show RemoteApproveScope;
import '../output.dart' show sanitizeText;
import 'approval.dart';

/// Approval on the user's other devices through the sync server (plan §6.6, SPEC §15.11).
///
/// Available when the server reports `agent_approvals`, the account's approver set
/// (`agents.approver_devices`) is not empty, and the profile's `--remote-approve` scope covers
/// the action (otherwise [request] throws [ApproverUnavailable]). It seals the request, posts it,
/// long-polls for the answer and accepts it only after the SPEC §15.11 checks. An answer that
/// fails a check is ignored ([ApprovalDecision.noAnswer], so the local approver keeps asking) and
/// reported through [onRejectedAnswer] for the audit log. A failed post once the approver was
/// available is also a [ApprovalDecision.noAnswer] (deny unless the local side answers), not a
/// fallback to elicitation. Cancelling withdraws the request (`DELETE /v1/approvals/:id`). No
/// answer before the request expires is [ApprovalDecision.noAnswer]. The audit log records the
/// approver as `remote:<device_id>`.
class RemoteApprover implements CancellableApprover {
  RemoteApprover({
    required this.service,
    required this.scope,
    required this.hostname,
    this.maxGrant = ApprovalRace.appGrantLimit,
    this.clientVersionFallback = '',
    this.onRejectedAnswer,
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now;

  /// The SDK approvals API of the unlocked account, or null while locked or offline.
  final AgentApprovalService? Function() service;

  /// Which actions this profile lets the user's devices approve.
  final RemoteApproveScope scope;

  /// This machine's name, shown on the approval sheet (`Platform.localHostname`).
  final String hostname;

  /// Longest grant the request offers for grantable actions (`--approve-for`, else 15 min).
  final Duration maxGrant;
  final String clientVersionFallback;

  /// Called with each remote answer that failed verification (for the audit log).
  final void Function(ApprovalRequest request, RejectedAgentApproval rejection)? onRejectedAnswer;
  final DateTime Function() _now;

  bool? _supported;
  DateTime? _supportedAt;

  /// How long a server-capability answer is reused.
  static const Duration capabilityCacheTrue = Duration(minutes: 10);
  static const Duration capabilityCacheFalse = Duration(minutes: 1);

  @override
  String get id => 'remote';

  /// Whether the server relays approvals (cached).
  Future<bool> serverSupported() async {
    final svc = service();
    if (svc == null) return false;
    final at = _supportedAt;
    final cached = _supported;
    if (cached != null && at != null) {
      final ttl = cached ? capabilityCacheTrue : capabilityCacheFalse;
      if (_now().difference(at) < ttl) return cached;
    }
    bool ok;
    try {
      ok = await svc.serverSupportsAgentApprovals();
    } on Object {
      return false; // offline: try again next time
    }
    _supported = ok;
    _supportedAt = _now();
    return ok;
  }

  @override
  Future<bool> isAvailable() async {
    if (scope == RemoteApproveScope.none) return false;
    final svc = service();
    if (svc == null) return false;
    if (!await serverSupported()) return false;
    try {
      return (await svc.approverDevicesFresh()).isNotEmpty;
    } on Object {
      return false;
    }
  }

  @override
  Future<ApprovalDecision> request(ApprovalRequest r) => requestCancellable(r, ApprovalCancellation());

  @override
  Future<ApprovalDecision> requestCancellable(ApprovalRequest r, ApprovalCancellation cancel) async {
    if (!scope.covers(r.action)) {
      throw ApproverUnavailable('remote approval does not cover ${r.action.name} (profile scope ${scope.wire})');
    }
    final svc = service() ?? (throw const ApproverUnavailable('vault locked or offline'));
    if (cancel.isCancelled) throw const ApproverUnavailable('cancelled');
    final maxTrust = r.maxTrust;
    final offerTrust = maxTrust != null && maxTrust > Duration.zero && await _trustSupported(svc);
    final AgentApprovalHandle handle;
    try {
      handle = await svc.createRequest(
        action: _action(r.action),
        tool: r.tool,
        profile: r.profile,
        client: AgentApprovalClient(
          nameValue: r.clientName ?? 'MCP client',
          version: r.clientVersion ?? clientVersionFallback,
        ),
        item: r.itemId == null && r.itemTitle == null
            ? null
            : AgentApprovalItem(
                id: r.itemId ?? '',
                title: r.itemTitle ?? '(new item)',
                vaultId: r.vaultId ?? '',
                vault: r.vaultName ?? r.vaultId ?? '',
                folder: r.folder,
              ),
        field: r.field,
        reason: r.reason,
        detail: r.detail,
        hostname: hostname,
        grantable: r.action.grantable,
        maxGrantSeconds: r.action.grantable ? maxGrant.inSeconds : 0,
        maxTrustSeconds: offerTrust ? maxTrust.inSeconds : 0,
      );
    } on Object catch (e) {
      // isAvailable() said yes, so this side started: a failed post (rate limit, 5xx) is no
      // answer, not a reason to fall back to elicitation.
      if (cancel.isCancelled) throw const ApproverUnavailable('cancelled');
      return ApprovalDecision.noAnswer(id, 'could not send the request to your devices (${_errorKind(e)})');
    }
    if (cancel.isCancelled) {
      unawaited(svc.cancel(handle));
      throw const ApproverUnavailable('cancelled');
    }
    unawaited(cancel.whenCancelled.then((_) => svc.cancel(handle)));
    final AgentApprovalWaitResult res;
    try {
      res = await svc.waitForAnswer(handle);
    } on Object {
      if (cancel.isCancelled) throw const ApproverUnavailable('cancelled');
      return ApprovalDecision.denied(id, 'remote approval failed');
    }
    switch (res) {
      case AgentApprovalAnswered(:final verified):
        final who = 'remote:${verified.approverDeviceId}';
        final name = sanitizeText(verified.approverLabel, max: 60);
        if (verified.approved) {
          return ApprovalDecision(
            approved: true,
            approver: who,
            grant: verified.grant, // zero: "Approve"
            note: verified.trust > Duration.zero ? 'trusted on $name' : 'approved on $name',
            deviceName: name,
            trust: offerTrust && verified.trust > Duration.zero ? verified.trust : null,
          );
        }
        return ApprovalDecision(
          approved: false,
          approver: who,
          note: verified.pause > Duration.zero ? 'denied and paused on $name' : 'denied on $name',
          pause: verified.pause > Duration.zero ? verified.pause : null,
          deviceName: name,
        );
      case AgentApprovalAnswerRejected(:final rejection):
        // A forged or broken answer must not end the race: the local approver keeps asking.
        try {
          onRejectedAnswer?.call(r, rejection);
        } on Object {
          // auditing must not break the approval
        }
        if (cancel.isCancelled) throw const ApproverUnavailable('cancelled');
        return ApprovalDecision.noAnswer(id, 'ignored a remote answer that failed verification (${rejection.reason.name})');
      case AgentApprovalNotAnswered(:final state):
        if (cancel.isCancelled || state == ApprovalState.cancelled) {
          throw const ApproverUnavailable('cancelled');
        }
        return ApprovalDecision.noAnswer(id, 'no answer from your devices');
    }
  }

  bool? _trust;
  DateTime? _trustAt;

  /// Whether the server relays trust answers (an older one would strip `trust_seconds` and
  /// break the signature). Cached like the approvals capability.
  Future<bool> _trustSupported(AgentApprovalService svc) async {
    final at = _trustAt;
    final cached = _trust;
    if (cached != null && at != null) {
      final age = _now().difference(at);
      if (age < (cached ? capabilityCacheTrue : capabilityCacheFalse)) return cached;
    }
    bool ok;
    try {
      ok = await svc.serverSupportsAgentTrust();
    } on Object {
      ok = false;
    }
    _trust = ok;
    _trustAt = _now();
    return ok;
  }

  /// A short, secret-free description of a post failure.
  static String _errorKind(Object e) => switch (e) {
    LisoApiException(:final status, :final wireCode) =>
      wireCode.isEmpty ? 'HTTP $status' : 'HTTP $status ${sanitizeText(wireCode, max: 40)}',
    _ => sanitizeText(e.runtimeType.toString(), max: 40),
  };

  static AgentApprovalAction _action(ApprovalAction a) => switch (a) {
    ApprovalAction.read => AgentApprovalAction.read,
    ApprovalAction.write => AgentApprovalAction.write,
    ApprovalAction.create => AgentApprovalAction.create,
    ApprovalAction.delete => AgentApprovalAction.delete,
    ApprovalAction.share => AgentApprovalAction.share,
    ApprovalAction.exec => AgentApprovalAction.exec,
    ApprovalAction.external => AgentApprovalAction.externalValue,
  };
}
