// SPDX-License-Identifier: AGPL-3.0-only
// Agent approvals from the account's other devices (plan 2026-12-04 §4.3, §4.4, §6.5; Phase 4
// onwards). A `liso mcp` on another machine posts an encrypted request; the server tells this
// device over the account socket (`approval_requested`) or with a content-free push
// (`{t: "aa", id}`). This controller fetches and decrypts the request (only while unlocked),
// feeds it to the shared approval queue (the sheet), and signs the answer through the SDK.
//
// Closing (§4.1 "Answered elsewhere", §6.5): `approval_closed` on the socket, or a silent
// `{t: "ac", id}` push (the plugin already removed the notification natively), removes the
// request here. Silent pushes may be throttled or dropped (iOS), so every catch-up (resume,
// reconnect, unlock) also reconciles against the server's pending list: notifications, waiting
// ids and queued prompts of requests that are no longer pending go away.
//
// Owner decisions: O3, no device approves until the user turns it on (Settings › Security ›
// Agent approvals, or the phone card after a CLI is linked); O5, web and extension approvers are
// off by default; O6, notifications only ever show generic text.
//
// Nothing secret is logged. The decrypted request goes only to the queue, which shows the same
// fields as a local request (titles and the agent's words, never values).
import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart'
    show AppLifecycleListener, AppLifecycleState, WidgetsBinding;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:liso_contracts/liso_contracts.dart' as c;
import 'package:liso_push/liso_push.dart';
import 'package:liso_sdk/liso_sdk.dart';

import '../../l10n/l10n.dart';
import '../../state/providers.dart';
import '../devices/devices_screen.dart' show platformLabel;
import 'agent_bridge.dart' show sanitizeAgentText;
import 'approval_queue.dart';
import 'live_activity.dart';

/// One device of the account, as the approvals UI needs it.
class ApprovalDevice {
  const ApprovalDevice({
    required this.id,
    required this.name,
    required this.platform,
    this.isThisDevice = false,
    this.revoked = false,
  });

  final String id;
  final String name;
  final c.DevicePlatform platform;
  final bool isThisDevice;
  final bool revoked;
}

/// What the controller needs from the SDK (`liso.approvals` and the device list). Tests
/// replace it with a fake.
abstract class RemoteApprovalsBackend {
  String get accountId;
  String get thisDeviceId;

  /// `approval_requested` and `approval_closed` from the account socket (also while locked
  /// when [keepSocketWhenLocked] is on).
  Stream<c.WsServerMessage> get events;

  /// Account socket status changes (a reconnect means events may have been missed).
  Stream<AccountSocketStatus> get socketStatus;

  /// Keep the account socket open while locked (desktop approvers, plan §6.5.3).
  set keepSocketWhenLocked(bool keep);

  /// Reconnects the account socket now if it is down (app resume).
  void reconnect();

  /// The pending requests, decrypted (unlocked only): catches up on requests made while the
  /// app was closed, locked or offline.
  Future<List<AgentApprovalIncoming>> pending();

  /// The pending request ids, without decrypting (works while locked when the socket is kept).
  Future<List<String>> pendingIds();

  Future<bool> serverSupportsAgentApprovals();

  /// From the local copy of the settings record; false while locked.
  bool get isThisDeviceApprover;
  List<ApproverDevice> approverDevices();
  Future<List<ApproverDevice>> approverDevicesFresh({bool force = false});
  Future<void> setThisDeviceApprover(bool enabled);
  Future<void> removeApprover(String deviceId);

  Future<void> registerPush({
    required c.PushProvider provider,
    String? token,
    String? endpoint,
    c.WebPushKeys? keys,
    c.PushEnvironment? env,
    String? liveActivityToken,
  });
  Future<void> unregisterPush();

  Future<AgentApprovalIncoming> fetchRequest(String approvalId);

  /// Throws [LisoApiException] with status 409 when another device answered first.
  Future<void> answer(
    String approvalId, {
    required c.AgentApprovalDecision decision,
    int grantSeconds = 0,
    int pauseSeconds = 0,
    int trustSeconds = 0,
  });

  /// The account's devices (network).
  Future<List<ApprovalDevice>> devices();
}

/// [RemoteApprovalsBackend] over the real SDK.
class SdkRemoteApprovalsBackend implements RemoteApprovalsBackend {
  SdkRemoteApprovalsBackend(this.liso);
  final Liso liso;

  AgentApprovalService get _a => liso.approvals;

  @override
  String get accountId => liso.accountId;
  @override
  String get thisDeviceId => liso.deviceId;
  @override
  Stream<c.WsServerMessage> get events => _a.events;
  @override
  Stream<AccountSocketStatus> get socketStatus => liso.accountSocketStatus;
  @override
  set keepSocketWhenLocked(bool keep) =>
      liso.keepAccountSocketWhenLocked = keep;
  @override
  void reconnect() => liso.reconnectAccountSocket();
  @override
  Future<List<AgentApprovalIncoming>> pending() => _a.pending();
  @override
  Future<List<String>> pendingIds() => _a.pendingIds();
  @override
  Future<bool> serverSupportsAgentApprovals() =>
      _a.serverSupportsAgentApprovals();
  @override
  bool get isThisDeviceApprover => liso.isUnlocked && _a.isThisDeviceApprover;
  @override
  List<ApproverDevice> approverDevices() =>
      liso.isUnlocked ? _a.approverDevices() : const [];
  @override
  Future<List<ApproverDevice>> approverDevicesFresh({bool force = false}) =>
      _a.approverDevicesFresh(force: force);
  @override
  Future<void> setThisDeviceApprover(bool enabled) =>
      _a.setThisDeviceApprover(enabled);
  @override
  Future<void> removeApprover(String deviceId) => _a.removeApprover(deviceId);
  @override
  Future<void> registerPush({
    required c.PushProvider provider,
    String? token,
    String? endpoint,
    c.WebPushKeys? keys,
    c.PushEnvironment? env,
    String? liveActivityToken,
  }) => _a.registerPush(
    provider: provider,
    token: token,
    endpoint: endpoint,
    keys: keys,
    env: env,
    liveActivityToken: liveActivityToken,
  );
  @override
  Future<void> unregisterPush() => _a.unregisterPush();
  @override
  Future<AgentApprovalIncoming> fetchRequest(String approvalId) =>
      _a.fetchRequest(approvalId);
  @override
  Future<void> answer(
    String approvalId, {
    required c.AgentApprovalDecision decision,
    int grantSeconds = 0,
    int pauseSeconds = 0,
    int trustSeconds = 0,
  }) => _a.answer(
    approvalId,
    decision: decision,
    grantSeconds: grantSeconds,
    pauseSeconds: pauseSeconds,
    trustSeconds: trustSeconds,
  );
  @override
  Future<List<ApprovalDevice>> devices() async => [
    for (final d in await liso.devices.list())
      if (d.verified && d.pqVerified) approvalDeviceOf(d),
  ];
}

/// [d] as the approval sheet names it. The name and platform come from the user's own label or
/// the encrypted device details, else the identity-signed enrollment statement; never from the
/// server-controlled top-level fields. Only call it for a device whose enrollment verified.
ApprovalDevice approvalDeviceOf(AccountDevice d) {
  final signed = d.info.statement;
  final n = signed.nameValue?.trim();
  return ApprovalDevice(
    id: d.info.deviceId.toLowerCase(),
    name:
        d.label ??
        d.details?.modelLabel ??
        (n == null || n.isEmpty ? signed.platform.wire : n),
    platform: signed.platform,
    isThisDevice: d.isThisDevice,
    revoked: d.revoked,
  );
}

/// The push plugin; tests override it with a fake.
final lisoPushProvider = Provider<LisoPush>((_) => LisoPush.instance);

/// The SDK backend while an account with a server is on this device (locked or not), else
/// null (no account, or a local-only vault).
final remoteApprovalsBackendProvider = Provider<RemoteApprovalsBackend?>((ref) {
  final hasAccount = ref.watch(
    lisoStateProvider.select(
      (s) => s == LisoState.locked || s == LisoState.unlocked,
    ),
  );
  final liso = ref.watch(lisoOrNullProvider);
  if (!hasAccount || liso == null || liso.isLocalOnly) return null;
  return SdkRemoteApprovalsBackend(liso);
});

/// Phones get the one-time "Approve agent requests on this phone?" card (plan O3).
bool get isPhonePlatform =>
    !kIsWeb &&
    (defaultTargetPlatform == TargetPlatform.iOS ||
        defaultTargetPlatform == TargetPlatform.android);

/// The web app and the extension approve only when the user turns it on under an "advanced"
/// note (plan O5).
bool get isWebApprover => kIsWeb;

/// Android draws the approval notification itself (push data messages and socket events), so
/// it can notify while backgrounded even without a push transport.
bool get drawsLocalNotifications =>
    !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

/// Desktop approvers keep the account socket open while locked (plan §6.5.3).
bool get isDesktopPlatform =>
    !kIsWeb &&
    (defaultTargetPlatform == TargetPlatform.macOS ||
        defaultTargetPlatform == TargetPlatform.windows ||
        defaultTargetPlatform == TargetPlatform.linux);

class RemoteApprovalsState {
  const RemoteApprovalsState({
    this.available = false,
    this.approver = false,
    this.waiting = const {},
    this.devices = const [],
    this.approvers = const [],
    this.pushSupported = false,
    this.pushProvider,
    this.permission,
    this.busy = false,
    this.liveDenies = 0,
  });

  /// A server account whose server relays approvals.
  final bool available;

  /// This device is in the approver set (cached while locked).
  final bool approver;

  /// Approval ids that arrived while locked (or before the first fetch); fetched after unlock.
  final Set<String> waiting;

  /// The account's devices (last fetch while unlocked), for labels and the O3 card.
  final List<ApprovalDevice> devices;

  /// The approver set (unlocked only).
  final List<ApproverDevice> approvers;

  /// The push plugin works here (APNs, FCM, UnifiedPush, Web Push).
  final bool pushSupported;

  /// The push transport this build carries (`fcm`, `unifiedpush`, ...), even when it can't
  /// be used here ([pushSupported] false).
  final String? pushProvider;

  /// Notification permission, where this device can show approval notifications.
  final PushPermission? permission;

  /// Turning approvals on or off is in progress.
  final bool busy;

  /// Denies sent from the iPhone Live Activity this session (the UI confirms each one).
  final int liveDenies;

  /// This device can show approval notifications (push, or Android's own local ones).
  bool get canNotify => pushSupported || drawsLocalNotifications;

  bool get notificationsBlocked =>
      canNotify && permission == PushPermission.denied;

  /// Approvals are on but notification permission was never asked (turned on by a build that
  /// couldn't ask, or before push was available).
  bool get notificationsUndecided =>
      canNotify && permission == PushPermission.notDetermined;

  /// An Android `foss` build without a UnifiedPush distributor: requests reach this device only
  /// while Liso runs. A distributor app (ntfy, ...) fixes it.
  bool get needsPushApp =>
      !pushSupported && pushProvider == PushProvider.unifiedPush;

  /// A command-line device (`liso mcp`) is linked to the account.
  bool get hasCli =>
      devices.any((d) => d.platform == c.DevicePlatform.cli && !d.revoked);

  RemoteApprovalsState copyWith({
    bool? available,
    bool? approver,
    Set<String>? waiting,
    List<ApprovalDevice>? devices,
    List<ApproverDevice>? approvers,
    bool? pushSupported,
    String? Function()? pushProvider,
    PushPermission? Function()? permission,
    bool? busy,
    int? liveDenies,
  }) => RemoteApprovalsState(
    available: available ?? this.available,
    approver: approver ?? this.approver,
    waiting: waiting ?? this.waiting,
    devices: devices ?? this.devices,
    approvers: approvers ?? this.approvers,
    pushSupported: pushSupported ?? this.pushSupported,
    pushProvider: pushProvider == null ? this.pushProvider : pushProvider(),
    permission: permission == null ? this.permission : permission(),
    busy: busy ?? this.busy,
    liveDenies: liveDenies ?? this.liveDenies,
  );
}

/// How turning approvals on went, for the settings UI.
enum ApproverEnableResult {
  /// On, with platform push.
  push,

  /// On over the live socket only (no push here, or no registration right now).
  socket,

  /// On over the live socket; the user blocked notifications.
  blocked,
}

/// Runs for the app's lifetime (the presenter keeps it alive).
final remoteApprovalsProvider =
    NotifierProvider<RemoteApprovalsController, RemoteApprovalsState>(
      RemoteApprovalsController.new,
    );

class RemoteApprovalsController extends Notifier<RemoteApprovalsState> {
  RemoteApprovalsBackend? _backend;
  LisoPush? _push;
  LiveActivityBridge? _la;

  /// iPhone Live Activity push-to-start token, sent with the APNs registration.
  String? _laToken;

  /// The Live Activity token the server has (sent with a registration this session).
  String? _laSent;
  PushRegistration? _lastReg;

  /// Deny taps from the Live Activity while locked: answered right after unlock.
  final Set<String> _pendingDenies = {};
  final List<StreamSubscription<Object?>> _subs = [];
  AppLifecycleListener? _lifecycle;
  bool _ready = false;
  bool _draining = false;
  bool _catchingUp = false;

  /// Queue id of remote request [approvalId].
  static String queueId(String approvalId) =>
      'remote:${approvalId.toLowerCase()}';

  AgentApprovalQueue get _queue =>
      ref.read(agentApprovalQueueProvider.notifier);
  bool get _unlocked => ref.read(lisoStateProvider) == LisoState.unlocked;

  @override
  RemoteApprovalsState build() {
    final backend = ref.watch(remoteApprovalsBackendProvider);
    final push = ref.watch(lisoPushProvider);
    final la = ref.watch(liveActivityProvider);
    _backend = backend;
    _push = push;
    _la = la;
    _ready = false;
    // Sign-out, another account, or a new engine: the backend that could answer the queued
    // remote prompts is gone, so they go too (with their notifications). Requests of a
    // signed-in account come back from the server after unlock (pending list).
    final queue = ref.read(agentApprovalQueueProvider.notifier);
    scheduleMicrotask(() => _dropRemotePrompts(queue, push));
    ref.onDispose(_dispose);
    if (backend == null) return const RemoteApprovalsState();

    _subs
      ..add(backend.events.listen(_onEvent, onError: (_) {}))
      ..add(
        push.messages.listen((m) => _onPush(m, tapped: false), onError: (_) {}),
      )
      ..add(
        push.opened.listen((m) => _onPush(m, tapped: true), onError: (_) {}),
      )
      ..add(push.registrationChanges.listen(_onRegistration, onError: (_) {}))
      ..add(la.events.listen(_onLiveActivity, onError: (_) {}))
      ..add(backend.socketStatus.listen(_onSocketStatus, onError: (_) {}));
    ref.listen<LisoState?>(lisoStateProvider, (prev, next) {
      if (next == LisoState.unlocked && prev != LisoState.unlocked) {
        unawaited(_onUnlocked());
      } else if (next == LisoState.locked && prev == LisoState.unlocked) {
        _onLocked();
      } else if (next != LisoState.locked && next != LisoState.unlocked) {
        // Signed out (or the account was removed): this provider rebuilds right after, so
        // drop everything now without touching its state.
        _onSignedOut(push);
      }
    });
    // The approver set lives in the settings record: follow syncs and local changes.
    ref.listen(vaultRevisionProvider, (_, _) => _refreshApproverSet());
    try {
      _lifecycle = AppLifecycleListener(onResume: _onResume);
    } on Object {
      // no binding (pure unit tests)
    }
    scheduleMicrotask(_init);
    final approver = ref
        .read(prefsProvider)
        .agentApproverFor(backend.accountId);
    _keepSocket(backend, approver);
    _approver = approver;
    return RemoteApprovalsState(approver: approver);
  }

  @override
  set state(RemoteApprovalsState value) {
    final b = _backend;
    if (b != null && value.approver != _approver) {
      _keepSocket(b, value.approver);
    }
    _approver = value.approver;
    _waitingIds = value.waiting;
    super.state = value;
  }

  /// Mirrors of the state for [_dispose] (which may not read it).
  Set<String> _waitingIds = const {};
  bool _approver = false;

  /// A desktop approver keeps the account socket open while locked, so requests reach it and
  /// the unlock screen says "An agent is waiting" (plan §6.5.3).
  static void _keepSocket(RemoteApprovalsBackend b, bool approver) {
    try {
      b.keepSocketWhenLocked = approver && isDesktopPlatform;
    } on Object {
      // no engine
    }
  }

  void _dispose() {
    for (final s in _subs) {
      unawaited(s.cancel());
    }
    _subs.clear();
    _lifecycle?.dispose();
    _lifecycle = null;
    final push = _push;
    for (final id in _waitingIds) {
      unawaited(push?.cancelLocal(id).catchError((Object _) {}));
    }
    _waitingIds = const {};
    // The next account (or engine) decides again; a signed-out engine keeps nothing open.
    final b = _backend;
    if (b != null) _keepSocket(b, false);
    _backend = null;
    _push = null;
    _la = null;
    _lastReg = null;
    _laSent = null;
    _pendingDenies.clear();
  }

  void _onSignedOut(LisoPush push) {
    _dropRemotePrompts(_queue, push);
    unawaited(_la?.endAll());
    _pendingDenies.clear();
    for (final id in _waitingIds) {
      unawaited(push.cancelLocal(id).catchError((Object _) {}));
    }
    _waitingIds = const {};
  }

  /// Drops every remote prompt and its notification (the account that sent them is gone).
  static void _dropRemotePrompts(AgentApprovalQueue queue, LisoPush push) {
    final List<String> dropped;
    try {
      dropped = queue.dropSource(ApprovalSource.remote);
    } on Object {
      return; // the queue went away too
    }
    for (final id in dropped) {
      final approvalId = id.substring('remote:'.length);
      unawaited(push.cancelLocal(approvalId).catchError((Object _) {}));
    }
  }

  void _onResume() {
    unawaited(_checkInitialMessage());
    final b = _backend;
    if (b == null) return;
    unawaited(_recheckNotifications(b));
    try {
      b.reconnect();
    } on Object {
      // no socket
    }
    unawaited(_catchUp());
  }

  AccountSocketStatus? _lastSocketStatus;

  void _onSocketStatus(AccountSocketStatus st) {
    final was = _lastSocketStatus;
    _lastSocketStatus = st;
    // A (re)connect may have missed `approval_requested` events: ask the server.
    if (st == AccountSocketStatus.connected &&
        was != AccountSocketStatus.connected) {
      unawaited(_catchUp());
    }
  }

  bool _current(RemoteApprovalsBackend b) =>
      ref.mounted && identical(_backend, b);

  Future<void> _init() async {
    final b = _backend;
    final push = _push;
    if (b == null || push == null) return;
    var supported = false;
    try {
      supported = await b.serverSupportsAgentApprovals();
    } on Object {
      supported =
          false; // offline or an old server: try again on the next unlock
    }
    var pushSupported = false;
    String? provider;
    PushPermission? permission;
    try {
      pushSupported = await push.isSupported();
    } on Object {
      pushSupported = false;
    }
    try {
      provider = await push.providerName();
    } on Object {
      provider = null;
    }
    if (pushSupported || drawsLocalNotifications) {
      try {
        permission = await push.permission();
      } on Object {
        permission = null;
      }
    }
    if (!_current(b)) return;
    state = state.copyWith(
      available: supported,
      pushSupported: pushSupported,
      pushProvider: () => provider,
      permission: () => permission,
    );
    _ready = true;
    await _startLiveActivity(b);
    if (!_current(b)) return;
    await _checkInitialMessage();
    if (_current(b) && _unlocked) {
      await _onUnlocked();
    } else if (_current(b)) {
      await _catchUp();
    }
  }

  /// Asks the server for pending requests (gap: requests made while this app was closed,
  /// locked or offline that no event or push announced). Unlocked: decrypted and queued.
  /// Locked: their ids wait behind the unlock banner.
  Future<void> _catchUp() async {
    final b = _backend;
    if (b == null || !_ready || !state.available || !state.approver) return;
    if (_catchingUp) return;
    _catchingUp = true;
    // Snapshot before asking the server: anything that arrives meanwhile is newer than the
    // answer and must not be reconciled away.
    final waitingBefore = {...state.waiting};
    try {
      final delivered = await _deliveredIds();
      if (!_current(b)) return;
      if (_unlocked) {
        final List<AgentApprovalIncoming> list;
        try {
          list = await b.pending();
        } on Object {
          return; // offline, or locked meanwhile
        }
        if (!_current(b)) return;
        _reconcile(
          b,
          {for (final inc in list) inc.approvalId.toLowerCase()},
          waitingBefore,
          delivered,
        );
        for (final inc in list) {
          if (!_current(b) || !_unlocked) return;
          final id = inc.approvalId.toLowerCase();
          if (state.waiting.contains(id)) {
            state = state.copyWith(waiting: {...state.waiting}..remove(id));
          }
          await _enqueue(b, id, inc);
        }
      } else {
        final List<String> ids;
        try {
          ids = await b.pendingIds();
        } on Object {
          return; // no session while locked
        }
        if (!_current(b) || _unlocked) return;
        _reconcile(
          b,
          {for (final id in ids) id.toLowerCase()},
          waitingBefore,
          delivered,
        );
        final fresh = {
          for (final id in ids)
            if (_queue.byId(queueId(id)) == null) id.toLowerCase(),
        };
        if (fresh.difference(state.waiting).isNotEmpty) {
          state = state.copyWith(waiting: {...state.waiting, ...fresh});
        }
      }
    } finally {
      _catchingUp = false;
    }
  }

  Future<Set<String>> _deliveredIds() async {
    final push = _push;
    if (push == null) return const {};
    try {
      return {
        for (final id in await push.deliveredApprovalIds()) id.toLowerCase(),
      };
    } on Object {
      return const {};
    }
  }

  /// Drops what belongs to requests that are no longer pending on the server: shown
  /// notifications ([delivered]), ids waiting for unlock ([waitingBefore]) and, while
  /// unlocked, queued prompts. Covers close pushes the OS throttled or never delivered.
  void _reconcile(
    RemoteApprovalsBackend b,
    Set<String> pending,
    Set<String> waitingBefore,
    Set<String> delivered,
  ) {
    for (final id in delivered.difference(pending)) {
      unawaited(_push?.cancelLocal(id).catchError((Object _) {}));
    }
    final gone = waitingBefore.difference(pending).intersection(state.waiting);
    if (gone.isNotEmpty) {
      state = state.copyWith(waiting: state.waiting.difference(gone));
      for (final id in gone) {
        if (!delivered.contains(id)) {
          unawaited(_push?.cancelLocal(id).catchError((Object _) {}));
        }
      }
    }
    if (!_unlocked) return;
    for (final p in [...ref.read(agentApprovalQueueProvider)]) {
      if (p.source != ApprovalSource.remote) continue;
      final id = p.id.substring('remote:'.length);
      if (!pending.contains(id)) unawaited(_settleClosed(b, id));
    }
  }

  /// A request closed without an `approval_closed` event (close push, or reconcile): ask the
  /// server how it ended and close the prompt with that outcome. Kept when still pending or
  /// when the server can't be reached (the answer then reports it, or the next catch-up).
  Future<void> _settleClosed(RemoteApprovalsBackend b, String id) async {
    c.ApprovalState closed;
    try {
      final inc = await b.fetchRequest(id);
      if (inc.state == c.ApprovalState.pending) return;
      closed = inc.state;
    } on LisoApiException catch (e) {
      if (e.status != 404) return;
      closed = c.ApprovalState.cancelled; // already dropped by the server
    } on Object {
      return;
    }
    if (!_current(b)) return;
    _closed(id, switch (closed) {
      c.ApprovalState.answered => null,
      c.ApprovalState.expired => c.AgentApprovalOutcome.expired,
      _ => c.AgentApprovalOutcome.cancelled,
    }, null);
  }

  // ------------------------------------------------------------------ incoming

  void _onEvent(c.WsServerMessage e) {
    switch (e) {
      case c.ApprovalRequestedEvent():
        // The server routes by push registration; the approver set (A5) decides.
        if (!state.approver || !state.available) return;
        _notifyInBackground(e.approvalId);
        _arrived(e.approvalId);
      case c.ApprovalClosedEvent():
        _closed(e.approvalId, e.outcome, e.approverDeviceId);
      default:
        break;
    }
  }

  void _onPush(PushMessage m, {required bool tapped}) {
    if (m.isApprovalClosed && !tapped) {
      _closedByPush(m.id);
      return;
    }
    if (!m.isAgentApproval) return;
    // Android draws the generic notification natively while backgrounded; redraw it in the
    // app's language when the engine runs but the app isn't in front.
    if (!tapped) _notifyInBackground(m.id);
    _arrived(m.id);
  }

  /// Android, app running but not in front: shows the generic approval notification (generic
  /// text only, O6). Covers socket events too, so a build without a working push transport
  /// still notifies while its process lives. Same id as a pushed one, so it replaces it.
  void _notifyInBackground(String approvalId) {
    if (!drawsLocalNotifications) return;
    final id = approvalId.toLowerCase();
    if (_queue.byId(queueId(id)) != null || state.waiting.contains(id)) return;
    final s = WidgetsBinding.instance.lifecycleState;
    if (s == null || s == AppLifecycleState.resumed) return;
    unawaited(
      _push
          ?.showLocal(
            id: id,
            title: t('app_name'),
            body: t('agent_approval_notif'),
            timeout: const Duration(seconds: c.LisoLimits.approvalSeconds),
          )
          .catchError((Object _) {}),
    );
  }

  Future<void> _checkInitialMessage() async {
    final push = _push;
    if (push == null || _backend == null) return;
    PushMessage? m;
    try {
      m = await push.initialMessage();
    } on Object {
      m = null;
    }
    if (!ref.mounted) return;
    if (m != null && m.isAgentApproval) _arrived(m.id);
  }

  /// A request id from the socket or a push: fetch it now when unlocked, else keep it for the
  /// unlock screen ("An agent is waiting. Unlock to review.").
  void _arrived(String approvalId) {
    final id = approvalId.toLowerCase();
    if (_queue.byId(queueId(id)) != null) return;
    if (state.waiting.contains(id)) return;
    state = state.copyWith(waiting: {...state.waiting, id});
    if (_ready && _unlocked) unawaited(_drain());
  }

  /// `{t: "ac", id}`: the request was answered on another device, cancelled or expired. The
  /// plugin already removed the notification; a queued prompt is settled with the server's
  /// outcome.
  void _closedByPush(String approvalId) {
    final id = approvalId.toLowerCase();
    if (state.waiting.contains(id)) {
      state = state.copyWith(waiting: {...state.waiting}..remove(id));
    }
    unawaited(_push?.cancelLocal(id).catchError((Object _) {}));
    unawaited(_la?.end(id));
    _pendingDenies.remove(id);
    final b = _backend;
    if (b != null && _queue.byId(queueId(id)) != null) {
      unawaited(_settleClosed(b, id));
    }
  }

  /// [outcome] null: answered on a device this one doesn't know the decision of.
  void _closed(
    String approvalId,
    c.AgentApprovalOutcome? outcome,
    String? approverDeviceId,
  ) {
    final id = approvalId.toLowerCase();
    if (state.waiting.contains(id)) {
      state = state.copyWith(waiting: {...state.waiting}..remove(id));
    }
    unawaited(_push?.cancelLocal(id).catchError((Object _) {}));
    unawaited(_la?.end(id));
    _pendingDenies.remove(id);
    final answered =
        outcome == null ||
        outcome == c.AgentApprovalOutcome.approved ||
        outcome == c.AgentApprovalOutcome.denied;
    _queue.remove(
      queueId(id),
      outcome: switch (outcome) {
        _ when answered => ApprovalOutcome.answeredElsewhere,
        c.AgentApprovalOutcome.expired => ApprovalOutcome.expired,
        _ => ApprovalOutcome.cancelled,
      },
      approver: answered ? _deviceLabel(approverDeviceId) : null,
    );
  }

  Future<void> _drain() async {
    if (_draining) return;
    _draining = true;
    try {
      while (ref.mounted &&
          _unlocked &&
          state.available &&
          state.waiting.isNotEmpty) {
        final b = _backend;
        if (b == null) return;
        final id = state.waiting.first;
        state = state.copyWith(waiting: {...state.waiting}..remove(id));
        await _fetchAndEnqueue(b, id);
      }
    } finally {
      _draining = false;
    }
  }

  Future<void> _fetchAndEnqueue(RemoteApprovalsBackend b, String id) async {
    if (_queue.byId(queueId(id)) != null) return;
    final AgentApprovalIncoming inc;
    try {
      inc = await b.fetchRequest(id);
    } on Object {
      // network error, or a request that does not open with this account's key: drop it (a
      // forged or broken request is never shown)
      return;
    }
    if (!_current(b)) return;
    await _enqueue(b, id, inc);
  }

  /// Queues the decrypted request [inc] (from a fetch or the pending list).
  Future<void> _enqueue(
    RemoteApprovalsBackend b,
    String id,
    AgentApprovalIncoming inc,
  ) async {
    if (_queue.byId(queueId(id)) != null) return;
    final r = inc.request;
    if (!inc.isPending || r == null) {
      unawaited(_push?.cancelLocal(id).catchError((Object _) {}));
      unawaited(_la?.end(id));
      return;
    }
    if (state.devices.every((d) => d.id != inc.requesterDeviceId)) {
      await _loadDevices(b);
      if (!_current(b)) return;
    }
    late final ApprovalPrompt prompt;
    prompt = ApprovalPrompt(
      id: queueId(id),
      source: ApprovalSource.remote,
      action: r.action.wire,
      tool: r.tool,
      profile: r.profile,
      clientName: r.client.nameValue,
      clientVersion: r.client.version,
      machine: _machineLabel(r.requester.hostname, inc.requesterDeviceId),
      itemTitle: r.item?.title,
      vault: r.item?.vault,
      folder: r.item?.folder,
      field: r.field,
      reason: r.reason,
      detail: r.detail,
      receivedAt: DateTime.fromMillisecondsSinceEpoch(inc.createdAt),
      expiresAt: DateTime.fromMillisecondsSinceEpoch(inc.expiresAt),
      grantable: r.grantable && r.maxGrantSeconds > 0,
      grantSeconds: r.maxGrantSeconds > 0
          ? (r.maxGrantSeconds < ApprovalPrompt.defaultGrantSeconds
                ? r.maxGrantSeconds
                : ApprovalPrompt.defaultGrantSeconds)
          : ApprovalPrompt.defaultGrantSeconds,
      answer: (decision, grant, pause) =>
          _answer(b, id, decision, grant, pause),
      maxTrustSeconds: r.maxTrustSeconds ?? 0,
      trust: (secs) =>
          _answer(b, id, ApprovalDecision.approve, 0, 0, trustSeconds: secs),
    );
    if (!_current(b) || !_unlocked) return;
    _queue.add(prompt);
  }

  /// Signs and sends the answer. A 409 (another device answered first) becomes
  /// [ApprovalAnsweredElsewhere]; any other failure is rethrown so the queue keeps the prompt
  /// for a retry. The notification goes only once the request is settled.
  Future<void> _answer(
    RemoteApprovalsBackend b,
    String id,
    ApprovalDecision decision,
    int grantSeconds,
    int pauseSeconds, {
    int trustSeconds = 0,
  }) async {
    try {
      await b.answer(
        id,
        decision: decision == ApprovalDecision.approve
            ? c.AgentApprovalDecision.approve
            : c.AgentApprovalDecision.deny,
        grantSeconds: grantSeconds,
        pauseSeconds: pauseSeconds,
        trustSeconds: trustSeconds,
      );
    } on LisoApiException catch (e) {
      if (e.status != 409) rethrow;
      unawaited(_push?.cancelLocal(id).catchError((Object _) {}));
      unawaited(_la?.end(id));
      throw const ApprovalAnsweredElsewhere();
    }
    unawaited(_push?.cancelLocal(id).catchError((Object _) {}));
    unawaited(_la?.end(id));
  }

  void _onLocked() {
    // Remote answers are signed with the device session, which only exists while unlocked:
    // park what is queued and offer it again after unlock.
    final parked = <String>{};
    for (final p in [...ref.read(agentApprovalQueueProvider)]) {
      if (p.source != ApprovalSource.remote) continue;
      parked.add(p.id.substring('remote:'.length));
      _queue.drop(p.id);
    }
    if (parked.isNotEmpty) {
      state = state.copyWith(waiting: {...state.waiting, ...parked});
    }
  }

  Future<void> _onUnlocked() async {
    final b = _backend;
    if (b == null || !_unlocked) return;
    if (!state.available) {
      try {
        final ok = await b.serverSupportsAgentApprovals();
        if (!_current(b)) return;
        if (ok) state = state.copyWith(available: true);
      } on Object {
        // still offline
      }
    }
    _refreshApproverSet();
    await _loadDevices(b);
    if (!_current(b)) return;
    if (state.approver && state.available) {
      await _syncLiveActivityToken(b);
      if (!_current(b)) return;
      await _sendPendingDenies(b);
      if (!_current(b)) return;
      await _drain();
      await _catchUp();
    } else if (state.waiting.isNotEmpty) {
      state = state.copyWith(waiting: const {});
    }
  }

  Future<void> _loadDevices(RemoteApprovalsBackend b) async {
    try {
      final list = await b.devices();
      if (_current(b)) state = state.copyWith(devices: list);
    } on Object {
      // offline: labels fall back to the hostname
    }
  }

  void _refreshApproverSet() {
    final b = _backend;
    if (!ref.mounted || b == null || !_unlocked) return;
    final approver = b.isThisDeviceApprover;
    ref.read(prefsProvider).setAgentApprover(b.accountId, approver);
    state = state.copyWith(approver: approver, approvers: b.approverDevices());
  }

  Future<void> _onRegistration(PushRegistration r) async {
    final b = _backend;
    if (b == null || !state.approver) return;
    try {
      await _sendRegistration(b, r);
    } on Object {
      // the next toggle or token refresh tries again
    }
  }

  Future<void> _sendRegistration(
    RemoteApprovalsBackend b,
    PushRegistration r,
  ) async {
    _lastReg = r;
    final apns = r.provider == 'apns';
    final la = apns ? _laToken : null;
    await b.registerPush(
      provider: c.PushProvider.fromJson(r.provider),
      token: r.token,
      endpoint: r.endpoint,
      keys: r.keys == null
          ? null
          : c.WebPushKeys(p256dh: r.keys!.p256dh, auth: r.keys!.auth),
      env: r.env == null ? null : c.PushEnvironment.fromJson(r.env!),
      liveActivityToken: la,
    );
    if (apns) _laSent = la;
  }

  // ------------------------------------------------------------------ live activity

  /// iPhone: picks up the push-to-start token and the taps that launched the app.
  Future<void> _startLiveActivity(RemoteApprovalsBackend b) async {
    final la = _la;
    if (la == null || !la.enabled) return;
    final token = await la.start();
    if (!_current(b)) return;
    if (token != null) _laToken = token;
    await _syncLiveActivityToken(b);
    for (final e in await la.takePending()) {
      if (!_current(b)) return;
      _onLiveActivity(e);
    }
  }

  void _onLiveActivity(LiveActivityEvent e) {
    final b = _backend;
    if (b == null) return;
    switch (e) {
      case LiveActivityToken(:final token):
        if (token == _laToken) return;
        _laToken = token;
        unawaited(_syncLiveActivityToken(b));
      case LiveActivityOpen(:final id):
        // Review: the sheet opens after unlock (Face ID), like a tapped notification.
        _arrived(id);
      case LiveActivityDeny(:final id):
        unawaited(_denyFromActivity(b, id));
    }
  }

  /// Sends the push-to-start token when the server doesn't have it yet. The push registration
  /// itself is sent only on changes (turning approvals on, a new device token), so a launch
  /// re-registers here once it has a token. Needs the device session: runs again after unlock.
  Future<void> _syncLiveActivityToken(RemoteApprovalsBackend b) async {
    final token = _laToken;
    if (token == null || token == _laSent || !state.approver || !_unlocked) {
      return;
    }
    final r = _lastReg;
    if (r == null) {
      if (state.permission?.allowed ?? false) await _registerPushIfPossible(b);
      return;
    }
    if (r.provider != 'apns') return;
    try {
      await _sendRegistration(b, r);
    } on Object {
      // the next unlock or token refresh tries again
    }
  }

  /// Deny on the Live Activity: it opens Liso (`liso://approval/<id>?deny=1`). Answers are
  /// signed with the device session, which exists only while unlocked, so the deny goes out
  /// right after the unlock that follows (and the request's sheet never shows).
  Future<void> _denyFromActivity(RemoteApprovalsBackend b, String id) async {
    if (state.waiting.contains(id)) {
      state = state.copyWith(waiting: {...state.waiting}..remove(id));
    }
    if (!_unlocked || !state.approver) {
      _pendingDenies.add(id);
      return;
    }
    await _sendDeny(b, id);
  }

  Future<void> _sendPendingDenies(RemoteApprovalsBackend b) async {
    final ids = [..._pendingDenies];
    _pendingDenies.clear();
    for (final id in ids) {
      if (!_current(b)) return;
      await _sendDeny(b, id);
    }
  }

  Future<void> _sendDeny(RemoteApprovalsBackend b, String id) async {
    try {
      await _answer(b, id, ApprovalDecision.deny, 0, 0);
      if (_current(b)) {
        _queue.remove(queueId(id), outcome: ApprovalOutcome.denied);
        state = state.copyWith(liveDenies: state.liveDenies + 1);
      }
    } on ApprovalAnsweredElsewhere {
      if (_current(b)) {
        _queue.remove(queueId(id), outcome: ApprovalOutcome.answeredElsewhere);
      }
    } on Object {
      // closed meanwhile (expired, cancelled) or offline: nothing left to deny, or the
      // request expires on its own
    }
  }

  // ------------------------------------------------------------------ settings

  /// Reloads the device list and the approver set (Settings opens).
  Future<void> refresh() async {
    final b = _backend;
    if (b == null || !_unlocked) return;
    try {
      await b.approverDevicesFresh();
    } on Object {
      // offline: the local copy
    }
    _refreshApproverSet();
    await _loadDevices(b);
    final push = _push;
    if (push != null && state.canNotify) {
      try {
        final p = await push.permission();
        if (_current(b)) state = state.copyWith(permission: () => p);
      } on Object {
        // keep the last known value
      }
    }
  }

  /// "Approve agent requests on this device" turned on: notification permission (where push
  /// works), the push registration (or `socket`), then this device joins the approver set.
  Future<ApproverEnableResult> enable() async {
    final b = _backend;
    final push = _push;
    if (b == null || push == null) {
      throw const LisoStateException('no account');
    }
    state = state.copyWith(busy: true);
    try {
      PushRegistration? reg;
      var blocked = false;
      var supported = false;
      try {
        supported = await push.isSupported();
      } on Object {
        supported = false;
      }
      PushPermission? permission;
      // Ask even without push on Android: socket events still draw a local notification.
      if (supported || drawsLocalNotifications) {
        try {
          permission = await push.requestPermission();
          blocked = permission == PushPermission.denied;
        } on Object {
          permission = null;
        }
      }
      if (supported && (permission?.allowed ?? false)) {
        try {
          reg = await push.register();
        } on Object {
          reg = null; // no provider right now: live socket only
        }
      }
      if (reg != null) {
        await _sendRegistration(b, reg);
      } else {
        await b.registerPush(provider: c.PushProvider.socket);
      }
      await b.setThisDeviceApprover(true);
      if (_current(b)) {
        ref.read(prefsProvider).setAgentApprover(b.accountId, true);
        state = state.copyWith(
          approver: true,
          approvers: b.approverDevices(),
          pushSupported: supported,
          permission: () => permission,
        );
      }
      return reg != null
          ? ApproverEnableResult.push
          : blocked
          ? ApproverEnableResult.blocked
          : ApproverEnableResult.socket;
    } finally {
      if (_current(b)) state = state.copyWith(busy: false);
    }
  }

  /// The "Turn on notifications" button: asks when never asked, else opens the system
  /// notification settings. When permission comes through and push works here, the device
  /// registers for push (it was on the live socket only). Returns false when nothing could be
  /// shown (no settings screen on this platform).
  Future<bool> turnOnNotifications() async {
    final b = _backend;
    final push = _push;
    if (b == null || push == null) return false;
    var p = state.permission;
    try {
      p = await push.permission();
    } on Object {
      // keep the last known value
    }
    if (p == PushPermission.notDetermined) {
      try {
        p = await push.requestPermission();
      } on Object {
        return false;
      }
      if (!_current(b)) return true;
      state = state.copyWith(permission: () => p);
      if (p.allowed) await _registerPushIfPossible(b);
      return true;
    }
    if (p != null && p.allowed) {
      if (_current(b)) state = state.copyWith(permission: () => p);
      await _registerPushIfPossible(b);
      return true;
    }
    try {
      return await push.openNotificationSettings();
    } on Object {
      return false;
    }
  }

  /// Back from the system settings (or any resume): pick up a permission change, and register
  /// for push when notifications were just allowed.
  Future<void> _recheckNotifications(RemoteApprovalsBackend b) async {
    final push = _push;
    if (push == null || !_ready) return;
    // A UnifiedPush distributor app installed since: push works now.
    if (!state.pushSupported && state.pushProvider != null) {
      var now = false;
      try {
        now = await push.isSupported();
      } on Object {
        now = false;
      }
      if (now && _current(b)) {
        state = state.copyWith(pushSupported: true);
        if (state.permission?.allowed ?? false) {
          await _registerPushIfPossible(b);
        }
      }
    }
    if (!_current(b) || !state.canNotify) return;
    final before = state.permission;
    PushPermission p;
    try {
      p = await push.permission();
    } on Object {
      return;
    }
    if (!_current(b) || p == before) return;
    state = state.copyWith(permission: () => p);
    if (p.allowed && !(before?.allowed ?? false)) {
      await _registerPushIfPossible(b);
    }
  }

  Future<void> _registerPushIfPossible(RemoteApprovalsBackend b) async {
    final push = _push;
    if (push == null || !state.approver || !state.pushSupported) return;
    try {
      final reg = await push.register();
      if (reg != null && _current(b)) await _sendRegistration(b, reg);
    } on Object {
      // stays on the live socket; the next toggle or token refresh tries again
    }
  }

  /// Turned off: the server forgets the push registration, the plugin drops it, and this
  /// device leaves the approver set.
  Future<void> disable() async {
    final b = _backend;
    final push = _push;
    if (b == null || push == null) {
      throw const LisoStateException('no account');
    }
    state = state.copyWith(busy: true);
    try {
      try {
        await b.unregisterPush();
      } on LisoApiException catch (e) {
        if (e.status != 404) rethrow; // nothing registered
      }
      try {
        await push.unregister();
      } on Object {
        // the token dies with the server registration anyway
      }
      await b.setThisDeviceApprover(false);
      if (_current(b)) {
        ref.read(prefsProvider).setAgentApprover(b.accountId, false);
        state = state.copyWith(approver: false, approvers: b.approverDevices());
      }
    } finally {
      if (_current(b)) state = state.copyWith(busy: false);
    }
  }

  /// Removes device [deviceId] from the approver set. For this device, the same as [disable].
  Future<void> removeApprover(String deviceId) async {
    final b = _backend;
    if (b == null) return;
    if (deviceId.toLowerCase() == b.thisDeviceId.toLowerCase()) {
      return disable();
    }
    await b.removeApprover(deviceId);
    _refreshApproverSet();
  }

  /// The phone card (O3) was dismissed for this account.
  void dismissPhonePrompt() {
    final b = _backend;
    if (b == null) return;
    ref.read(prefsProvider).dismissAgentApproverPrompt(b.accountId);
    state = state.copyWith(); // rebuild listeners
  }

  /// Whether the phone card (O3) shows now.
  bool get showPhonePrompt {
    final b = _backend;
    if (b == null || !isPhonePlatform) return false;
    final s = state;
    return s.available &&
        !s.approver &&
        s.hasCli &&
        !ref.read(prefsProvider).agentApproverPromptDismissedFor(b.accountId);
  }

  // ------------------------------------------------------------------ labels

  /// The device's name for the UI.
  String deviceName(String deviceId) => _deviceLabel(deviceId);

  String _deviceLabel(String? deviceId) {
    if (deviceId == null) return t('agent_approval_another_device');
    final id = deviceId.toLowerCase();
    for (final d in state.devices) {
      if (d.id == id) {
        return sanitizeAgentText(d.name, 64) ?? platformLabel(d.platform);
      }
    }
    return t('agent_approval_another_device');
  }

  /// `hostname (platform)`: the hostname from inside the encrypted request, the platform
  /// from the signed device list.
  String _machineLabel(String hostname, String requesterDeviceId) {
    final host = sanitizeAgentText(hostname, 64);
    final id = requesterDeviceId.toLowerCase();
    ApprovalDevice? dev;
    for (final d in state.devices) {
      if (d.id == id) dev = d;
    }
    final platform = dev == null ? null : platformLabel(dev.platform);
    if (host == null) {
      return platform ?? t('agent_approval_another_device');
    }
    return platform == null ? host : '$host ($platform)';
  }
}

/// The unlock screen's banner shows while a remote request waits for unlock.
final agentWaitingForUnlockProvider = Provider<bool>((ref) {
  final waiting = ref.watch(
    remoteApprovalsProvider.select(
      (s) => s.waiting.isNotEmpty && s.approver && s.available,
    ),
  );
  final locked = ref.watch(
    lisoStateProvider.select((s) => s == LisoState.locked),
  );
  return waiting && locked;
});
