// SPDX-License-Identifier: AGPL-3.0-only
// Agent approval requests as the UI sees them, whatever brought them in: the local IPC
// approval socket today (agent_bridge.dart), relayed requests from the account's other devices
// later (docs/superpowers/plans/2026-12-04-agent-approvals-everywhere.md §6). One queue, oldest
// first; the presenter (approval_presenter.dart) shows its head over any screen.
//
// Nothing here holds a secret: requests carry item titles and the agent's reason, never values.
import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:liso_sdk/liso_sdk.dart' show LisoState;

import 'agent_bridge.dart';

/// Where a request came from.
enum ApprovalSource {
  /// `liso mcp` / `liso serve` on this machine, over the local approval socket.
  local,

  /// Another device of the account, through the server relay.
  remote,
}

enum ApprovalDecision { approve, deny }

/// What [AgentApprovalQueue.answer] did.
enum ApprovalAnswerResult {
  /// The answer went out; the prompt left the queue and the activity list has it.
  sent,

  /// The request is gone: it expired, its source closed it, or another device answered first.
  gone,

  /// Sending failed (network or server error). The prompt stays queued so the user can retry.
  failed,
}

/// Thrown by an [ApprovalAnswerFn] when another device answered first (the relay's 409).
class ApprovalAnsweredElsewhere implements Exception {
  const ApprovalAnsweredElsewhere([this.approver]);

  /// The device that answered, when known.
  final String? approver;
}

/// Sends the user's answer back to whatever asked. [grantSeconds] is 0 for "once";
/// [pauseSeconds] is 0 unless the user chose "Deny and pause" (remote prompts only). Throws
/// [ApprovalAnsweredElsewhere] when another device won, and anything else when sending failed
/// (the prompt then stays for a retry). Sources that can't fail (the local socket: a CLI that
/// went away treats no answer as a denial) never throw.
typedef ApprovalAnswerFn = Future<void> Function(
  ApprovalDecision decision,
  int grantSeconds,
  int pauseSeconds,
);

/// Approves and trusts the agent profile for [trustSeconds] ("Trust this agent"). Same error
/// contract as [ApprovalAnswerFn].
typedef ApprovalTrustFn = Future<void> Function(int trustSeconds);

/// One request waiting for the user. Text fields from the agent are untrusted and are
/// sanitized again when shown ([sanitizeAgentText]).
class ApprovalPrompt {
  ApprovalPrompt({
    required this.id,
    required this.source,
    required this.action,
    required this.tool,
    required this.profile,
    required this.expiresAt,
    required this.grantable,
    required this.answer,
    DateTime? receivedAt,
    this.clientName,
    this.clientVersion,
    this.machine,
    this.itemTitle,
    this.vault,
    this.folder,
    this.field,
    this.reason,
    this.detail,
    this.grantSeconds = defaultGrantSeconds,
    this.pauseSeconds = defaultPauseSeconds,
    this.maxTrustSeconds = 0,
    this.trust,
  }) : receivedAt = receivedAt ?? DateTime.now();

  /// The local IPC request [p]; [answer] goes back over its socket.
  factory ApprovalPrompt.fromLocal(
    PendingApproval p, {
    required ApprovalAnswerFn answer,
    ApprovalTrustFn? trust,
  }) {
    final r = p.info;
    return ApprovalPrompt(
      id: localId(r.requestId),
      source: ApprovalSource.local,
      action: r.action,
      tool: r.tool,
      profile: r.profile,
      clientName: r.clientName,
      clientVersion: r.clientVersion,
      itemTitle: r.itemTitle,
      vault: r.vault,
      folder: r.folder,
      field: r.field,
      reason: r.reason,
      detail: r.detail,
      receivedAt: r.receivedAt,
      expiresAt: r.expiresAt,
      grantable: r.grantable,
      grantSeconds: ApprovalServer.grantSeconds,
      answer: answer,
      maxTrustSeconds: r.maxTrustSeconds,
      trust: trust,
    );
  }

  /// Queue id of a local request (ids are unique per source).
  static String localId(String requestId) => 'local:$requestId';

  static const int defaultGrantSeconds = 15 * 60;
  static const int defaultPauseSeconds = 60 * 60;

  /// Unique in the queue (prefix it with the source, as [localId] does).
  final String id;
  final ApprovalSource source;

  /// read, write, create, delete, share, exec or external.
  final String action;
  final String tool;
  final String profile;
  final String? clientName;
  final String? clientVersion;

  /// The requesting machine's label (remote requests). Null for local requests: this machine.
  final String? machine;
  final String? itemTitle;
  final String? vault;
  final String? folder;
  final String? field;

  /// The agent's own words: untrusted.
  final String? reason;

  /// Extra context from the request (for exec, the command line): untrusted.
  final String? detail;
  final DateTime receivedAt;
  final DateTime expiresAt;

  /// "Approve for 15 min" is offered (reads and writes only).
  final bool grantable;

  /// How long "Approve for …" grants.
  final int grantSeconds;

  /// How long "Deny and pause" pauses the agent.
  final int pauseSeconds;
  final ApprovalAnswerFn answer;

  /// Longest "Trust this agent" the requesting CLI honors (0: not offered).
  final int maxTrustSeconds;
  final ApprovalTrustFn? trust;

  /// "Trust this agent" is offered (the CLI asked, and this source can send it).
  bool get canTrust => maxTrustSeconds > 0 && trust != null;

  /// The trust durations the sheet offers: 1 h, 8 h, 24 h, within what the CLI honors.
  List<int> get trustChoices => [
    for (final s in const [3600, 28800, 86400])
      if (s <= maxTrustSeconds) s,
  ];

  /// Only remote answers carry a pause (the local IPC protocol has no pause field).
  bool get canPause => source == ApprovalSource.remote;

  /// Actions shown in red that need strong re-authentication.
  bool get dangerous => dangerousActions.contains(action);

  static const Set<String> dangerousActions = {
    'exec',
    'delete',
    'share',
    'external',
  };

  bool expired(DateTime now) => !now.isBefore(expiresAt);
}

/// How a request ended, for the activity list.
enum ApprovalOutcome {
  approved,
  approvedForAWhile,

  /// Approved with "Trust this agent".
  trusted,
  denied,
  deniedAndPaused,
  expired,

  /// The requester gave up or went away (the CLI exited, or its own timeout fired first).
  cancelled,

  /// Another device answered first (remote requests).
  answeredElsewhere,
}

/// One line of the activity list. Titles only, never values.
class ApprovalActivity {
  const ApprovalActivity({
    required this.id,
    required this.time,
    required this.outcome,
    required this.source,
    required this.action,
    required this.tool,
    required this.profile,
    this.clientName,
    this.itemTitle,
    this.approver,
  });

  /// The prompt's queue id.
  final String id;
  final DateTime time;
  final ApprovalOutcome outcome;
  final ApprovalSource source;
  final String action;
  final String tool;
  final String profile;
  final String? clientName;
  final String? itemTitle;

  /// Who answered: null for this device, else a device label (remote, later).
  final String? approver;
}

/// The last [AgentApprovalActivity.limit] decisions, newest first. Memory only. The app clears
/// it on sign-out or account change and drops its item titles on lock
/// (`AgentApprovalPresenter` calls [AgentApprovalActivity.onLisoState]).
final agentApprovalActivityProvider =
    NotifierProvider<AgentApprovalActivity, List<ApprovalActivity>>(
      AgentApprovalActivity.new,
    );

class AgentApprovalActivity extends Notifier<List<ApprovalActivity>> {
  static const int limit = 50;

  @override
  List<ApprovalActivity> build() => const [];

  void record(
    ApprovalPrompt p,
    ApprovalOutcome outcome, {
    String? approver,
    DateTime? at,
  }) {
    final entry = ApprovalActivity(
      id: p.id,
      time: at ?? DateTime.now(),
      outcome: outcome,
      source: p.source,
      action: p.action,
      tool: p.tool,
      profile: p.profile,
      clientName: p.clientName,
      itemTitle: p.itemTitle,
      approver: approver,
    );
    state = [entry, ...state].take(limit).toList(growable: false);
  }

  /// The latest entry for the prompt [id], or null.
  ApprovalActivity? forPrompt(String id) {
    for (final a in state) {
      if (a.id == id) return a;
    }
    return null;
  }

  void clear() => state = const [];

  /// Follows the account state: a lock forgets the titles; sign-out, a removed account or a new
  /// engine (null) clears the list.
  void onLisoState(LisoState? prev, LisoState? next) {
    if (next == LisoState.unlocked) return;
    if (next == LisoState.locked) {
      forgetTitles();
    } else if (state.isNotEmpty) {
      clear();
    }
  }

  /// Drops the item titles (decrypted vault data) and keeps the rest of each line. Called on
  /// lock, so the list never shows vault contents while the vault is locked.
  void forgetTitles() {
    if (state.every((a) => a.itemTitle == null)) return;
    state = [
      for (final a in state)
        a.itemTitle == null
            ? a
            : ApprovalActivity(
                id: a.id,
                time: a.time,
                outcome: a.outcome,
                source: a.source,
                action: a.action,
                tool: a.tool,
                profile: a.profile,
                clientName: a.clientName,
                approver: a.approver,
              ),
    ];
  }
}

/// Requests waiting for the user, oldest first, from every source. Sources call
/// [AgentApprovalQueue.add] and [AgentApprovalQueue.remove]; the sheet answers through
/// [AgentApprovalQueue.answer].
final agentApprovalQueueProvider =
    NotifierProvider<AgentApprovalQueue, List<ApprovalPrompt>>(
      AgentApprovalQueue.new,
    );

class AgentApprovalQueue extends Notifier<List<ApprovalPrompt>> {
  /// Clock; tests replace it.
  DateTime Function() now = DateTime.now;
  Timer? _sweep;

  @override
  List<ApprovalPrompt> build() {
    ref.onDispose(() => _sweep?.cancel());
    return const [];
  }

  /// The prompt the sheet shows (oldest first), or null.
  ApprovalPrompt? get current => state.isEmpty ? null : state.first;

  ApprovalPrompt? byId(String id) {
    for (final p in state) {
      if (p.id == id) return p;
    }
    return null;
  }

  /// Adds [p] unless one with its id is queued or it already expired. Returns whether it was
  /// added.
  bool add(ApprovalPrompt p) {
    if (byId(p.id) != null || p.expired(now())) return false;
    final next = [...state, p]
      ..sort((a, b) => a.receivedAt.compareTo(b.receivedAt));
    state = List.unmodifiable(next);
    _schedule();
    return true;
  }

  /// The source closed [id] without the user's answer from here: it expired, the requester
  /// cancelled, or another device answered ([outcome]: answeredElsewhere, with [approver]).
  /// When [outcome] is null it is [ApprovalOutcome.expired] past the expiry, else
  /// [ApprovalOutcome.cancelled]. Unknown ids (already answered here) are ignored.
  void remove(String id, {ApprovalOutcome? outcome, String? approver}) {
    final p = byId(id);
    if (p == null) return;
    if (_answering.contains(id)) {
      // An answer is on its way: its result decides. A local source drops the request as soon
      // as it is answered; this close applies only if sending fails.
      _closedWhileAnswering[id] = (outcome, approver);
      return;
    }
    // Activity first: listeners of the queue read it to say why a prompt went away.
    ref
        .read(agentApprovalActivityProvider.notifier)
        .record(
          p,
          outcome ??
              (p.expired(now())
                  ? ApprovalOutcome.expired
                  : ApprovalOutcome.cancelled),
          approver: approver,
        );
    state = List.unmodifiable(state.where((x) => x.id != id));
    _schedule();
  }

  /// Takes [id] out of the queue without an outcome (no activity entry): its source will offer
  /// it again later. Remote requests use it when the vault locks (they can only be answered
  /// unlocked) and come back after unlock.
  void drop(String id) {
    if (byId(id) == null) return;
    state = List.unmodifiable(state.where((x) => x.id != id));
    _schedule();
  }

  /// Removes every prompt from [source] without an outcome (no activity entry) and returns
  /// their ids. Remote prompts go when the account signs out or changes.
  List<String> dropSource(ApprovalSource source) {
    final gone = [
      for (final p in state)
        if (p.source == source) p.id,
    ];
    if (gone.isEmpty) return gone;
    state = List.unmodifiable(state.where((x) => x.source != source));
    _schedule();
    return gone;
  }

  final Set<String> _answering = {};
  final Map<String, (ApprovalOutcome?, String?)> _closedWhileAnswering = {};

  /// Whether an answer to [id] is being sent.
  bool isAnswering(String id) => _answering.contains(id);

  /// Answers [id] (after the caller re-authenticated for an approval). A grant is dropped for
  /// actions that are not grantable, a pause for sources without one. The decision is recorded
  /// and the prompt leaves the queue only once the answer went out: on a failure the prompt
  /// stays ([ApprovalAnswerResult.failed]) so the user can try again; when another device won
  /// it leaves as answered elsewhere ([ApprovalAnswerResult.gone]). A request that is no longer
  /// queued or already expired (then removed as expired) is [ApprovalAnswerResult.gone].
  Future<ApprovalAnswerResult> answer(
    String id,
    ApprovalDecision decision, {
    bool forAWhile = false,
    bool pause = false,
    int trustSeconds = 0,
  }) async {
    final p = byId(id);
    if (p == null) return ApprovalAnswerResult.gone;
    if (p.expired(now())) {
      remove(id, outcome: ApprovalOutcome.expired);
      return ApprovalAnswerResult.gone;
    }
    if (!_answering.add(id)) return ApprovalAnswerResult.failed;
    final approve = decision == ApprovalDecision.approve;
    final grant = approve && forAWhile && p.grantable ? p.grantSeconds : 0;
    final paused = !approve && pause && p.canPause ? p.pauseSeconds : 0;
    final trustFn = p.trust;
    final trusted =
        approve && trustSeconds > 0 && p.canTrust && trustFn != null;
    try {
      if (trusted) {
        await trustFn(trustSeconds.clamp(1, p.maxTrustSeconds));
      } else {
        await p.answer(decision, grant, paused);
      }
    } on ApprovalAnsweredElsewhere catch (e) {
      _answering.remove(id);
      if (!ref.mounted) return ApprovalAnswerResult.gone;
      remove(
        id,
        outcome: ApprovalOutcome.answeredElsewhere,
        approver: e.approver,
      );
      return ApprovalAnswerResult.gone;
    } on Object {
      _answering.remove(id);
      final closed = _closedWhileAnswering.remove(id);
      if (!ref.mounted) return ApprovalAnswerResult.failed;
      // Closed meanwhile (expired, or its source dropped it): nothing left to retry.
      if (closed != null) remove(id, outcome: closed.$1, approver: closed.$2);
      return byId(id) == null
          ? ApprovalAnswerResult.gone
          : ApprovalAnswerResult.failed;
    } finally {
      _answering.remove(id);
      _closedWhileAnswering.remove(id);
    }
    if (!ref.mounted) return ApprovalAnswerResult.sent;
    ref
        .read(agentApprovalActivityProvider.notifier)
        .record(
          p,
          approve
              ? (trusted
                    ? ApprovalOutcome.trusted
                    : grant > 0
                    ? ApprovalOutcome.approvedForAWhile
                    : ApprovalOutcome.approved)
              : (paused > 0
                    ? ApprovalOutcome.deniedAndPaused
                    : ApprovalOutcome.denied),
        );
    if (byId(id) != null) {
      state = List.unmodifiable(state.where((x) => x.id != id));
      _schedule();
    }
    return ApprovalAnswerResult.sent;
  }

  /// Removes expired prompts as [ApprovalOutcome.expired]. Runs on a timer at the next
  /// expiry, so prompts from sources without their own sweep go away too.
  void expireDue() {
    final t = now();
    for (final p in [...state]) {
      if (p.expired(t)) remove(p.id, outcome: ApprovalOutcome.expired);
    }
  }

  void _schedule() {
    _sweep?.cancel();
    _sweep = null;
    if (state.isEmpty) return;
    var next = state.first.expiresAt;
    for (final p in state) {
      if (p.expiresAt.isBefore(next)) next = p.expiresAt;
    }
    final wait = next.difference(now()) + const Duration(milliseconds: 50);
    _sweep = Timer(wait.isNegative ? Duration.zero : wait, expireDue);
  }
}
