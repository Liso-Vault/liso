// SPDX-License-Identifier: AGPL-3.0-only
// Agent approvals from the account's other devices (remote_approvals_controller.dart): socket
// events and push wake-ups feed the approval queue while unlocked, a 409 means another device
// answered, approval_closed removes the prompt, locked requests wait behind the unlock banner,
// the Settings › Security toggle registers and unregisters in order, the section hides when
// the server lacks approvals, and the phone card (O3) shows once.
import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:liso/app/router.dart';
import 'package:liso/core/recent_auth.dart';
import 'package:liso/features/agents/approval_queue.dart';
import 'package:liso/features/agents/live_activity.dart';
import 'package:liso/features/agents/remote_approvals_controller.dart';
import 'package:liso/l10n/l10n.dart';
import 'package:liso/state/providers.dart';
import 'package:liso/ui/adaptive_sheet.dart';
import 'package:liso_contracts/liso_contracts.dart' as wire;
import 'package:liso_push/liso_push.dart';
import 'package:liso_sdk/liso_sdk.dart';
import 'package:material_ui/material_ui.dart';

import 'helpers.dart';
import 'widget_helpers.dart';

const _me = '0190a000-0000-7000-8000-00000000aaaa';
const _cli = '0190a000-0000-7000-8000-00000000cccc';
const _mac = '0190a000-0000-7000-8000-00000000dddd';
const _approvalId = '0190a000-0000-7000-8000-000000000001';

class _FakeBackend implements RemoteApprovalsBackend {
  _FakeBackend({
    required this.log,
    this.supported = true,
    bool approver = true,
    this.withCli = true,
  }) : _approvers = [
         if (approver) const ApproverDevice(deviceId: _me, addedAt: 1),
       ];

  final List<String> log;
  final bool supported;
  final bool withCli;
  final events$ = StreamController<wire.WsServerMessage>.broadcast();
  final socketStatus$ = StreamController<AccountSocketStatus>.broadcast();
  List<ApproverDevice> _approvers;
  Object? answerError;
  final answers = <(wire.AgentApprovalDecision, int, int)>[];

  /// The `trust_seconds` of each answer, in order.
  final trustAnswers = <int>[];

  /// The `max_trust_seconds` the fake requests carry (null: none).
  int? maxTrustSeconds;

  /// What the server's pending list holds (ids).
  final pendingOnServer = <String>[];

  /// Requests that are closed on the server (fetchRequest answers this state, no plaintext).
  final closedOnServer = <String, wire.ApprovalState>{};

  /// The last value of [keepSocketWhenLocked].
  bool? keepSocket;

  @override
  String get accountId => 'acct-1';
  @override
  String get thisDeviceId => _me;
  @override
  Stream<wire.WsServerMessage> get events => events$.stream;
  @override
  Stream<AccountSocketStatus> get socketStatus => socketStatus$.stream;
  @override
  set keepSocketWhenLocked(bool keep) => keepSocket = keep;
  @override
  void reconnect() => log.add('reconnect');
  @override
  Future<List<AgentApprovalIncoming>> pending() async {
    log.add('pending');
    return [for (final id in pendingOnServer) _incoming(id)];
  }

  @override
  Future<List<String>> pendingIds() async {
    log.add('pendingIds');
    return [...pendingOnServer];
  }

  @override
  Future<bool> serverSupportsAgentApprovals() async => supported;
  @override
  bool get isThisDeviceApprover => _approvers.any((d) => d.deviceId == _me);
  @override
  List<ApproverDevice> approverDevices() => _approvers;
  @override
  Future<List<ApproverDevice>> approverDevicesFresh({
    bool force = false,
  }) async => _approvers;
  @override
  Future<void> setThisDeviceApprover(bool enabled) async {
    log.add('setApprover:$enabled');
    _approvers = [
      for (final d in _approvers)
        if (d.deviceId != _me) d,
      if (enabled) const ApproverDevice(deviceId: _me, addedAt: 2),
    ];
  }

  @override
  Future<void> removeApprover(String deviceId) async {
    log.add('removeApprover:$deviceId');
    _approvers = [
      for (final d in _approvers)
        if (d.deviceId != deviceId) d,
    ];
  }

  @override
  Future<void> registerPush({
    required wire.PushProvider provider,
    String? token,
    String? endpoint,
    wire.WebPushKeys? keys,
    wire.PushEnvironment? env,
    String? liveActivityToken,
  }) async => log.add(
    'registerPush:${provider.wire}'
    '${liveActivityToken == null ? '' : '+la:$liveActivityToken'}',
  );
  @override
  Future<void> unregisterPush() async => log.add('unregisterPush');

  @override
  Future<AgentApprovalIncoming> fetchRequest(String approvalId) async {
    log.add('fetch:$approvalId');
    final closed = closedOnServer[approvalId];
    if (closed != null) {
      final now = DateTime.now().millisecondsSinceEpoch;
      return AgentApprovalIncoming(
        approvalId: approvalId,
        state: closed,
        requesterDeviceId: _cli,
        createdAt: now,
        expiresAt: now,
      );
    }
    return _incoming(approvalId);
  }

  AgentApprovalIncoming _incoming(String approvalId) {
    final now = DateTime.now().millisecondsSinceEpoch;
    return AgentApprovalIncoming(
      approvalId: approvalId,
      state: wire.ApprovalState.pending,
      requesterDeviceId: _cli,
      createdAt: now,
      expiresAt: now + 120000,
      requestHash: Uint8List(32),
      request: wire.ApprovalRequestPlaintext(
        action: wire.AgentApprovalAction.read,
        tool: 'get_secret',
        profile: 'dev',
        client: const wire.AgentApprovalClient(
          nameValue: 'Claude Code',
          version: '1.0',
        ),
        item: const wire.AgentApprovalItem(
          id: 'item-1',
          title: 'GitHub',
          vaultId: 'v1',
          vault: 'Personal',
          folder: 'Development',
        ),
        field: 'password',
        reason: 'Push the release branch',
        requestedAt: now,
        expiresAt: now + 120000,
        nonceB64: 'AAAA',
        requester: const wire.AgentApprovalRequester(
          deviceId: _cli,
          hostname: 'mbp',
        ),
        grantable: true,
        maxGrantSeconds: 900,
        maxTrustSeconds: maxTrustSeconds,
      ),
    );
  }

  @override
  Future<void> answer(
    String approvalId, {
    required wire.AgentApprovalDecision decision,
    int grantSeconds = 0,
    int pauseSeconds = 0,
    int trustSeconds = 0,
  }) async {
    log.add('answer:$approvalId');
    answers.add((decision, grantSeconds, pauseSeconds));
    trustAnswers.add(trustSeconds);
    final e = answerError;
    if (e != null) throw e;
  }

  @override
  Future<List<ApprovalDevice>> devices() async => [
    const ApprovalDevice(
      id: _me,
      name: 'iPhone',
      platform: wire.DevicePlatform.ios,
      isThisDevice: true,
    ),
    const ApprovalDevice(
      id: _mac,
      name: 'MacBook Pro',
      platform: wire.DevicePlatform.macos,
    ),
    if (withCli)
      const ApprovalDevice(
        id: _cli,
        name: 'mbp',
        platform: wire.DevicePlatform.cli,
      ),
  ];
}

class _FakePush implements LisoPush {
  _FakePush({
    required this.log,
    this.supported = true,
    this.grant = PushPermission.granted,
  });

  final List<String> log;
  final bool supported;
  String? provider = PushProvider.apns;
  PushPermission grant;
  PushMessage? initial;

  /// Approval ids of the notifications "shown" right now.
  List<String> delivered = [];
  final messages$ = StreamController<PushMessage>.broadcast();
  final opened$ = StreamController<PushMessage>.broadcast();
  final registrations$ = StreamController<PushRegistration>.broadcast();

  @override
  Future<bool> isSupported() async => supported;
  @override
  Future<String?> providerName() async => provider;
  @override
  Future<bool> openNotificationSettings() async {
    log.add('openSettings');
    return true;
  }

  /// What the prompt answers (default: [grant] as it stands).
  PushPermission? answer;

  @override
  Future<PushPermission> requestPermission() async {
    log.add('requestPermission');
    if (answer != null) grant = answer!;
    return grant;
  }

  @override
  Future<PushPermission> permission() async => grant;
  @override
  Future<PushRegistration?> register() async {
    log.add('push.register');
    return const PushRegistration(
      provider: PushProvider.apns,
      token: 'abcd',
      env: 'sandbox',
    );
  }

  @override
  Future<void> unregister() async => log.add('push.unregister');
  @override
  Stream<PushRegistration> get registrationChanges => registrations$.stream;
  @override
  Stream<PushMessage> get messages => messages$.stream;
  @override
  Stream<PushMessage> get opened => opened$.stream;
  @override
  Future<PushMessage?> initialMessage() async {
    final m = initial;
    initial = null;
    return m;
  }

  @override
  Future<void> showLocal({
    required String id,
    required String title,
    required String body,
    String type = PushMessage.agentApproval,
    Duration? timeout,
  }) async => log.add('showLocal:$id');
  @override
  Future<void> cancelLocal(String id) async => log.add('cancelLocal:$id');
  @override
  Future<List<String>> deliveredApprovalIds() async => [...delivered];
}

/// The iPhone Live Activity channel.
class _FakeLiveActivity implements LiveActivityBridge {
  _FakeLiveActivity({required this.log, this.token});

  final List<String> log;
  String? token;
  List<LiveActivityEvent> pending = [];
  final events$ = StreamController<LiveActivityEvent>.broadcast();

  @override
  bool get enabled => true;
  @override
  Stream<LiveActivityEvent> get events => events$.stream;
  @override
  Future<String?> start() async => token;
  @override
  Future<List<LiveActivityEvent>> takePending() async {
    final out = pending;
    pending = [];
    return out;
  }

  @override
  Future<void> end(String id) async => log.add('la.end:$id');
  @override
  Future<void> endAll() async => log.add('la.endAll');
}

/// The app with an account (local store, unlocked unless [locked]) and the fakes in place.
Future<ProviderContainer> _pump(
  WidgetTester tester, {
  required _FakeBackend backend,
  required _FakePush push,
  bool locked = false,
  _FakeLiveActivity? la,
}) async {
  final store = MemoryLocalStore();
  final keys = InMemorySecureKeyStore();
  await tester.runAsync(() async {
    final l = await openTestLiso(store: store, keyStore: keys);
    await l.createAccount(password: testPassword);
    await l.close();
  });
  final prefs = await testPrefs({'auto_lock_seconds': 0});
  final overrides = <Override>[
    ...testOverrides(prefs: prefs, store: store, keyStore: keys),
    remoteApprovalsBackendProvider.overrideWith((ref) {
      final has = ref.watch(
        lisoStateProvider.select(
          (s) => s == LisoState.locked || s == LisoState.unlocked,
        ),
      );
      return has ? backend : null;
    }),
    lisoPushProvider.overrideWithValue(push),
    if (la != null) liveActivityProvider.overrideWithValue(la),
  ];
  final container = await pumpLisoApp(tester, overrides);
  if (!locked) await _unlock(tester, container);
  return container;
}

Future<void> _unlock(WidgetTester tester, ProviderContainer c) async {
  await enterKey(tester, 'unlock.password', testPassword);
  await tapKey(tester, 'unlock.submit');
  await settle(tester, rounds: 15);
  expect(c.read(lisoStateProvider), LisoState.unlocked);
  // The unlock would let the next read/write approval skip its prompt (< 10 s,
  // lib/core/recent_auth.dart); these tests check the prompt itself.
  c.read(recentAuthProvider).clear();
}

Future<void> _lock(WidgetTester tester, ProviderContainer c) async {
  await tester.runAsync(() => c.read(lisoProvider).requireValue.lock());
  await settle(tester, rounds: 15);
  expect(c.read(lisoStateProvider), LisoState.locked);
}

final _sheet = find.byKey(const Key('agent_approval.sheet'));
final _queueId = 'remote:$_approvalId';

Future<void> _confirmPassword(WidgetTester tester) async {
  final field = find.descendant(
    of: find.byType(AdaptiveDialogSurface),
    matching: find.byType(TextField),
  );
  expect(field, findsOneWidget, reason: 'the password re-authentication');
  await tester.enterText(field, testPassword);
  await tester.pump();
  await tester.tap(find.text(t('confirm')));
  await settle(tester, rounds: 15);
}

/// Settings › Security, scrolled to the agent approvals toggle.
Future<Finder> _openToggle(WidgetTester tester, ProviderContainer c) async {
  c.read(routerProvider).go('/settings/security');
  await settle(tester);
  final toggle = find.byKey(const Key('agent_approvals.toggle'));
  await tester.scrollUntilVisible(
    toggle,
    200,
    scrollable: find.byType(Scrollable).last,
  );
  await tester.pump();
  return toggle;
}

/// Settings › Security on a screen tall enough to build every row.
Future<void> _openSecurityTall(WidgetTester tester, ProviderContainer c) async {
  await tester.binding.setSurfaceSize(const Size(420, 6000));
  c.read(routerProvider).go('/settings/security');
  await settle(tester);
  expect(find.byKey(const Key('security.post_quantum')), findsOneWidget);
}

void main() {
  group('iPhone Live Activity', () {
    testWidgets('the push-to-start token goes with the APNs registration', (
      tester,
    ) async {
      final log = <String>[];
      final backend = _FakeBackend(log: log, approver: false);
      final push = _FakePush(log: log);
      final la = _FakeLiveActivity(log: log, token: 'aa11');
      final c = await _pump(tester, backend: backend, push: push, la: la);
      final toggle = await _openToggle(tester, c);
      log.clear();
      await tester.tap(toggle);
      await settle(tester);
      expect(log, contains('registerPush:apns+la:aa11'));

      log.clear();
      la.events$.add(const LiveActivityToken('bb22'));
      await settle(tester);
      expect(log, ['registerPush:apns+la:bb22']);
    });

    testWidgets('an approver sends its Live Activity token after unlock', (
      tester,
    ) async {
      final log = <String>[];
      final backend = _FakeBackend(log: log);
      final push = _FakePush(log: log);
      final la = _FakeLiveActivity(log: log, token: 'cc33');
      await _pump(tester, backend: backend, push: push, la: la);
      expect(log.where((l) => l == 'registerPush:apns+la:cc33'), hasLength(1));

      // Already sent: a new token is sent again, the same one is not.
      log.clear();
      la.events$.add(const LiveActivityToken('cc33'));
      la.events$.add(const LiveActivityToken('dd44'));
      await settle(tester);
      expect(log.where((l) => l.startsWith('registerPush')), [
        'registerPush:apns+la:dd44',
      ]);
    });

    testWidgets('Deny while unlocked answers deny and closes the activity', (
      tester,
    ) async {
      final log = <String>[];
      final backend = _FakeBackend(log: log);
      final push = _FakePush(log: log);
      final la = _FakeLiveActivity(log: log);
      final c = await _pump(tester, backend: backend, push: push, la: la);
      push.messages$.add(const PushMessage(type: 'aa', id: _approvalId));
      await settle(tester);
      expect(_sheet, findsOneWidget);

      la.events$.add(const LiveActivityDeny(_approvalId));
      await settle(tester);
      expect(backend.answers, [(wire.AgentApprovalDecision.deny, 0, 0)]);
      expect(log, contains('la.end:$_approvalId'));
      expect(c.read(agentApprovalQueueProvider), isEmpty);
      expect(_sheet, findsNothing);
      expect(
        c.read(agentApprovalActivityProvider).first.outcome,
        ApprovalOutcome.denied,
      );
    });

    testWidgets(
      'Deny opens Liso: sent after the unlock, no prompt, confirmed',
      (tester) async {
        final log = <String>[];
        final backend = _FakeBackend(log: log);
        final push = _FakePush(log: log);
        final la = _FakeLiveActivity(log: log);
        final c = await _pump(tester, backend: backend, push: push, la: la);
        await _lock(tester, c);
        push.messages$.add(const PushMessage(type: 'aa', id: _approvalId));
        await settle(tester);
        la.events$.add(const LiveActivityDeny(_approvalId));
        await settle(tester);
        expect(backend.answers, isEmpty);
        expect(
          find.byKey(const Key('agent_approvals.unlock_banner')),
          findsNothing,
        );

        backend.closedOnServer[_approvalId] = wire.ApprovalState.answered;
        await _unlock(tester, c);
        expect(backend.answers, [(wire.AgentApprovalDecision.deny, 0, 0)]);
        expect(_sheet, findsNothing);
        expect(find.text(t('agent_approvals_outcome_denied')), findsOneWidget);
      },
    );

    testWidgets('Review opens the request (a tap that launched the app)', (
      tester,
    ) async {
      final log = <String>[];
      final backend = _FakeBackend(log: log);
      final push = _FakePush(log: log);
      final la = _FakeLiveActivity(log: log)
        ..pending = [const LiveActivityOpen(_approvalId)];
      final c = await _pump(tester, backend: backend, push: push, la: la);
      expect(log, contains('fetch:$_approvalId'));
      expect(
        c.read(agentApprovalQueueProvider.notifier).byId(_queueId),
        isNotNull,
      );
      expect(_sheet, findsOneWidget);
    });

    testWidgets('a close push closes the activity', (tester) async {
      final log = <String>[];
      final backend = _FakeBackend(log: log);
      final push = _FakePush(log: log);
      final la = _FakeLiveActivity(log: log);
      await _pump(tester, backend: backend, push: push, la: la);
      push.messages$.add(const PushMessage(type: 'ac', id: _approvalId));
      await settle(tester);
      expect(log, contains('la.end:$_approvalId'));
    });
  });

  testWidgets('approval_requested → prompt queued → approve sends the answer', (
    tester,
  ) async {
    final log = <String>[];
    final backend = _FakeBackend(log: log);
    final push = _FakePush(log: log);
    final c = await _pump(tester, backend: backend, push: push);
    expect(c.read(remoteApprovalsProvider).available, isTrue);
    expect(c.read(remoteApprovalsProvider).approver, isTrue);

    backend.events$.add(
      const wire.ApprovalRequestedEvent(
        approvalId: _approvalId,
        expiresAt: 0,
        requesterDeviceId: _cli,
      ),
    );
    await settle(tester);
    final p = c.read(agentApprovalQueueProvider.notifier).byId(_queueId);
    expect(p, isNotNull);
    expect(p!.source, ApprovalSource.remote);
    expect(p.machine, 'mbp (Command line)');
    expect(p.itemTitle, 'GitHub');
    expect(p.grantable, isTrue);
    expect(_sheet, findsOneWidget);
    expect(find.textContaining('mbp (Command line)'), findsOneWidget);

    await tester.tap(find.byKey(const Key('agent_approval.approve_for')));
    await settle(tester);
    await _confirmPassword(tester);
    expect(backend.answers, [(wire.AgentApprovalDecision.approve, 900, 0)]);
    expect(log, contains('cancelLocal:$_approvalId'));
    expect(_sheet, findsNothing);
    expect(
      c.read(agentApprovalActivityProvider).first.outcome,
      ApprovalOutcome.approvedForAWhile,
    );
  });

  testWidgets('trusting the agent sends trust_seconds and no grant', (
    tester,
  ) async {
    final log = <String>[];
    final backend = _FakeBackend(log: log)..maxTrustSeconds = 28800;
    final push = _FakePush(log: log);
    final c = await _pump(tester, backend: backend, push: push);
    push.messages$.add(const PushMessage(type: 'aa', id: _approvalId));
    await settle(tester);
    final q = c.read(agentApprovalQueueProvider.notifier);
    final p = q.byId(_queueId)!;
    expect(p.canTrust, isTrue);
    expect(p.trustChoices, [3600, 28800]);
    final done = await q.answer(
      _queueId,
      ApprovalDecision.approve,
      trustSeconds: 86400,
    );
    await settle(tester);
    expect(done, ApprovalAnswerResult.sent);
    expect(backend.answers, [(wire.AgentApprovalDecision.approve, 0, 0)]);
    expect(backend.trustAnswers, [28800]);
    expect(
      c.read(agentApprovalActivityProvider).first.outcome,
      ApprovalOutcome.trusted,
    );
  });

  testWidgets('a request without max_trust_seconds offers no trust', (
    tester,
  ) async {
    final log = <String>[];
    final backend = _FakeBackend(log: log);
    final push = _FakePush(log: log);
    final c = await _pump(tester, backend: backend, push: push);
    push.messages$.add(const PushMessage(type: 'aa', id: _approvalId));
    await settle(tester);
    final p = c.read(agentApprovalQueueProvider.notifier).byId(_queueId)!;
    expect(p.canTrust, isFalse);
    expect(find.byKey(const Key('agent_approval.trust')), findsNothing);
  });

  testWidgets('deny with pause, and a 409 means answered elsewhere', (
    tester,
  ) async {
    final log = <String>[];
    final backend = _FakeBackend(log: log)
      ..answerError = const LisoApiException(
        status: 409,
        code: null,
        wireCode: 'conflict',
        message: 'already answered',
      );
    final push = _FakePush(log: log);
    final c = await _pump(tester, backend: backend, push: push);
    push.messages$.add(const PushMessage(type: 'aa', id: _approvalId));
    await settle(tester);
    expect(_sheet, findsOneWidget);
    final done = await c
        .read(agentApprovalQueueProvider.notifier)
        .answer(_queueId, ApprovalDecision.deny, pause: true);
    await settle(tester);
    expect(done, ApprovalAnswerResult.gone);
    expect(backend.answers, [(wire.AgentApprovalDecision.deny, 0, 3600)]);
    expect(
      c.read(agentApprovalActivityProvider).first.outcome,
      ApprovalOutcome.answeredElsewhere,
    );
    expect(_sheet, findsNothing);
  });

  testWidgets('approval_closed removes the prompt as answered elsewhere', (
    tester,
  ) async {
    final log = <String>[];
    final backend = _FakeBackend(log: log);
    final push = _FakePush(log: log);
    final c = await _pump(tester, backend: backend, push: push);
    backend.events$.add(
      const wire.ApprovalRequestedEvent(
        approvalId: _approvalId,
        expiresAt: 0,
        requesterDeviceId: _cli,
      ),
    );
    await settle(tester);
    expect(_sheet, findsOneWidget);
    backend.events$.add(
      const wire.ApprovalClosedEvent(
        approvalId: _approvalId,
        outcome: wire.AgentApprovalOutcome.approved,
        approverDeviceId: _mac,
      ),
    );
    await settle(tester);
    expect(c.read(agentApprovalQueueProvider), isEmpty);
    expect(_sheet, findsNothing);
    final a = c.read(agentApprovalActivityProvider).first;
    expect(a.outcome, ApprovalOutcome.answeredElsewhere);
    expect(a.approver, 'MacBook Pro');
    expect(log, contains('cancelLocal:$_approvalId'));
    expect(find.text('Answered on MacBook Pro'), findsOneWidget);
    expect(backend.answers, isEmpty);
  });

  testWidgets('a close push removes the prompt with the server outcome', (
    tester,
  ) async {
    final log = <String>[];
    final backend = _FakeBackend(log: log);
    final push = _FakePush(log: log);
    final c = await _pump(tester, backend: backend, push: push);
    push.messages$.add(const PushMessage(type: 'aa', id: _approvalId));
    await settle(tester);
    expect(_sheet, findsOneWidget);

    backend.closedOnServer[_approvalId] = wire.ApprovalState.answered;
    push.messages$.add(const PushMessage(type: 'ac', id: _approvalId));
    await settle(tester);
    expect(c.read(agentApprovalQueueProvider), isEmpty);
    expect(_sheet, findsNothing);
    expect(
      c.read(agentApprovalActivityProvider).first.outcome,
      ApprovalOutcome.answeredElsewhere,
    );
    expect(log, contains('cancelLocal:$_approvalId'));
    expect(backend.answers, isEmpty);
  });

  testWidgets('a close push for a request still pending keeps the prompt', (
    tester,
  ) async {
    final log = <String>[];
    final backend = _FakeBackend(log: log);
    final push = _FakePush(log: log);
    final c = await _pump(tester, backend: backend, push: push);
    push.messages$.add(const PushMessage(type: 'aa', id: _approvalId));
    await settle(tester);
    push.messages$.add(const PushMessage(type: 'ac', id: _approvalId));
    await settle(tester);
    expect(
      c.read(agentApprovalQueueProvider.notifier).byId(_queueId),
      isNotNull,
    );
  });

  testWidgets('locked: a close push clears the unlock banner', (tester) async {
    final log = <String>[];
    final backend = _FakeBackend(log: log);
    final push = _FakePush(log: log);
    final c = await _pump(tester, backend: backend, push: push);
    await _lock(tester, c);
    final banner = find.byKey(const Key('agent_approvals.unlock_banner'));
    push.opened$.add(const PushMessage(type: 'aa', id: _approvalId));
    await settle(tester);
    expect(banner, findsOneWidget);
    push.messages$.add(const PushMessage(type: 'ac', id: _approvalId));
    await settle(tester);
    expect(banner, findsNothing);
    expect(c.read(remoteApprovalsProvider).waiting, isEmpty);
    expect(log.where((l) => l.startsWith('fetch:')), isEmpty);
  });

  testWidgets(
    'catch-up removes notifications and prompts of requests no longer pending',
    (tester) async {
      const stale = '0190a000-0000-7000-8000-000000000009';
      const other = '0190a000-0000-7000-8000-000000000002';
      final log = <String>[];
      final backend = _FakeBackend(log: log);
      final push = _FakePush(log: log);
      final c = await _pump(tester, backend: backend, push: push);
      // Two prompts queued from the socket; then one expires while no event reaches us.
      for (final id in [_approvalId, other]) {
        backend.events$.add(
          wire.ApprovalRequestedEvent(
            approvalId: id,
            expiresAt: 0,
            requesterDeviceId: _cli,
          ),
        );
      }
      await settle(tester);
      expect(c.read(agentApprovalQueueProvider), hasLength(2));
      backend.pendingOnServer.add(other);
      backend.closedOnServer[_approvalId] = wire.ApprovalState.expired;
      push.delivered = [stale, other, _approvalId];
      log.clear();

      backend.socketStatus$.add(AccountSocketStatus.connected);
      await settle(tester);
      expect(log, contains('cancelLocal:$stale'));
      expect(log, contains('cancelLocal:$_approvalId'));
      expect(log, isNot(contains('cancelLocal:$other')));
      expect(
        c.read(agentApprovalQueueProvider.notifier).byId(_queueId),
        isNull,
      );
      expect(
        c.read(agentApprovalQueueProvider.notifier).byId('remote:$other'),
        isNotNull,
      );
      expect(
        c.read(agentApprovalActivityProvider).first.outcome,
        ApprovalOutcome.expired,
      );
    },
  );

  testWidgets('locked catch-up drops waiting ids the server no longer has', (
    tester,
  ) async {
    final log = <String>[];
    final backend = _FakeBackend(log: log);
    final push = _FakePush(log: log);
    final c = await _pump(tester, backend: backend, push: push);
    await _lock(tester, c);
    push.opened$.add(const PushMessage(type: 'aa', id: _approvalId));
    await settle(tester);
    final banner = find.byKey(const Key('agent_approvals.unlock_banner'));
    expect(banner, findsOneWidget);

    backend.socketStatus$.add(AccountSocketStatus.connected);
    await settle(tester);
    expect(log, contains('pendingIds'));
    expect(c.read(remoteApprovalsProvider).waiting, isEmpty);
    expect(log, contains('cancelLocal:$_approvalId'));
    expect(banner, findsNothing);
  });

  testWidgets('locked: banner on the unlock screen, queued after unlock', (
    tester,
  ) async {
    final log = <String>[];
    final backend = _FakeBackend(log: log);
    final push = _FakePush(log: log);
    final c = await _pump(tester, backend: backend, push: push);
    // learns it is an approver while unlocked, then locks
    await _lock(tester, c);
    final banner = find.byKey(const Key('agent_approvals.unlock_banner'));
    expect(banner, findsNothing);

    push.opened$.add(const PushMessage(type: 'aa', id: _approvalId));
    await settle(tester);
    expect(banner, findsOneWidget);
    expect(find.text('An agent is waiting. Unlock to review.'), findsOneWidget);
    expect(log.where((l) => l.startsWith('fetch:')), isEmpty);
    expect(c.read(agentApprovalQueueProvider), isEmpty);

    await _unlock(tester, c);
    expect(log, contains('fetch:$_approvalId'));
    expect(
      c.read(agentApprovalQueueProvider.notifier).byId(_queueId),
      isNotNull,
    );
    expect(_sheet, findsOneWidget);
    expect(banner, findsNothing);
  });

  testWidgets(
    'a queued remote prompt goes back to waiting when the vault locks',
    (tester) async {
      final log = <String>[];
      final backend = _FakeBackend(log: log);
      final push = _FakePush(log: log)
        ..initial = const PushMessage(type: 'aa', id: _approvalId);
      final c = await _pump(tester, backend: backend, push: push);
      // the launch notification is picked up on startup
      expect(
        c.read(agentApprovalQueueProvider.notifier).byId(_queueId),
        isNotNull,
      );
      await _lock(tester, c);
      expect(c.read(agentApprovalQueueProvider), isEmpty);
      expect(c.read(agentApprovalActivityProvider), isEmpty);
      expect(
        find.byKey(const Key('agent_approvals.unlock_banner')),
        findsOneWidget,
      );
      await _unlock(tester, c);
      expect(
        c.read(agentApprovalQueueProvider.notifier).byId(_queueId),
        isNotNull,
      );
    },
  );

  testWidgets('settings toggle: on registers push then joins; off reverses', (
    tester,
  ) async {
    final log = <String>[];
    final backend = _FakeBackend(log: log, approver: false);
    final push = _FakePush(log: log);
    final c = await _pump(tester, backend: backend, push: push);
    final toggle = await _openToggle(tester, c);
    expect(tester.widget<SwitchListTile>(toggle).value, isFalse);

    log.clear();
    await tester.tap(toggle);
    await settle(tester);
    expect(log, [
      'requestPermission',
      'push.register',
      'registerPush:apns',
      'setApprover:true',
    ]);
    expect(c.read(remoteApprovalsProvider).approver, isTrue);
    expect(tester.widget<SwitchListTile>(toggle).value, isTrue);
    expect(
      find.byKey(const Key('agent_approvals.device.$_me')),
      findsOneWidget,
    );

    log.clear();
    await tester.ensureVisible(toggle);
    await tester.tap(toggle);
    await settle(tester);
    expect(log, ['unregisterPush', 'push.unregister', 'setApprover:false']);
    expect(c.read(remoteApprovalsProvider).approver, isFalse);
  });

  testWidgets(
    'settings toggle: no push support registers the socket provider',
    (tester) async {
      final log = <String>[];
      final backend = _FakeBackend(log: log, approver: false);
      final push = _FakePush(log: log, supported: false);
      final c = await _pump(tester, backend: backend, push: push);
      log.clear();
      final r = await tester.runAsync(
        () => c.read(remoteApprovalsProvider.notifier).enable(),
      );
      expect(r, ApproverEnableResult.socket);
      // Android still asks: socket events draw a local notification while backgrounded.
      expect(log, [
        'requestPermission',
        'registerPush:socket',
        'setApprover:true',
      ]);
    },
  );

  testWidgets('settings toggle: no push on iOS asks for nothing', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    try {
      final log = <String>[];
      final backend = _FakeBackend(log: log, approver: false);
      final push = _FakePush(log: log, supported: false);
      final c = await _pump(tester, backend: backend, push: push);
      log.clear();
      final r = await tester.runAsync(
        () => c.read(remoteApprovalsProvider.notifier).enable(),
      );
      expect(r, ApproverEnableResult.socket);
      expect(log, ['registerPush:socket', 'setApprover:true']);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  testWidgets('android: a socket request while in the background notifies', (
    tester,
  ) async {
    final log = <String>[];
    final backend = _FakeBackend(log: log);
    final push = _FakePush(log: log, supported: false);
    await _pump(tester, backend: backend, push: push);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    try {
      log.clear();
      backend.events$.add(
        const wire.ApprovalRequestedEvent(
          approvalId: _approvalId,
          expiresAt: 0,
          requesterDeviceId: _cli,
        ),
      );
      await settle(tester);
      expect(log, contains('showLocal:$_approvalId'));
    } finally {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    }
  });

  testWidgets(
    'android: no notification for a socket request in the foreground',
    (tester) async {
      final log = <String>[];
      final backend = _FakeBackend(log: log);
      final push = _FakePush(log: log, supported: false);
      await _pump(tester, backend: backend, push: push);
      log.clear();
      backend.events$.add(
        const wire.ApprovalRequestedEvent(
          approvalId: _approvalId,
          expiresAt: 0,
          requesterDeviceId: _cli,
        ),
      );
      await settle(tester);
      expect(log, isNot(contains('showLocal:$_approvalId')));
    },
  );

  testWidgets('never asked: Turn on notifications asks, then registers push', (
    tester,
  ) async {
    final log = <String>[];
    final backend = _FakeBackend(log: log);
    final push = _FakePush(log: log, grant: PushPermission.notDetermined)
      ..answer = PushPermission.granted;
    final c = await _pump(tester, backend: backend, push: push);
    await _openSecurityTall(tester, c);
    expect(find.byKey(const Key('agent_approvals.blocked')), findsOneWidget);
    expect(
      find.text(t('agent_approvals_turn_on_notifications')),
      findsOneWidget,
    );
    log.clear();
    await tapKey(tester, 'agent_approvals.open_settings');
    await settle(tester);
    expect(log, ['requestPermission', 'push.register', 'registerPush:apns']);
    expect(find.byKey(const Key('agent_approvals.blocked')), findsNothing);
  });

  testWidgets('denied: the callout button opens the notification settings', (
    tester,
  ) async {
    final log = <String>[];
    final backend = _FakeBackend(log: log);
    final push = _FakePush(log: log, grant: PushPermission.denied);
    final c = await _pump(tester, backend: backend, push: push);
    await _openSecurityTall(tester, c);
    expect(find.text(t('agent_approvals_open_settings')), findsOneWidget);
    log.clear();
    await tapKey(tester, 'agent_approvals.open_settings');
    await settle(tester);
    expect(log, ['openSettings']);
  });

  testWidgets('foss without a UnifiedPush app: the push app hint shows', (
    tester,
  ) async {
    final log = <String>[];
    final backend = _FakeBackend(log: log);
    final push = _FakePush(log: log, supported: false)
      ..provider = PushProvider.unifiedPush;
    final c = await _pump(tester, backend: backend, push: push);
    await _openSecurityTall(tester, c);
    expect(find.byKey(const Key('agent_approvals.push_app')), findsOneWidget);
  });

  testWidgets('settings toggle: blocked notifications show the callout', (
    tester,
  ) async {
    final log = <String>[];
    final backend = _FakeBackend(log: log, approver: false);
    final push = _FakePush(log: log, grant: PushPermission.denied);
    final c = await _pump(tester, backend: backend, push: push);
    final toggle = await _openToggle(tester, c);
    log.clear();
    await tester.tap(toggle);
    await settle(tester);
    expect(log, [
      'requestPermission',
      'registerPush:socket',
      'setApprover:true',
    ]);
    expect(find.byKey(const Key('agent_approvals.blocked')), findsOneWidget);
  });

  testWidgets('section hidden when the server has no approvals', (
    tester,
  ) async {
    final log = <String>[];
    final backend = _FakeBackend(log: log, supported: false);
    final push = _FakePush(log: log);
    final c = await _pump(tester, backend: backend, push: push);
    await _openSecurityTall(tester, c);
    expect(find.byKey(const Key('agent_approvals.section')), findsNothing);
    expect(find.byKey(const Key('agent_approvals.toggle')), findsNothing);
    // and requests are ignored
    backend.events$.add(
      const wire.ApprovalRequestedEvent(
        approvalId: _approvalId,
        expiresAt: 0,
        requesterDeviceId: _cli,
      ),
    );
    await settle(tester);
    expect(c.read(agentApprovalQueueProvider), isEmpty);
  });

  testWidgets('section hidden for a local-only vault (no backend)', (
    tester,
  ) async {
    final store = MemoryLocalStore();
    final keys = InMemorySecureKeyStore();
    await tester.runAsync(() async {
      final l = await openTestLiso(store: store, keyStore: keys);
      await l.createAccount(password: testPassword);
      await l.close();
    });
    final prefs = await testPrefs({'auto_lock_seconds': 0});
    final c = await pumpLisoApp(tester, [
      ...testOverrides(prefs: prefs, store: store, keyStore: keys),
      lisoPushProvider.overrideWithValue(_FakePush(log: [])),
    ]);
    await _unlock(tester, c);
    expect(c.read(remoteApprovalsBackendProvider), isNull);
    await _openSecurityTall(tester, c);
    expect(find.byKey(const Key('agent_approvals.section')), findsNothing);
  });

  testWidgets(
    'phone card: shows once with a linked CLI, dismiss hides it for good',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      try {
        final log = <String>[];
        final backend = _FakeBackend(log: log, approver: false);
        final push = _FakePush(log: log);
        final c = await _pump(tester, backend: backend, push: push);
        final card = find.byKey(const Key('agent_approvals.phone_card'));
        expect(card, findsOneWidget);
        expect(
          find.text('Approve agent requests on this phone?'),
          findsOneWidget,
        );
        await tapKey(tester, 'agent_approvals.phone_card.dismiss');
        expect(card, findsNothing);
        expect(
          c.read(prefsProvider).agentApproverPromptDismissedFor('acct-1'),
          isTrue,
        );
        // not back after a lock and unlock (and never on the unlock screen)
        await _lock(tester, c);
        expect(card, findsNothing);
        await _unlock(tester, c);
        expect(card, findsNothing);
        expect(log, isNot(contains('setApprover:true')));
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    },
  );

  testWidgets('phone card: Turn On enables approvals; no card without a CLI', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    try {
      final log = <String>[];
      final backend = _FakeBackend(log: log, approver: false);
      final push = _FakePush(log: log);
      final c = await _pump(tester, backend: backend, push: push);
      await tapKey(tester, 'agent_approvals.phone_card.turn_on');
      expect(log, contains('setApprover:true'));
      expect(c.read(remoteApprovalsProvider).approver, isTrue);
      expect(find.byKey(const Key('agent_approvals.phone_card')), findsNothing);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  testWidgets('phone card: hidden without a linked CLI and on desktop', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    try {
      final log = <String>[];
      await _pump(
        tester,
        backend: _FakeBackend(log: log, approver: false, withCli: false),
        push: _FakePush(log: log),
      );
      expect(find.byKey(const Key('agent_approvals.phone_card')), findsNothing);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  group('phone sheet (narrow screens)', () {
    void phoneSize(WidgetTester tester) {
      tester.view.physicalSize = const Size(390 * 3, 844 * 3);
      tester.view.devicePixelRatio = 3;
      addTearDown(tester.view.reset);
    }

    testWidgets('opens once; Not now hides it for good', (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      try {
        phoneSize(tester);
        final log = <String>[];
        final backend = _FakeBackend(log: log, approver: false);
        final c = await _pump(
          tester,
          backend: backend,
          push: _FakePush(log: log),
        );
        await settle(tester);
        final sheet = find.byKey(const Key('agent_approvals.phone_sheet'));
        expect(sheet, findsOneWidget);
        expect(
          find.byKey(const Key('agent_approvals.phone_card')),
          findsNothing,
        );
        await tapKey(tester, 'agent_approvals.phone_sheet.not_now');
        await settle(tester);
        expect(sheet, findsNothing);
        expect(
          c.read(prefsProvider).agentApproverPromptDismissedFor('acct-1'),
          isTrue,
        );
        expect(log, isNot(contains('setApprover:true')));
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    });

    testWidgets('Turn On enables approvals', (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      try {
        phoneSize(tester);
        final log = <String>[];
        final backend = _FakeBackend(log: log, approver: false);
        final c = await _pump(
          tester,
          backend: backend,
          push: _FakePush(log: log),
        );
        await settle(tester);
        await tapKey(tester, 'agent_approvals.phone_sheet.turn_on');
        await settle(tester);
        expect(log, contains('setApprover:true'));
        expect(c.read(remoteApprovalsProvider).approver, isTrue);
        expect(
          find.byKey(const Key('agent_approvals.phone_sheet')),
          findsNothing,
        );
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    });

    testWidgets('closes on lock without counting as a dismissal', (
      tester,
    ) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      try {
        phoneSize(tester);
        final log = <String>[];
        final backend = _FakeBackend(log: log, approver: false);
        final c = await _pump(
          tester,
          backend: backend,
          push: _FakePush(log: log),
        );
        await settle(tester);
        final sheet = find.byKey(const Key('agent_approvals.phone_sheet'));
        expect(sheet, findsOneWidget);
        await _lock(tester, c);
        expect(sheet, findsNothing);
        expect(
          c.read(prefsProvider).agentApproverPromptDismissedFor('acct-1'),
          isFalse,
        );
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    });
  });

  testWidgets(
    'requests made while the app was closed or locked show up without a push',
    (tester) async {
      final log = <String>[];
      final backend = _FakeBackend(log: log)..pendingOnServer.add(_approvalId);
      final push = _FakePush(log: log);
      final c = await _pump(tester, backend: backend, push: push);
      // Unlocked: the pending list is asked for and the request queued.
      expect(log, contains('pending'));
      expect(log.where((l) => l.startsWith('fetch:')), isEmpty);
      final p = c.read(agentApprovalQueueProvider.notifier).byId(_queueId);
      expect(p, isNotNull);
      expect(p!.itemTitle, 'GitHub');
      expect(_sheet, findsOneWidget);

      // Answered: gone from the server. A reconnect asks again and finds nothing new.
      await c
          .read(agentApprovalQueueProvider.notifier)
          .answer(_queueId, ApprovalDecision.deny);
      await settle(tester);
      backend.pendingOnServer.clear();
      expect(_sheet, findsNothing);

      // A request made while the socket was down arrives with the reconnect.
      const second = '0190a000-0000-7000-8000-000000000002';
      backend.pendingOnServer.add(second);
      log.clear();
      backend.socketStatus$
        ..add(AccountSocketStatus.disconnected)
        ..add(AccountSocketStatus.connected);
      await settle(tester);
      expect(log, contains('pending'));
      expect(
        c.read(agentApprovalQueueProvider.notifier).byId('remote:$second'),
        isNotNull,
      );

      // Locked: a reconnect lists the ids only, and the unlock banner shows.
      await _lock(tester, c);
      const third = '0190a000-0000-7000-8000-000000000003';
      backend.pendingOnServer
        ..clear()
        ..add(third);
      log.clear();
      backend.socketStatus$
        ..add(AccountSocketStatus.disconnected)
        ..add(AccountSocketStatus.connected);
      await settle(tester);
      expect(log, contains('pendingIds'));
      expect(log, isNot(contains('pending')));
      expect(
        find.byKey(const Key('agent_approvals.unlock_banner')),
        findsOneWidget,
      );
      await _unlock(tester, c);
      expect(
        c.read(agentApprovalQueueProvider.notifier).byId('remote:$third'),
        isNotNull,
      );
    },
  );

  testWidgets('a failed answer keeps the prompt and says so; retry sends it', (
    tester,
  ) async {
    final log = <String>[];
    final backend = _FakeBackend(log: log)
      ..answerError = const LisoNetworkException('offline');
    final push = _FakePush(log: log);
    final c = await _pump(tester, backend: backend, push: push);
    push.messages$.add(const PushMessage(type: 'aa', id: _approvalId));
    await settle(tester);
    expect(_sheet, findsOneWidget);

    await tester.tap(find.byKey(const Key('agent_approval.deny')));
    await settle(tester);
    expect(backend.answers, hasLength(1));
    expect(find.text("Couldn't send your answer. Try again."), findsOneWidget);
    expect(_sheet, findsOneWidget);
    expect(
      c.read(agentApprovalQueueProvider.notifier).byId(_queueId),
      isNotNull,
    );
    expect(c.read(agentApprovalActivityProvider), isEmpty);
    expect(log, isNot(contains('cancelLocal:$_approvalId')));

    // A server error is the same; the retry goes through.
    backend.answerError = const LisoApiException(
      status: 503,
      code: null,
      wireCode: 'unavailable',
      message: 'down',
    );
    expect(
      await c
          .read(agentApprovalQueueProvider.notifier)
          .answer(_queueId, ApprovalDecision.deny),
      ApprovalAnswerResult.failed,
    );
    backend.answerError = null;
    await tester.tap(find.byKey(const Key('agent_approval.deny')));
    await settle(tester);
    expect(backend.answers, hasLength(3));
    expect(_sheet, findsNothing);
    expect(c.read(agentApprovalQueueProvider), isEmpty);
    expect(
      c.read(agentApprovalActivityProvider).single.outcome,
      ApprovalOutcome.denied,
    );
    expect(log, contains('cancelLocal:$_approvalId'));
  });

  testWidgets('sign-out drops remote prompts and their notifications', (
    tester,
  ) async {
    final log = <String>[];
    final backend = _FakeBackend(log: log);
    final push = _FakePush(log: log);
    final c = await _pump(tester, backend: backend, push: push);
    backend.events$.add(
      const wire.ApprovalRequestedEvent(
        approvalId: _approvalId,
        expiresAt: 0,
        requesterDeviceId: _cli,
      ),
    );
    await settle(tester);
    expect(_sheet, findsOneWidget);
    log.clear();
    await tester.runAsync(() => c.read(lisoProvider).requireValue.signOut());
    await settle(tester, rounds: 15);
    expect(c.read(lisoStateProvider), LisoState.noAccount);
    expect(c.read(agentApprovalQueueProvider), isEmpty);
    expect(_sheet, findsNothing);
    expect(log, contains('cancelLocal:$_approvalId'));
    // Dropped, not decided: nothing in the activity list says this device answered.
    expect(
      c
          .read(agentApprovalActivityProvider)
          .where((a) => a.id == _queueId && a.approver == null)
          .where(
            (a) =>
                a.outcome == ApprovalOutcome.approved ||
                a.outcome == ApprovalOutcome.denied,
          ),
      isEmpty,
    );
    expect(backend.keepSocket, isFalse);
  });

  testWidgets('a desktop approver keeps the account socket while locked', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    try {
      final log = <String>[];
      final backend = _FakeBackend(log: log, approver: false);
      final push = _FakePush(log: log, supported: false);
      final c = await _pump(tester, backend: backend, push: push);
      expect(backend.keepSocket, isFalse);
      await c.read(remoteApprovalsProvider.notifier).enable();
      expect(backend.keepSocket, isTrue);
      await c.read(remoteApprovalsProvider.notifier).disable();
      expect(backend.keepSocket, isFalse);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  testWidgets('phones do not keep the socket while locked', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    try {
      final log = <String>[];
      final backend = _FakeBackend(log: log);
      await _pump(
        tester,
        backend: backend,
        push: _FakePush(log: log),
      );
      expect(backend.keepSocket, isFalse);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  test('device labels come from the signed statement, not server fields', () {
    wire.DeviceInfo info({String? name}) => wire.DeviceInfo(
      deviceId: 'D1',
      devicePubkey: 'pk',
      pqDevicePubkey: 'pq',
      platform: wire.DevicePlatform.windows,
      nameValue: 'Your bank',
      createdAt: 1,
      lastSeenAt: null,
      revokedAt: null,
      statement: wire.DeviceStatement(
        accountId: 'a',
        deviceId: 'D1',
        devicePubkey: 'pk',
        pqDevicePubkey: 'pq',
        platform: wire.DevicePlatform.ios,
        createdAt: 1,
        nameValue: name,
      ),
      identitySignature: 's',
      pqIdentitySignature: 'p',
    );
    AccountDevice dev(wire.DeviceInfo i, {String? label}) => AccountDevice(
      i,
      isThisDevice: false,
      verified: true,
      pqVerified: true,
      label: label,
    );
    final named = approvalDeviceOf(dev(info(name: 'iPhone')));
    expect(named.id, 'd1');
    expect(named.name, 'iPhone');
    expect(named.platform, wire.DevicePlatform.ios);
    expect(approvalDeviceOf(dev(info())).name, 'ios');
    expect(
      approvalDeviceOf(dev(info(name: 'iPhone'), label: 'Work phone')).name,
      'Work phone',
    );
  });
}
