// SPDX-License-Identifier: Apache-2.0
import 'dart:async';
import 'dart:convert';
import 'dart:ffi' as ffi;
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:liso_crypto/liso_crypto.dart' as cr;
import 'package:path/path.dart' as p;

import '../output.dart' show sanitizeText;
import '../windows.dart';

/// What an MCP client asks to do.
enum ApprovalAction {
  read('read'),
  write('change'),
  create('create'),

  /// Trash, permanent delete, folder delete, member removal.
  delete('delete'),

  /// Invite members or change their roles.
  share('share'),

  /// Run a command with secrets from the vault in its environment.
  exec('run a command with'),

  /// Send data derived from a secret to an outside service (breach check).
  external('check online');

  const ApprovalAction(this.verb);
  final String verb;

  /// Whether "Trust this agent" covers it (SPEC §15.12): reads, changes and creates. Deletes,
  /// sharing, `exec` and outside checks always ask.
  bool get trustable => this == read || this == write || this == create;

  /// Whether a time-limited grant (`--approve-for`, the desktop app's "Approve for 15 min") may
  /// cover later requests of this kind.
  bool get grantable => this == read || this == write;
}

/// One approval request. Titles and reasons are untrusted (they may contain prompt-injection
/// text); approvers show them quoted and never act on them.
class ApprovalRequest {
  ApprovalRequest({
    required this.action,
    required this.tool,
    required this.profile,
    this.clientName,
    this.clientVersion,
    this.itemId,
    this.itemTitle,
    this.vaultId,
    this.vaultName,
    this.folder,
    this.field,
    this.reason,
    this.detail,
  });

  final ApprovalAction action;
  final String tool;
  final String profile;
  final String? clientName;
  final String? clientVersion;
  final String? itemId;
  final String? itemTitle;
  final String? vaultId;
  final String? vaultName;
  final String? folder;
  final String? field;

  /// Free text from the agent (unverified).
  final String? reason;

  /// What exactly happens, written by Liso (command line, member, number of items...). May quote
  /// untrusted text; shown sanitized.
  final String? detail;

  /// Longest "Trust this agent" answer honored for this request, or null when trust is not
  /// offered. Set by [ApprovalRace] before it asks (approvers offer the choice only then).
  Duration? maxTrust;

  /// Text shown in dialogs.
  /// Plain-text summary for dialogs without custom layout (native dialog, elicitation). Every
  /// untrusted value is sanitized and truncated; the agent's reason is quoted and marked.
  String get message {
    final client = sanitizeText(clientName ?? 'An MCP client', max: 60);
    final what = field == null
        ? (action == ApprovalAction.create ? 'a new item' : 'an item')
        : 'the field "${sanitizeText(field!, max: 60)}" of';
    final special = _toolPhrases[tool];
    final b = StringBuffer()
      ..writeln(special == null ? '$client wants to ${action.verb} $what:' : '$client wants to $special:')
      ..writeln();
    if (special == null || itemTitle != null) {
      b
        ..writeln('"${sanitizeText(itemTitle ?? '(new item)', max: 120)}"')
        ..writeln('Vault: ${sanitizeText(vaultName ?? vaultId ?? '-', max: 60)}');
    }
    if (detail != null && detail!.trim().isNotEmpty) {
      b.writeln(sanitizeText(detail!, max: 300));
    }
    if (reason != null && reason!.trim().isNotEmpty) {
      b
        ..writeln()
        ..writeln("Agent's reason (not verified):")
        ..writeln('"${sanitizeText(reason!, max: 200)}"');
    }
    b
      ..writeln()
      ..write('Profile "${sanitizeText(profile, max: 40)}" · ${sanitizeText(tool, max: 40)}');
    return b.toString();
  }

  /// One-line headline for dialogs with a title ("Claude Code wants to read the "password"
  /// field of "GitHub""). Untrusted values are sanitized and shortened.
  String get headline {
    final client = sanitizeText(clientName ?? 'An MCP client', max: 60);
    final title = itemTitle == null ? null : '"${sanitizeText(itemTitle!, max: 80)}"';
    final special = _toolPhrases[tool];
    if (special != null) {
      final takesItem = special.endsWith(' of') || special.endsWith(' for');
      return '$client wants to $special${takesItem && title != null ? ' $title' : ''}';
    }
    if (action == ApprovalAction.create) {
      return '$client wants to create ${title ?? 'a new item'}';
    }
    final what = field == null ? '' : 'the "${sanitizeText(field!, max: 40)}" field of ';
    return '$client wants to ${action.verb} $what${title ?? 'an item'}';
  }

  /// The lines under [headline]: vault, what exactly happens, the agent's quoted reason, and
  /// the profile and tool.
  String get details {
    final b = StringBuffer();
    if (itemTitle != null || vaultName != null || vaultId != null) {
      b.writeln('Vault: ${sanitizeText(vaultName ?? vaultId ?? '-', max: 60)}');
    }
    if (detail != null && detail!.trim().isNotEmpty) {
      b.writeln(sanitizeText(detail!, max: 300));
    }
    if (reason != null && reason!.trim().isNotEmpty) {
      if (b.isNotEmpty) b.writeln();
      b
        ..writeln("Agent's reason (not verified):")
        ..writeln('"${sanitizeText(reason!, max: 200)}"');
    }
    if (b.isNotEmpty) b.writeln();
    b.write('Profile "${sanitizeText(profile, max: 40)}" · ${sanitizeText(tool, max: 40)}');
    return b.toString();
  }

  /// Tools whose own wording says more than their action's verb (`sign_data` travels as
  /// `exec`, `check_breach` as `external`, ...). The CLI picks the tool, never the agent.
  static const _toolPhrases = {
    'sign_data': 'sign a message with your Liso identity',
    'encrypt_text': 'encrypt a message',
    'decrypt_text': 'decrypt a message',
    'inject_secrets': 'write secrets into a file',
    'http_with_secrets': 'send a web request with your secrets',
    'create_email_alias': 'create an email alias',
    'get_totp': 'get a two-factor code for',
    'check_breach': 'check passwords against known breaches',
    'health_report': "check your vault's password health",
    'upload_file': 'upload a file',
    'get_file': 'open a file',
    'delete_file': 'delete a file for good',
    'delete_item_permanently': 'delete an item for good',
    'trash_item': 'move an item to the trash',
    'delete_folder': 'delete a folder',
    'invite_member': 'invite someone to a shared vault',
    'remove_member': 'remove someone from a shared vault',
    'change_role': "change a member's role",
    'restore_item_version': 'restore an earlier password of',
  };

  /// Whether a time-limited grant (`--approve-for`, "Approve for 15 min") may cover later
  /// requests like this one. Only item-bound reads and writes are grantable; item-less tools
  /// such as `decrypt_text` and `health_report` are always approve-once.
  bool get grantable => action.grantable && itemId != null && itemId!.isNotEmpty;

  /// Key for `--approve-for` / "Approve for 15 min" grants. Includes [tool] so different tools
  /// targeting the same item (or none) never share a grant.
  String get grantKey => '${action.name}|$tool|${itemId ?? '*new*'}|${field ?? '*'}';

  Map<String, Object?> toIpcJson(String requestId, String nonce, Duration timeout) => {
    'v': 1,
    'type': 'liso.approval.request',
    'request_id': requestId,
    'nonce': nonce,
    'action': action.name,
    'tool': tool,
    'profile': profile,
    'client': {'name': clientName, 'version': clientVersion},
    'item': {'id': itemId, 'title': itemTitle, 'vault_id': vaultId, 'vault': vaultName, 'folder': folder},
    'field': field,
    'reason': reason,
    'detail': detail,
    'requested_at': DateTime.now().millisecondsSinceEpoch,
    'timeout_ms': timeout.inMilliseconds,
    if (maxTrust != null && maxTrust! > Duration.zero) 'max_trust_seconds': maxTrust!.inSeconds,
  };
}

class ApprovalDecision {
  const ApprovalDecision({
    required this.approved,
    required this.approver,
    this.grant,
    this.note,
    this.pause,
    this.noAnswer = false,
    this.deviceName,
    this.trust,
  });

  const ApprovalDecision.denied(this.approver, [this.note])
    : approved = false,
      grant = null,
      pause = null,
      noAnswer = false,
      deviceName = null,
      trust = null;

  /// A denial because nobody answered in time (dialog gave up, app timed out). In the
  /// [ApprovalRace] it does not end the race while another approver is still asking.
  const ApprovalDecision.noAnswer(this.approver, [this.note])
    : approved = false,
      grant = null,
      pause = null,
      noAnswer = true,
      deviceName = null,
      trust = null;

  final bool approved;

  /// Which approver decided (`desktop-app`, `native-dialog`, `remote:<device_id>`,
  /// `elicitation`, `grant`, `pause`, `none`).
  final String approver;

  /// How long the user allowed similar requests without asking (desktop app, remote devices);
  /// zero is "Approve". Null for approvers without a grant choice, which get `--approve-for`.
  final Duration? grant;
  final String? note;

  /// "Deny and pause this agent" (remote answers): deny this profile's requests without asking
  /// until it ends.
  final Duration? pause;

  /// See [ApprovalDecision.noAnswer].
  final bool noAnswer;

  /// The device that answered (remote answers), as the account names it.
  final String? deviceName;

  /// "Trust this agent" for this long (desktop app, remote devices); capped by the request's
  /// [ApprovalRequest.maxTrust].
  final Duration? trust;
}

// ---------------------------------------------------------------- agent trust

/// "Trust this agent" state per profile (SPEC §15.12). [AgentFileTrusts] persists it with a MAC.
abstract interface class AgentTrusts {
  /// The active trust of [profile], or null.
  ({DateTime until, String by})? trustOf(String profile, DateTime now);
  void trust(String profile, DateTime until, String by);
  void revoke(String profile);
}

class MemoryAgentTrusts implements AgentTrusts {
  final Map<String, ({DateTime until, String by})> _m = {};

  @override
  ({DateTime until, String by})? trustOf(String profile, DateTime now) {
    final t = _m[profile];
    if (t == null) return null;
    if (!now.isBefore(t.until)) {
      _m.remove(profile);
      return null;
    }
    return t;
  }

  @override
  void trust(String profile, DateTime until, String by) => _m[profile] = (until: until, by: by);

  @override
  void revoke(String profile) => _m.remove(profile);
}

/// Lets an approver that lost the [ApprovalRace] stop asking (close the IPC socket, kill the
/// dialog, withdraw the remote request).
class ApprovalCancellation {
  final _done = Completer<void>();

  bool get isCancelled => _done.isCompleted;
  Future<void> get whenCancelled => _done.future;

  void cancel() {
    if (!_done.isCompleted) _done.complete();
  }
}

/// The approver cannot be used right now (not running, no GUI, broken); the chain moves on.
class ApproverUnavailable implements Exception {
  const ApproverUnavailable(this.reason);
  final String reason;
  @override
  String toString() => 'ApproverUnavailable: $reason';
}

abstract interface class Approver {
  String get id;
  Future<bool> isAvailable();

  /// Throws [ApproverUnavailable] to let the next approver decide.
  Future<ApprovalDecision> request(ApprovalRequest r);
}

/// An approver that can stop asking when another approver answered first.
abstract interface class CancellableApprover implements Approver {
  /// Like [request]; after [cancel] fires it stops asking and its result is ignored.
  Future<ApprovalDecision> requestCancellable(
    ApprovalRequest r,
    ApprovalCancellation cancel,
  );
}

/// Where "Deny and pause this agent" pauses live: in memory, and in `agents.json` so a
/// restarted `liso mcp` keeps them.
abstract interface class ApprovalPauses {
  /// The active pause of [profile], or null.
  ({DateTime until, String by})? pauseOf(String profile, DateTime now);
  void pause(String profile, DateTime until, String by);
}

/// [ApprovalPauses] kept in memory only.
class MemoryApprovalPauses implements ApprovalPauses {
  final Map<String, ({DateTime until, String by})> _p = {};

  @override
  ({DateTime until, String by})? pauseOf(String profile, DateTime now) {
    final p = _p[profile];
    if (p == null) return null;
    if (!now.isBefore(p.until)) {
      _p.remove(profile);
      return null;
    }
    return p;
  }

  @override
  void pause(String profile, DateTime until, String by) => _p[profile] = (until: until, by: by);
}

class _Outcome {
  const _Outcome(this.started, this.decision);
  static const _Outcome unavailable = _Outcome(false, null);

  /// An approver was available and asked the user.
  final bool started;

  /// Its answer (null when unavailable or cancelled).
  final ApprovalDecision? decision;

  bool get decided => decision != null && !decision!.noAnswer;
}

/// The approval race (plan A1, PLAN §9.3): the first available [local] approver (the desktop
/// app over IPC, else the native dialog) and the [remote] approver (the user's other devices)
/// ask at the same time. The first decision wins, and a denial from either is final; the loser
/// is cancelled. A [ApprovalDecision.noAnswer] denial waits for the other side. The [fallback]
/// approvers (MCP elicitation) run one after another only when neither side was available.
/// Deny by default.
///
/// A local approver that throws [ApproverUnavailable] hands over to the next local one, as the
/// old chain did. Grants (`--approve-for`, "Approve for 15 min") cover later requests of
/// grantable actions; pauses ("Deny and pause", remote only) deny the profile's requests
/// without asking until they end.
class ApprovalRace {
  ApprovalRace(
    this.local, {
    this.remote,
    this.fallback = const [],
    this.approveFor,
    ApprovalPauses? pauses,
    this.trusts,
    DateTime Function()? now,
  }) : pauses = pauses ?? MemoryApprovalPauses(),
       _now = now ?? DateTime.now;

  /// "Trust this agent" store; null turns trust off (the choice is not offered).
  final AgentTrusts? trusts;

  /// Whether [r] falls inside an active trust and under the burst limits.
  bool _trusted(ApprovalRequest r) {
    final t = trusts;
    if (t == null || !r.action.trustable) return false;
    final now = _now();
    if (t.trustOf(r.profile, now) == null) return false;
    final since = now.subtract(burstWindow);
    _trustedReads.removeWhere((e) => e.$1.isBefore(since));
    _trustedCreates.removeWhere((e) => e.isBefore(since));
    if (r.action == ApprovalAction.create) {
      if (_trustedCreates.length >= burstCreates) return false;
      _trustedCreates.add(now);
      return true;
    }
    if (r.action == ApprovalAction.read) {
      final item = r.itemId ?? '';
      final distinct = {for (final e in _trustedReads) e.$2};
      if (!distinct.contains(item) && distinct.length >= burstDistinctReads) return false;
      _trustedReads.add((now, item));
    }
    return true;
  }

  /// Local approvers in order of preference; only the first available one asks.
  final List<Approver> local;

  /// The user's other devices (`RemoteApprover`); null when remote approval is off.
  final Approver? remote;

  /// Last resort when neither local nor remote is available (MCP elicitation).
  final List<Approver> fallback;

  /// `--approve-for`: after an approval, the same action on the same item and field is allowed
  /// without asking until it expires. Only reads and changes are granted this way.
  final Duration? approveFor;

  final ApprovalPauses pauses;

  /// Longest grant an approver may give ("Approve for 15 min") when `--approve-for` is not set.
  static const Duration appGrantLimit = Duration(minutes: 15);

  /// Longest "Trust this agent" (SPEC §15.12).
  static const Duration trustLimit = Duration(hours: 24);

  /// While trusted, more than this many different items read, or this many creates, within
  /// [burstWindow] asks again (a prompt-injected agent sweeping the vault).
  static const int burstDistinctReads = 25;
  static const int burstCreates = 10;
  static const Duration burstWindow = Duration(minutes: 5);
  final List<(DateTime, String)> _trustedReads = [];
  final List<DateTime> _trustedCreates = [];
  final DateTime Function() _now;
  final Map<String, DateTime> _grants = {};

  /// The longest grant an approver may give for a grantable action.
  Duration get maxGrant {
    final limit = approveFor;
    return limit != null && limit > Duration.zero ? limit : appGrantLimit;
  }

  /// The denial for [profile] while "Deny and pause" is in effect, else null. Callers check it
  /// before their own policy too, so a pause also stops requests that would not prompt.
  ApprovalDecision? pausedDecision(String profile) {
    final paused = pauses.pauseOf(profile, _now());
    if (paused == null) return null;
    return ApprovalDecision.denied(
      'pause',
      'paused by the user on ${sanitizeText(paused.by, max: 60)} until ${paused.until.toLocal()}',
    );
  }

  Future<ApprovalDecision> approve(ApprovalRequest r) async {
    final paused = pausedDecision(r.profile);
    if (paused != null) return paused;
    if (_trusted(r)) return const ApprovalDecision(approved: true, approver: 'trust');
    if (trusts != null && r.action.trustable) r.maxTrust = trustLimit;
    final g = _grants[r.grantKey];
    if (g != null && r.grantable) {
      if (_now().isBefore(g)) {
        return const ApprovalDecision(approved: true, approver: 'grant');
      }
      _grants.remove(r.grantKey);
    }
    final d = await _race(r);
    _remember(r, d);
    return d;
  }

  /// Whether decision [d] carries the user's own grant choice ("Approve" vs "Approve for 15
  /// min"): answers from the desktop app over IPC and from remote devices, or any decision that
  /// sets [ApprovalDecision.grant]. Such a grant is only capped here (SPEC §15.11), so
  /// "Approve" (0) stays once. Approvers without grant UI (elicitation, the Windows and Linux
  /// dialogs) imply `--approve-for` when it is set.
  static bool carriesOwnGrant(ApprovalDecision d) =>
      d.grant != null || d.approver == 'desktop-app' || d.approver.startsWith('remote:');

  void _remember(ApprovalRequest r, ApprovalDecision d) {
    final t = d.trust;
    final offered = r.maxTrust;
    final store = trusts;
    if (d.approved && t != null && t > Duration.zero && offered != null && store != null && r.action.trustable) {
      final cap = offered < trustLimit ? offered : trustLimit;
      final by = d.deviceName ?? (d.approver == 'desktop-app' ? 'the Liso app' : 'another device');
      store.trust(r.profile, _now().add(t > cap ? cap : t), sanitizeText(by, max: 60));
      return;
    }
    if (d.approved && r.grantable) {
      final limit = maxGrant;
      final Duration? grant;
      if (carriesOwnGrant(d)) {
        final asked = d.grant ?? Duration.zero;
        grant = asked > limit ? limit : asked;
      } else {
        final explicit = approveFor;
        grant = explicit != null && explicit > Duration.zero ? explicit : null;
      }
      if (grant != null && grant > Duration.zero) _grants[r.grantKey] = _now().add(grant);
    }
    final p = d.pause;
    if (!d.approved && p != null && p > Duration.zero) {
      pauses.pause(r.profile, _now().add(p), sanitizeText(d.deviceName ?? 'another device', max: 60));
    }
  }

  Future<ApprovalDecision> _race(ApprovalRequest r) async {
    final localCancel = ApprovalCancellation();
    final remoteCancel = ApprovalCancellation();
    final winner = Completer<ApprovalDecision?>();
    final outcomes = <_Outcome>[];
    var running = 0;

    void settle(_Outcome o, ApprovalCancellation other) {
      outcomes.add(o);
      running--;
      if (winner.isCompleted) return;
      if (o.decided) {
        other.cancel();
        winner.complete(o.decision);
      } else if (running == 0) {
        winner.complete(null);
      }
    }

    final remote = this.remote;
    running = remote == null ? 1 : 2;
    unawaited(_runLocal(r, localCancel).then((o) => settle(o, remoteCancel)));
    if (remote != null) {
      unawaited(_ask(remote, r, remoteCancel).then((o) => settle(o, localCancel)));
    }
    final d = await winner.future;
    if (d != null) return d;
    // Nobody answered: say why each side stayed quiet (e.g. the request never reached the
    // phones because the server refused it), so the user and the agent see the real cause.
    final quiet = outcomes.map((o) => o.decision).whereType<ApprovalDecision>().toList();
    if (quiet.length == 1) return quiet.single;
    if (quiet.length > 1) {
      return ApprovalDecision.noAnswer(
        quiet.map((d) => d.approver).join('+'),
        quiet.map((d) => '${d.approver}: ${d.note ?? 'no answer'}').join('; '),
      );
    }
    if (outcomes.any((o) => o.started)) {
      return const ApprovalDecision.noAnswer('none', 'no answer (deny by default)');
    }
    for (final a in fallback) {
      final o = await _ask(a, r, ApprovalCancellation());
      if (o.decision != null) return o.decision!;
    }
    return const ApprovalDecision.denied('none', 'no approver available (deny by default)');
  }

  Future<_Outcome> _runLocal(ApprovalRequest r, ApprovalCancellation cancel) async {
    for (final a in local) {
      if (cancel.isCancelled) return _Outcome.unavailable;
      final o = await _ask(a, r, cancel);
      if (o.started || o.decision != null) return o;
    }
    return _Outcome.unavailable;
  }

  /// Asks [a] if it is available. Unavailable (or throwing [ApproverUnavailable]) gives
  /// [_Outcome.unavailable]; any other failure is a denial.
  static Future<_Outcome> _ask(Approver a, ApprovalRequest r, ApprovalCancellation cancel) async {
    bool available;
    try {
      available = await a.isAvailable();
    } on Object {
      available = false;
    }
    if (!available || cancel.isCancelled) return _Outcome.unavailable;
    try {
      final d = a is CancellableApprover ? await a.requestCancellable(r, cancel) : await a.request(r);
      if (cancel.isCancelled) return const _Outcome(true, null);
      return _Outcome(true, d);
    } on ApproverUnavailable {
      return _Outcome.unavailable;
    } on Object {
      if (cancel.isCancelled) return const _Outcome(true, null);
      return _Outcome(true, ApprovalDecision.denied(a.id, 'approver failed'));
    }
  }
}

// ---------------------------------------------------------------- desktop app IPC

/// Size of the desktop-app pairing key (`liso mcp link-app`).
const int approvalKeyLength = 32;

/// Reads the pairing key file: base64url of 32 bytes on the first line. Null when it is
/// missing, malformed, or readable by others: group or other permission bits on POSIX; on
/// Windows an owner other than this user or a DACL entry for anyone besides this user,
/// LocalSystem and Administrators (then IPC approvals are unavailable). [trusted] replaces the
/// Windows check in tests.
Uint8List? loadApprovalKey(String path, {bool Function(String path)? trusted}) {
  try {
    final f = File(path);
    if (!f.existsSync()) return null;
    if (Platform.isWindows) {
      if (!(trusted ?? windowsPathTrusted)(path)) return null;
    } else if (f.statSync().mode & 0x3f != 0) {
      return null; // 0o077
    }
    final k = cr.fromBase64Url(f.readAsLinesSync().first.trim());
    return k.length == approvalKeyLength ? k : null;
  } on Object {
    return null;
  }
}

/// The user id of this process (POSIX `getuid`), or null when it cannot be read.
int? currentUid() {
  if (Platform.isWindows) return null;
  try {
    final getuid = ffi.DynamicLibrary.process().lookupFunction<ffi.Uint32 Function(), int Function()>('getuid');
    return getuid();
  } on Object {
    return null;
  }
}

/// Owner uid of [path] without following links (`stat -f %u` on macOS/BSD, `stat -c %u` on
/// Linux), or null when it cannot be read.
int? fileOwnerUid(String path) {
  if (Platform.isWindows) return null;
  final exe = ['/usr/bin/stat', '/bin/stat'].firstWhere((e) => File(e).existsSync(), orElse: () => '');
  if (exe.isEmpty) return null;
  try {
    final r = Process.runSync(exe, Platform.isLinux ? ['-c', '%u', path] : ['-f', '%u', path]);
    if (r.exitCode != 0) return null;
    return int.tryParse('${r.stdout}'.trim());
  } on Object {
    return null;
  }
}

/// The text the desktop app MACs in its answer (HMAC-SHA256 under the pairing key). A "Trust
/// this agent" answer (`trust_seconds` > 0, only when the request offered `max_trust_seconds`)
/// uses the v2 text, which also binds the trust.
Uint8List approvalResponseMacInput(
  String requestId,
  String nonce,
  String decision,
  int grantSeconds, {
  int trustSeconds = 0,
}) => trustSeconds > 0
    ? cr.utf8Bytes('liso.approval.response.v2\n$requestId\n$nonce\n$decision\n$grantSeconds\n$trustSeconds')
    : cr.utf8Bytes('liso.approval.response.v1\n$requestId\n$nonce\n$decision\n$grantSeconds');

/// The text the CLI MACs in its request, so the app can ignore requests from other processes.
Uint8List approvalRequestMacInput(String requestId, String nonce, String action, String? itemId, String? field) =>
    cr.utf8Bytes('liso.approval.request.v1\n$requestId\n$nonce\n$action\n${itemId ?? ''}\n${field ?? ''}');

/// The text the app MACs to prove it holds the pairing key before the CLI sends a request over
/// the loopback transport (Windows). Its prefix differs from the request and response inputs,
/// so a hello MAC can never stand in for either.
Uint8List approvalHelloMacInput(String challenge) => cr.utf8Bytes('liso.approval.hello.v1\n$challenge');

/// One connection to the desktop app: lines out, lines in.
abstract interface class ApprovalChannel {
  Future<void> send(String line);

  /// The next line; throws [TimeoutException] after [timeout] and [StateError] when the app
  /// closed the connection.
  Future<String> receive(Duration timeout);
  void close();
}

/// How the CLI reaches the desktop app. [UnixSocketApprovalTransport] on macOS and Linux,
/// [LoopbackApprovalTransport] on Windows; tests can supply their own.
abstract interface class ApprovalTransport {
  /// The socket or endpoint-file path (shown by `liso mcp doctor`).
  String get endpoint;

  /// Owner and permission checks on the endpoint; false makes the approver unavailable.
  bool trusted();

  /// Connects (and authenticates the app where the transport needs it). Throws
  /// [ApproverUnavailable] when the app is not there.
  Future<ApprovalChannel> open(Uint8List key);
}

/// [ApprovalChannel] over a [Socket].
class SocketApprovalChannel implements ApprovalChannel {
  SocketApprovalChannel(this._socket)
    : _lines = StreamIterator(
        _socket.cast<List<int>>().transform(utf8.decoder).transform(const LineSplitter()),
      );

  final Socket _socket;
  final StreamIterator<String> _lines;

  @override
  Future<void> send(String line) async {
    _socket.write('$line\n');
    await _socket.flush();
  }

  @override
  Future<String> receive(Duration timeout) async {
    if (!await _lines.moveNext().timeout(timeout)) throw StateError('connection closed');
    return _lines.current;
  }

  @override
  void close() => _socket.destroy();
}

/// Unix domain socket transport (macOS, Linux). Before connecting, the socket and its directory
/// must be owned by this user (uid) and have no group or other permission bits.
class UnixSocketApprovalTransport implements ApprovalTransport {
  UnixSocketApprovalTransport(this.socketPath, {int? Function()? uid, int? Function(String path)? ownerOf})
    : _uid = uid ?? currentUid,
      _ownerOf = ownerOf ?? fileOwnerUid;

  final String socketPath;
  final int? Function() _uid;
  final int? Function(String path) _ownerOf;

  @override
  String get endpoint => socketPath;

  @override
  bool trusted() {
    if (Platform.isWindows) return false;
    if (FileSystemEntity.typeSync(socketPath, followLinks: false) != FileSystemEntityType.unixDomainSock) {
      return false;
    }
    final me = _uid();
    if (me == null) return false;
    final dir = p.dirname(socketPath);
    if (FileSystemEntity.typeSync(dir, followLinks: false) != FileSystemEntityType.directory) return false;
    for (final path in [dir, socketPath]) {
      if (FileStat.statSync(path).mode & 0x3f != 0) return false; // no group/other bits (0o077)
      if (_ownerOf(path) != me) return false;
    }
    return true;
  }

  @override
  Future<ApprovalChannel> open(Uint8List key) async {
    try {
      final s = await Socket.connect(InternetAddress(socketPath, type: InternetAddressType.unix), 0)
          .timeout(const Duration(seconds: 2));
      return SocketApprovalChannel(s);
    } on Object {
      throw const ApproverUnavailable('desktop app not listening');
    }
  }
}

/// Loopback TCP transport (Windows, where dart:io has no Unix domain sockets). The app listens
/// on 127.0.0.1 at a random port and writes `{"v":1,"port":N}` to an endpoint file that only
/// this user can read or write. Other local users can reach the port but not the key, so:
///
/// - the endpoint file and its directory must be owned by this user and private
///   ([windowsPathTrusted]; [trustPath] replaces that check, which defaults to the POSIX
///   owner/mode check off Windows);
/// - after connecting, the CLI sends `{"v":1,"type":"liso.approval.hello","challenge"}` and the
///   app must answer `{"v":1,"type":"liso.approval.hello","mac"}` with
///   mac = base64url(HMAC-SHA256(key, [approvalHelloMacInput])) before the request (which
///   carries item titles and the agent's reason) is sent. A process that grabbed a stale port
///   learns nothing and cannot answer;
/// - the request and response that follow are the same MACed lines as on the Unix socket.
class LoopbackApprovalTransport implements ApprovalTransport {
  LoopbackApprovalTransport(this.endpointFile, {bool Function(String path)? trustPath, this.helloTimeout = const Duration(seconds: 5)})
    : _trust = trustPath ?? (Platform.isWindows ? windowsPathTrusted : _posixPrivate);

  final String endpointFile;
  final Duration helloTimeout;
  final bool Function(String path) _trust;

  static bool _posixPrivate(String path) {
    final me = currentUid();
    return me != null && FileStat.statSync(path).mode & 0x3f == 0 && fileOwnerUid(path) == me;
  }

  @override
  String get endpoint => endpointFile;

  @override
  bool trusted() {
    if (FileSystemEntity.typeSync(endpointFile, followLinks: false) != FileSystemEntityType.file) return false;
    final dir = p.dirname(endpointFile);
    if (FileSystemEntity.typeSync(dir, followLinks: false) != FileSystemEntityType.directory) return false;
    return _trust(dir) && _trust(endpointFile);
  }

  /// The port in the endpoint file, or null.
  int? port() {
    try {
      final j = jsonDecode(File(endpointFile).readAsStringSync());
      if (j is! Map<String, Object?> || j['v'] != 1) return null;
      final port = j['port'];
      return port is int && port > 0 && port < 65536 ? port : null;
    } on Object {
      return null;
    }
  }

  @override
  Future<ApprovalChannel> open(Uint8List key) async {
    final port = this.port();
    if (port == null) throw const ApproverUnavailable('no desktop app endpoint');
    Socket s;
    try {
      s = await Socket.connect(InternetAddress.loopbackIPv4, port, timeout: const Duration(seconds: 2));
    } on Object {
      throw const ApproverUnavailable('desktop app not listening');
    }
    final ch = SocketApprovalChannel(s);
    try {
      final challenge = cr.toBase64Url(cr.randomBytes(32));
      await ch.send(jsonEncode({'v': 1, 'type': 'liso.approval.hello', 'challenge': challenge}));
      final j = jsonDecode(await ch.receive(helloTimeout));
      final mac = j is Map<String, Object?> && j['v'] == 1 && j['type'] == 'liso.approval.hello' ? j['mac'] : null;
      if (mac is! String ||
          !cr.bytesEqual(cr.fromBase64Url(mac), cr.hmacSha256(key, approvalHelloMacInput(challenge)))) {
        throw const FormatException('bad hello');
      }
      return ch;
    } on Object {
      ch.close();
      throw const ApproverUnavailable('the process on the approval port does not hold the pairing key');
    }
  }
}

/// File name of the loopback endpoint next to the Unix socket (macOS and Linux fallback).
const String loopbackEndpointName = 'approval-endpoint.json';

/// macOS and Linux: the Unix socket, else loopback TCP through the endpoint file beside it.
/// The sandboxed Mac App Store app may not bind a Unix socket outside its container (even in a
/// folder the user picked), so it listens on 127.0.0.1 and writes the endpoint file instead,
/// with the same key-proof hello as on Windows.
class SocketOrLoopbackTransport implements ApprovalTransport {
  SocketOrLoopbackTransport(this.socket, this.loopback);

  final ApprovalTransport socket;
  final ApprovalTransport loopback;

  @override
  String get endpoint => socket.trusted() || !loopback.trusted() ? socket.endpoint : loopback.endpoint;

  @override
  bool trusted() => socket.trusted() || loopback.trusted();

  /// Connection failures surface as plain errors (not [ApproverUnavailable]), so the approver
  /// starts the app and tries again, as it does for a stale socket.
  @override
  Future<ApprovalChannel> open(Uint8List key) async {
    Object? socketError;
    if (socket.trusted()) {
      try {
        return await socket.open(key);
      } on Object catch (e) {
        // a stale socket from an earlier, unsandboxed app: try the loopback endpoint
        if (!loopback.trusted()) rethrow;
        socketError = e;
      }
    }
    if (!loopback.trusted()) throw const ApproverUnavailable('approval endpoint not trusted');
    try {
      return await loopback.open(key);
    } on ApproverUnavailable catch (e) {
      if (e.reason == 'desktop app not listening' || e.reason == 'no desktop app endpoint') {
        throw socketError ?? const SocketException('desktop app not listening');
      }
      rethrow;
    }
  }
}

/// Approval by the Liso desktop app over local IPC (PLAN §9.3 step 1):
///
/// - Pairing: `liso mcp link-app` writes a random 32-byte key (base64url) to
///   [CliPaths.approvalKey] (0600; on Windows private to the user by ACL). The app reads it once
///   (or the user pastes it) and keeps it in its keychain. Without a key this approver is
///   unavailable.
/// - Transport ([ApprovalTransport]): a Unix domain socket at [defaultSocketPath] on macOS and
///   Linux ([UnixSocketApprovalTransport]); loopback TCP found through a private endpoint file,
///   with a key-proof hello first, on Windows ([LoopbackApprovalTransport]).
/// - One request per connection, UTF-8 JSON terminated by `\n`:
///   `{"v":1,"type":"liso.approval.request","request_id","nonce",
///   "action":"read|write|create|delete|share|exec|external",
///   "tool","profile","client":{"name","version"},"item":{"id","title","vault_id","vault",
///   "folder"},"field","reason","detail","requested_at","timeout_ms","mac"}`, where `mac` is
///   base64url(HMAC-SHA256(key, [approvalRequestMacInput])).
/// - The app shows the request, confirms with biometrics, and answers one line:
///   `{"v":1,"type":"liso.approval.response","request_id","nonce","decision":"approve|deny",
///   "grant_seconds":0,"mac"}` with `mac` = base64url(HMAC-SHA256(key,
///   [approvalResponseMacInput])). `request_id` and `nonce` must echo the request.
/// - No endpoint, wrong owner or permissions, connection refused or a failed hello:
///   unavailable (next approver). Connected but no answer within the timeout, a malformed
///   answer, a mismatched id/nonce or a bad MAC: denied.
class DesktopIpcApprover implements CancellableApprover {
  DesktopIpcApprover({
    String? socketPath,
    ApprovalTransport? transport,
    required Uint8List? pairingKey,
    this.timeout = const Duration(seconds: 120),
    int? Function()? uid,
    int? Function(String path)? ownerOf,
    this.launchApp,
    this.launchWait = const Duration(seconds: 8),
  }) : assert(socketPath != null || transport != null),
       transport = transport ??
           (Platform.isWindows
               ? LoopbackApprovalTransport(socketPath!)
               : SocketOrLoopbackTransport(
                   UnixSocketApprovalTransport(socketPath!, uid: uid, ownerOf: ownerOf),
                   LoopbackApprovalTransport(p.join(p.dirname(socketPath), loopbackEndpointName)),
                 )),
       _key = pairingKey == null ? null : Uint8List.fromList(pairingKey);

  final ApprovalTransport transport;
  final Duration timeout;
  final Uint8List? _key;

  /// The socket or endpoint-file path.
  String get socketPath => transport.endpoint;

  /// Longest grant the app may give in one answer.
  static const int maxGrantSeconds = 8 * 3600;

  @override
  String get id => 'desktop-app';

  /// `$LISO_APPROVAL_SOCKET`, else `$XDG_RUNTIME_DIR/liso/approval.sock` on Linux, else
  /// `<run dir>/approval.sock`; Windows: `<run dir>\approval-endpoint.json` (the loopback
  /// endpoint file; [runDir] is [CliPaths.approvalRunDir]). The same owner and permission checks
  /// apply to an overridden path.
  static String defaultSocketPath(String runDir, Map<String, String> env, {bool? windows}) {
    final o = env['LISO_APPROVAL_SOCKET'];
    if (o != null && o.isNotEmpty) return o;
    if (windows ?? Platform.isWindows) return p.windows.join(runDir, 'approval-endpoint.json');
    final xdg = env['XDG_RUNTIME_DIR'];
    if (Platform.isLinux && xdg != null && xdg.isNotEmpty) return p.join(xdg, 'liso', 'approval.sock');
    return p.join(runDir, 'approval.sock');
  }

  /// Owner and permission checks on the endpoint and its directory.
  bool socketTrusted() => transport.trusted();

  /// Starts the installed Liso desktop app in the background (macOS: `open -g`), so a linked
  /// app that is not running still gets the request instead of the bare OS dialog. Returns
  /// false when no app is installed. Null: never launch (tests, other platforms).
  final Future<bool> Function()? launchApp;

  /// How long to wait for a launched app to start listening.
  final Duration launchWait;

  /// A launch that did not bring the app up is not retried for a while, so every request does
  /// not wait [launchWait] when the app is installed but not linked.
  static DateTime? _launchFailedAt;
  static const Duration launchRetryAfter = Duration(minutes: 10);

  /// Launches the app and waits until its endpoint answers. True when it is listening.
  Future<bool> _wakeApp(Uint8List key) async {
    final launch = launchApp;
    if (launch == null) return false;
    final failed = _launchFailedAt;
    if (failed != null && DateTime.now().difference(failed) < launchRetryAfter) return false;
    bool started;
    try {
      started = await launch();
    } on Object {
      started = false;
    }
    if (started) {
      final deadline = DateTime.now().add(launchWait);
      while (DateTime.now().isBefore(deadline)) {
        await Future<void>.delayed(const Duration(milliseconds: 250));
        if (!transport.trusted()) continue;
        try {
          (await transport.open(key)).close();
          _launchFailedAt = null;
          return true;
        } on Object {
          // not listening yet
        }
      }
    }
    _launchFailedAt = DateTime.now();
    return false;
  }

  @override
  Future<bool> isAvailable() async {
    final key = _key;
    if (key == null) return false;
    if (transport.trusted()) return true;
    return _wakeApp(key);
  }

  @override
  Future<ApprovalDecision> request(ApprovalRequest r) => requestCancellable(r, ApprovalCancellation());

  /// Cancelling closes the connection; the app then drops the request.
  @override
  Future<ApprovalDecision> requestCancellable(ApprovalRequest r, ApprovalCancellation cancel) async {
    final key = _key;
    if (key == null) throw const ApproverUnavailable('desktop app not linked');
    final requestId = cr.toBase64Url(cr.randomBytes(16));
    final nonce = cr.toBase64Url(cr.randomBytes(16));
    if (!transport.trusted()) throw const ApproverUnavailable('approval endpoint not trusted');
    ApprovalChannel ch;
    try {
      ch = await transport.open(key);
    } on ApproverUnavailable {
      rethrow;
    } on Object {
      // A socket left behind by an app that quit: start the app and try once more.
      if (!await _wakeApp(key)) throw const ApproverUnavailable('desktop app not listening');
      try {
        ch = await transport.open(key);
      } on Object {
        throw const ApproverUnavailable('desktop app not listening');
      }
    }
    if (cancel.isCancelled) {
      ch.close();
      throw const ApproverUnavailable('cancelled');
    }
    unawaited(cancel.whenCancelled.then((_) => ch.close()));
    try {
      final body = r.toIpcJson(requestId, nonce, timeout)
        ..['mac'] = cr.toBase64Url(cr.hmacSha256(
          key,
          approvalRequestMacInput(requestId, nonce, r.action.name, r.itemId, r.field),
        ));
      await ch.send(jsonEncode(body));
      final line = await ch.receive(timeout);
      final j = jsonDecode(line);
      if (j is! Map<String, Object?> ||
          j['v'] != 1 ||
          j['type'] != 'liso.approval.response' ||
          j['request_id'] != requestId ||
          j['nonce'] != nonce) {
        return ApprovalDecision.denied(id, 'invalid answer from the desktop app');
      }
      final decision = j['decision'];
      final secs = j['grant_seconds'] ?? 0;
      final trustSecs = j['trust_seconds'] ?? 0;
      final mac = j['mac'];
      final maxTrust = r.maxTrust?.inSeconds ?? 0;
      if ((decision != 'approve' && decision != 'deny') ||
          secs is! int ||
          secs < 0 ||
          secs > maxGrantSeconds ||
          trustSecs is! int ||
          trustSecs < 0 ||
          trustSecs > maxTrust ||
          (trustSecs > 0 && (decision != 'approve' || secs != 0)) ||
          mac is! String) {
        return ApprovalDecision.denied(id, 'invalid answer from the desktop app');
      }
      Uint8List got;
      try {
        got = cr.fromBase64Url(mac);
      } on Object {
        return ApprovalDecision.denied(id, 'unauthenticated answer from the desktop app');
      }
      final want = cr.hmacSha256(
        key,
        approvalResponseMacInput(requestId, nonce, decision as String, secs, trustSeconds: trustSecs),
      );
      if (!cr.bytesEqual(got, want)) {
        return ApprovalDecision.denied(id, 'unauthenticated answer from the desktop app');
      }
      final ok = decision == 'approve';
      return ApprovalDecision(
        approved: ok,
        approver: id,
        grant: ok ? Duration(seconds: secs) : null, // zero: "Approve"
        trust: ok && trustSecs > 0 ? Duration(seconds: trustSecs) : null,
      );
    } on TimeoutException {
      return ApprovalDecision.noAnswer(id, 'no answer from the desktop app');
    } on Object {
      return ApprovalDecision.denied(id, 'desktop app error');
    } finally {
      ch.close();
    }
  }
}

// ---------------------------------------------------------------- native dialog

typedef ProcessRunner = Future<ProcessResult> Function(
  String executable,
  List<String> arguments, {
  Map<String, String>? environment,
});

Future<ProcessResult> _run(String exe, List<String> args, {Map<String, String>? environment}) =>
    Process.run(exe, args, environment: environment);

/// Runs a dialog process; when [cancel] fires the process is killed.
typedef CancellableProcessRunner = Future<ProcessResult> Function(
  String executable,
  List<String> arguments,
  ApprovalCancellation cancel,
);

Future<ProcessResult> _runKillable(String exe, List<String> args, ApprovalCancellation cancel) async {
  final proc = await Process.start(exe, args);
  unawaited(cancel.whenCancelled.then((_) => proc.kill()));
  final out = proc.stdout.transform(systemEncoding.decoder).join();
  final err = proc.stderr.transform(systemEncoding.decoder).join();
  final code = await proc.exitCode;
  return ProcessResult(proc.pid, code, await out, await err);
}

/// Shows a Yes/No dialog with [text] and returns the button id (see [windowsMessageBox]).
typedef WindowsDialog = Future<int> Function(String text, String caption, int timeoutMs);

Future<int> _isolateWindowsDialog(String text, String caption, int timeoutMs) =>
    // MessageBoxTimeoutW blocks its thread: keep the MCP server's isolate responsive
    Isolate.run(() => windowsMessageBox(text, caption, timeoutMs));

/// Starts the installed Liso desktop app hidden in the background on macOS (`open -g -j`), for
/// [DesktopIpcApprover.launchApp]. False when no app is installed or on other platforms.
Future<bool> launchLisoDesktopApp(Map<String, String> env) async {
  if (!Platform.isMacOS) return false;
  final home = env['HOME'];
  for (final app in [
    '/Applications/Liso.app',
    if (home != null && home.isNotEmpty) '$home/Applications/Liso.app',
  ]) {
    if (!Directory(app).existsSync()) continue;
    final r = await Process.run('/usr/bin/open', ['-g', '-j', app]);
    return r.exitCode == 0;
  }
  return false;
}

/// A native OS dialog (PLAN §9.3 step 2): macOS `osascript`, Linux `zenity` or `kdialog`,
/// Windows a `MessageBoxTimeoutW` box through FFI (no PowerShell). The message goes in as an
/// argument or a native string, never spliced into script text, so a crafted item title cannot
/// change the dialog's code. Every dialog defaults to Deny and gives up (denies) after
/// [timeoutSeconds]. Set `LISO_APPROVAL_NATIVE=0` to turn it off (headless machines, CI).
class NativeDialogApprover implements CancellableApprover {
  NativeDialogApprover({
    required this.env,
    ProcessRunner? run,
    CancellableProcessRunner? runDialog,
    WindowsDialog? windowsDialog,
    this.timeoutSeconds = 60,
    String? os,
  }) : _runner = run ?? _run,
       _dialog = runDialog ?? (run == null ? _runKillable : ((e, a, _) => run(e, a))),
       _windowsDialog = windowsDialog ?? _isolateWindowsDialog,
       _os = os ?? Platform.operatingSystem;

  final Map<String, String> env;
  final ProcessRunner _runner;
  final CancellableProcessRunner _dialog;
  final WindowsDialog _windowsDialog;
  final int timeoutSeconds;
  final String _os;

  @override
  String get id => 'native-dialog';

  /// The installed Liso app's icon for the macOS dialog (null: the caution icon).
  String? _macIcon() {
    final home = env['HOME'];
    for (final app in [
      '/Applications/Liso.app',
      if (home != null && home.isNotEmpty) '$home/Applications/Liso.app',
    ]) {
      final icon = '$app/Contents/Resources/AppIcon.icns';
      if (File(icon).existsSync()) return icon;
    }
    return null;
  }

  String? _linuxTool;

  @override
  Future<bool> isAvailable() async {
    if (env['LISO_APPROVAL_NATIVE'] == '0') return false;
    if (_os == 'macos') return File('/usr/bin/osascript').existsSync();
    if (_os == 'windows') return true;
    if (_os == 'linux') {
      if ((env['DISPLAY'] ?? '').isEmpty && (env['WAYLAND_DISPLAY'] ?? '').isEmpty) return false;
      for (final t in const ['zenity', 'kdialog']) {
        final r = await _runner('which', [t]);
        if (r.exitCode == 0) {
          _linuxTool = t;
          return true;
        }
      }
    }
    return false;
  }

  @override
  Future<ApprovalDecision> request(ApprovalRequest r) => requestCancellable(r, ApprovalCancellation());

  /// How long "Deny and pause" in the macOS alert pauses the agent.
  static const Duration pauseFor = Duration(hours: 1);

  /// The macOS alert: an `NSAlert` drawn by JavaScript for Automation (no install, no helper
  /// app). The headline, details and labels go in as one JSON argument, never as script text.
  /// Approve / Deny / Deny and pause, a menu for how long (once, 15 min for reads and edits,
  /// "Trust this agent" when the request offers it) and a countdown; Return does nothing and
  /// Escape denies. The script answers with ids, which are checked against what was offered.
  Future<ApprovalDecision> _macAlert(ApprovalRequest r, ApprovalCancellation cancel) async {
    final grantable = r.grantable;
    final maxTrust = r.maxTrust ?? Duration.zero;
    final choices = <(String, String)>[
      ('once', 'Just this once'),
      if (grantable) ('grant', 'For 15 minutes'),
      for (final h in const [1, 8, 24])
        if (maxTrust >= Duration(hours: h))
          ('trust:${h * 3600}', 'Trust this agent for $h hour${h == 1 ? '' : 's'}'),
    ];
    final config = jsonEncode({
      'title': r.headline,
      'body': r.details,
      'icon': _macIcon() ?? '',
      'critical': r.action == ApprovalAction.delete || r.action == ApprovalAction.exec || r.action == ApprovalAction.share,
      'buttons': ['Approve', 'Deny', 'Deny and pause for 1 hour'],
      'choices': [for (final c in choices) c.$2],
      'choice_ids': [for (final c in choices) c.$1],
      'seconds': timeoutSeconds,
      'countdown': 'Denies automatically in %s',
    });
    // The script stops itself at the deadline; this kill is the backstop.
    final inner = ApprovalCancellation();
    var timedOut = false;
    unawaited(cancel.whenCancelled.then((_) => inner.cancel()));
    final backstop = Timer(Duration(seconds: timeoutSeconds + 5), () {
      timedOut = true;
      inner.cancel();
    });
    final ProcessResult res;
    try {
      res = await _dialog('/usr/bin/osascript', ['-l', 'JavaScript', '-e', _macAlertScript, config], inner);
    } finally {
      backstop.cancel();
    }
    if (cancel.isCancelled) throw const ApproverUnavailable('cancelled');
    if (timedOut) return ApprovalDecision.noAnswer(id, 'no answer');
    if (res.exitCode != 0) throw const ApproverUnavailable('osascript failed');
    final out = '${res.stdout}'.trim();
    if (out == 'timeout') return ApprovalDecision.noAnswer(id, 'no answer');
    if (out == 'pause') {
      return const ApprovalDecision(approved: false, approver: 'native-dialog', pause: pauseFor, deviceName: 'this Mac');
    }
    if (!out.startsWith('approve:')) return ApprovalDecision.denied(id);
    final choice = out.substring('approve:'.length);
    if (!choices.any((c) => c.$1 == choice)) return ApprovalDecision.denied(id, 'unexpected answer');
    if (choice == 'grant') {
      return ApprovalDecision(approved: true, approver: id, grant: ApprovalRace.appGrantLimit);
    }
    if (choice.startsWith('trust:')) {
      return ApprovalDecision(
        approved: true,
        approver: id,
        grant: grantable ? Duration.zero : null,
        trust: Duration(seconds: int.parse(choice.substring('trust:'.length))),
        deviceName: 'this Mac',
      );
    }
    return ApprovalDecision(approved: true, approver: id, grant: grantable ? Duration.zero : null);
  }

  /// JXA for [_macAlert]. Prints `approve:<choice id>`, `deny`, `pause` or `timeout`.
  static const String _macAlertScript = r'''
ObjC.import('AppKit');
function run(argv) {
  var c = JSON.parse(argv[0]);
  var app = $.NSApplication.sharedApplication;
  app.setActivationPolicy($.NSApplicationActivationPolicyAccessory);
  var a = $.NSAlert.alloc.init;
  a.messageText = $(c.title);
  a.informativeText = $(c.body);
  if (c.icon) {
    var img = $.NSImage.alloc.initWithContentsOfFile($(c.icon));
    if (!img.isNil()) a.icon = img;
  }
  if (c.critical) a.alertStyle = $.NSAlertStyleCritical;
  var box = $.NSView.alloc.initWithFrame($.NSMakeRect(0, 0, 300, c.choices.length > 1 ? 54 : 20));
  var pop = null;
  if (c.choices.length > 1) {
    pop = $.NSPopUpButton.alloc.initWithFramePullsDown($.NSMakeRect(-2, 26, 304, 26), false);
    c.choices.forEach(function (t) { pop.addItemWithTitle($(t)); });
    box.addSubview(pop);
  }
  var left = $.NSTextField.labelWithString($(''));
  left.frame = $.NSMakeRect(0, 0, 300, 18);
  left.font = $.NSFont.systemFontOfSize(11);
  left.textColor = $.NSColor.secondaryLabelColor;
  box.addSubview(left);
  a.accessoryView = box;
  var buttons = [];
  c.buttons.forEach(function (t) { buttons.push(a.addButtonWithTitle($(t))); });
  buttons[0].keyEquivalent = $('');
  buttons[1].keyEquivalent = $('\u001b');
  a.window.level = $.NSFloatingWindowLevel;
  var end = Date.now() + c.seconds * 1000;
  function tick() {
    var s = Math.max(0, Math.ceil((end - Date.now()) / 1000));
    var text = Math.floor(s / 60) + ':' + ('0' + (s % 60)).slice(-2);
    left.stringValue = $(c.countdown.replace('%s', text));
    if (s <= 0) app.abortModal;
  }
  tick();
  if (!$.LisoAlertTicker) {
    ObjC.registerSubclass({
      name: 'LisoAlertTicker',
      methods: { 'tick:': { types: ['void', ['id']], implementation: function () { tick(); } } },
    });
  }
  var timer = $.NSTimer.timerWithTimeIntervalTargetSelectorUserInfoRepeats(1, $.LisoAlertTicker.alloc.init, 'tick:', $(), true);
  $.NSRunLoop.currentRunLoop.addTimerForMode(timer, $.NSModalPanelRunLoopMode);
  app.activateIgnoringOtherApps(true);
  var r = a.runModal;
  timer.invalidate;
  if (r === 1000) return 'approve:' + c.choice_ids[pop ? pop.indexOfSelectedItem : 0];
  if (r === 1002) return 'pause';
  if (r === 1001) return 'deny';
  return 'timeout';
}
''';

  /// Cancelling kills the `osascript`/`zenity`/`kdialog` child. A Windows message box cannot be
  /// closed from here; it times out on its own and its answer is ignored.
  @override
  Future<ApprovalDecision> requestCancellable(ApprovalRequest r, ApprovalCancellation cancel) async {
    final msg = r.message;
    ProcessResult res;
    if (_os == 'macos') return _macAlert(r, cancel);
    if (_os == 'windows') {
      final b = await _windowsDialog('$msg\n\n(Yes = approve, No = deny)', 'Liso', timeoutSeconds * 1000);
      if (b == messageBoxYes) return ApprovalDecision(approved: true, approver: id);
      if (b == messageBoxNo) return ApprovalDecision.denied(id);
      if (b == messageBoxTimedOut) return ApprovalDecision.noAnswer(id, 'no answer');
      throw const ApproverUnavailable('no Windows dialog could be shown');
    }
    final tool = _linuxTool ?? 'zenity';
    if (tool == 'zenity') {
      res = await _dialog('zenity', [
        '--question', '--no-markup', '--title=Liso', '--text=$msg',
        '--ok-label=Approve', '--cancel-label=Deny', '--default-cancel',
        '--timeout=$timeoutSeconds',
      ], cancel);
      if (cancel.isCancelled) throw const ApproverUnavailable('cancelled');
      if (res.exitCode == 0) return ApprovalDecision(approved: true, approver: id);
      if (res.exitCode == 5) return ApprovalDecision.noAnswer(id, 'no answer');
      if (res.exitCode == 1) return ApprovalDecision.denied(id);
      throw const ApproverUnavailable('zenity failed');
    }
    res = await _dialog('kdialog', ['--title', 'Liso', '--yes-label', 'Approve', '--no-label', 'Deny', '--yesno', msg], cancel);
    if (cancel.isCancelled) throw const ApproverUnavailable('cancelled');
    if (res.exitCode == 0) return ApprovalDecision(approved: true, approver: id);
    if (res.exitCode == 1) return ApprovalDecision.denied(id);
    throw const ApproverUnavailable('kdialog failed');
  }
}

// ---------------------------------------------------------------- MCP elicitation

/// Sends a server-to-client request and returns its `result`, or throws.
typedef ClientRequester = Future<Object?> Function(String method, Map<String, Object?> params, Duration timeout);

/// MCP elicitation (PLAN §9.3 step 3), only when the client advertised the `elicitation`
/// capability. The MCP client is expected to show the form to the user; it is the weakest
/// approver (a compromised or headless client could answer itself), so it comes last and is
/// off unless the profile opts in (`liso mcp profile add --elicitation`).
class ElicitationApprover implements Approver {
  ElicitationApprover({
    required this.clientSupportsElicitation,
    required this.send,
    this.timeout = const Duration(seconds: 120),
  });

  final bool Function() clientSupportsElicitation;
  final ClientRequester send;
  final Duration timeout;

  @override
  String get id => 'elicitation';

  @override
  Future<bool> isAvailable() async => clientSupportsElicitation();

  @override
  Future<ApprovalDecision> request(ApprovalRequest r) async {
    Object? res;
    try {
      res = await send('elicitation/create', {
        'mode': 'form',
        'message': 'Liso approval request\n\n${r.message}',
        'requestedSchema': {
          'type': 'object',
          'properties': {
            'approve': {
              'type': 'boolean',
              'title': 'Approve',
              'description': 'Approve this single request',
              'default': false,
            },
          },
          'required': ['approve'],
        },
      }, timeout);
    } on TimeoutException {
      return ApprovalDecision.denied(id, 'no answer');
    } on Object {
      return ApprovalDecision.denied(id, 'elicitation failed');
    }
    if (res is Map<String, Object?> && res['action'] == 'accept') {
      final c = res['content'];
      if (c is Map<String, Object?> && c['approve'] == true) {
        return ApprovalDecision(approved: true, approver: id);
      }
    }
    return ApprovalDecision.denied(id);
  }
}
