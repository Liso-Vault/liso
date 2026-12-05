// SPDX-License-Identifier: Apache-2.0
// Agent approvals end to end (SPEC §15.11, approvals plan §6) against the real sync server
// (`wrangler dev`, local only): a CLI device requests, a desktop device approves over its socket.
@Timeout(Duration(minutes: 6))
library;

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:liso_contracts/liso_contracts.dart';
import 'package:liso_crypto/liso_crypto.dart' as cr;
import 'package:liso_sdk/liso_sdk.dart';
import 'package:test/test.dart';

import '../support.dart';
import 'server_harness.dart';

void main() {
  final skip = SyncServerHarness.unavailableReason();
  if (skip != null) {
    // ignore: avoid_print
    print('Skipping approvals server integration tests: $skip');
  }

  group('agent approvals against the real sync server', skip: skip, () {
    late SyncServerHarness server;
    late Liso a; // requester, platform cli
    late Liso b; // approver, platform macos (QR pairing)
    late Liso
    c; // second approver, platform linux (QR pairing), revoked at the end
    final open = <Liso>[];
    final bEvents = <WsServerMessage>[];
    final cEvents = <WsServerMessage>[];
    final subs = <StreamSubscription<WsServerMessage>>[];

    Future<Liso> pair(DevicePlatform platform, String name) async {
      final l = await openLiso(
        serverUrl: server.url,
        platform: platform,
        deviceName: name,
      );
      open.add(l);
      final s = await l.startPairing();
      final approver = await a.approvePairing(decodePairingQr(s.qrText));
      await approver.peer; // the approver is connected before the code goes in
      expect(await s.submitCode(approver.code), isTrue);
      await Future.wait([s.done, approver.done]);
      expect(l.isUnlocked, isTrue);
      return l;
    }

    Future<T> nextEvent<T extends WsServerMessage>(
      List<WsServerMessage> events,
      bool Function(T e) where, {
      String? reason,
    }) async {
      await eventually(
        () => events.whereType<T>().any(where),
        reason: reason ?? '$T',
      );
      return events.whereType<T>().firstWhere(where);
    }

    Future<AgentApprovalHandle> request(
      AgentApprovalService svc, {
      AgentApprovalAction action = AgentApprovalAction.read,
    }) => svc.createRequest(
      action: action,
      tool: 'get_secret',
      profile: 'default',
      client: const AgentApprovalClient(nameValue: 'e2e', version: '1.0.0'),
      item: const AgentApprovalItem(
        id: 'item-1',
        title: 'Mail',
        vaultId: 'vault-1',
        vault: 'Personal',
      ),
      field: 'password',
      reason: 'end-to-end test',
      hostname: 'e2e-host',
      maxGrantSeconds: 900,
    );

    setUpAll(() async {
      server = await SyncServerHarness.start();
      a = await openLiso(serverUrl: server.url, deviceName: 'agent-host');
      open.add(a);
      await a.createAccount(
        password: 'approvals pw',
        setupCode: server.setupCode,
      );
      b = await pair(DevicePlatform.macos, 'approver-mac');
      c = await pair(DevicePlatform.linux, 'approver-linux');
      subs
        ..add(b.approvals.events.listen(bEvents.add))
        ..add(c.approvals.events.listen(cEvents.add));
    });

    tearDownAll(() async {
      for (final s in subs) {
        await s.cancel();
      }
      for (final l in open) {
        try {
          await l.close();
        } on Object {
          // a revoked device may fail to close cleanly
        }
      }
      if (Platform.environment['LISO_IT_LOG'] == '1') {
        // ignore: avoid_print
        print(server.recentLog);
      }
      await server.stop();
    });

    test('server reports agent approvals', () async {
      expect(await a.approvals.serverSupportsAgentApprovals(), isTrue);
    });

    test('B and C become approvers with socket registrations', () async {
      for (final l in [b, c]) {
        await l.approvals.setThisDeviceApprover(true);
        await l.approvals.registerPush(provider: PushProvider.socket);
        await l.syncNow();
        expect(l.approvals.isThisDeviceApprover, isTrue);
      }
      final set = await a.approvals.approverDevicesFresh(force: true);
      expect(
        set.map((d) => d.deviceId),
        unorderedEquals([b.deviceId, c.deviceId]),
      );
      // A CLI can't become an approver on the server's side either (checked on answer).
    });

    test('A requests, B gets the socket event, approves with a 900 s grant', () async {
      final h = await request(a.approvals);
      final ev = await nextEvent<ApprovalRequestedEvent>(
        bEvents,
        (e) => e.approvalId == h.approvalId,
        reason: 'approval_requested on B',
      );
      expect(ev.requesterDeviceId, a.deviceId);
      expect(ev.expiresAt, h.expiresAt);
      await nextEvent<ApprovalRequestedEvent>(
        cEvents,
        (e) => e.approvalId == h.approvalId,
        reason: 'approval_requested on C',
      );
      final wait = a.approvals.waitForAnswer(h);
      final inc = await b.approvals.fetchRequest(h.approvalId);
      expect(inc.isPending, isTrue);
      expect(inc.request!.tool, 'get_secret');
      expect(inc.request!.item!.title, 'Mail');
      expect(inc.request!.requester.hostname, 'e2e-host');
      expect(inc.request!.maxGrantSeconds, 900);
      expect(inc.requestHash, h.requestHash);
      // C fetches too, so it can try to answer second. `lateC` stands for a C whose
      // approval_closed event has not arrived yet (it is not wired to C's socket).
      final incC = await c.approvals.fetchRequest(h.approvalId);
      expect(incC.isPending, isTrue);
      final lateC = AgentApprovalService.withHost(
        _SkewedHost(c, Duration.zero),
      );
      await lateC.fetchRequest(h.approvalId);

      final info = await b.approvals.answer(
        h.approvalId,
        decision: AgentApprovalDecision.approve,
        grantSeconds: 900,
      );
      expect(info.state, ApprovalState.answered);

      final res = await wait;
      expect(res, isA<AgentApprovalAnswered>());
      final v = (res as AgentApprovalAnswered).verified;
      expect(v.approved, isTrue);
      expect(v.approverDeviceId, b.deviceId);
      expect(v.grant, const Duration(seconds: 900));
      expect(v.device.platform, DevicePlatform.macos);

      // approval_closed goes to the other registered devices, not to the one that answered.
      final closed = await nextEvent<ApprovalClosedEvent>(
        cEvents,
        (e) => e.approvalId == h.approvalId,
        reason: 'approval_closed on C',
      );
      expect(closed.outcome, AgentApprovalOutcome.approved);
      expect(closed.approverDeviceId, b.deviceId);
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(
        bEvents.whereType<ApprovalClosedEvent>().where(
          (e) => e.approvalId == h.approvalId,
        ),
        isEmpty,
      );

      // C's closed event dropped its fetched copy, so it can't answer any more.
      await expectLater(
        c.approvals.answer(h.approvalId, decision: AgentApprovalDecision.deny),
        throwsA(isA<LisoStateException>()),
      );
      // A second answer that reaches the server loses: 409.
      await expectLater(
        lateC.answer(h.approvalId, decision: AgentApprovalDecision.deny),
        throwsA(isA<LisoApiException>().having((e) => e.status, 'status', 409)),
      );
      await lateC.dispose();

      // Once answered, the ciphertext is gone.
      final after = await b.approvals.fetchRequest(h.approvalId);
      expect(after.state, ApprovalState.answered);
      expect(after.request, isNull);
    });

    test('deny with a pause', () async {
      final h = await request(a.approvals, action: AgentApprovalAction.exec);
      await nextEvent<ApprovalRequestedEvent>(
        bEvents,
        (e) => e.approvalId == h.approvalId,
      );
      final wait = a.approvals.waitForAnswer(h);
      await b.approvals.fetchRequest(h.approvalId);
      await b.approvals.answer(
        h.approvalId,
        decision: AgentApprovalDecision.deny,
        grantSeconds: 900, // dropped on deny
        pauseSeconds: 3600,
      );
      final res = await wait;
      final v = (res as AgentApprovalAnswered).verified;
      expect(v.approved, isFalse);
      expect(v.pause, const Duration(hours: 1));
      expect(v.grant, Duration.zero);
      final closed = await nextEvent<ApprovalClosedEvent>(
        cEvents,
        (e) => e.approvalId == h.approvalId,
      );
      expect(closed.outcome, AgentApprovalOutcome.denied);
    });

    test('cancel by the requester', () async {
      final h = await request(a.approvals);
      await nextEvent<ApprovalRequestedEvent>(
        bEvents,
        (e) => e.approvalId == h.approvalId,
      );
      await b.approvals.fetchRequest(h.approvalId);
      final wait = a.approvals.waitForAnswer(h);
      await a.approvals.cancel(h);
      expect(
        await wait,
        isA<AgentApprovalNotAnswered>().having(
          (r) => r.state,
          'state',
          ApprovalState.cancelled,
        ),
      );
      for (final evs in [bEvents, cEvents]) {
        final closed = await nextEvent<ApprovalClosedEvent>(
          evs,
          (e) => e.approvalId == h.approvalId,
        );
        expect(closed.outcome, AgentApprovalOutcome.cancelled);
        expect(closed.approverDeviceId, isNull);
      }
      await expectLater(
        b.approvals.answer(
          h.approvalId,
          decision: AgentApprovalDecision.approve,
        ),
        throwsA(
          isA<LisoStateException>(),
        ), // the closed event dropped the fetched copy
      );
      final info = await b.approvals.fetchRequest(h.approvalId);
      expect(info.state, ApprovalState.cancelled);
    });

    test('a request expires on the server and closes for everyone', () async {
      // A requester whose clock runs 116 s behind: its request expires 4 s from now.
      final skewed = AgentApprovalService.withHost(
        _SkewedHost(a, const Duration(seconds: -116)),
      );
      final h = await request(skewed);
      expect(
        h.expiresAt - DateTime.now().millisecondsSinceEpoch,
        lessThan(5000),
      );
      await nextEvent<ApprovalRequestedEvent>(
        bEvents,
        (e) => e.approvalId == h.approvalId,
      );
      final res = await a.approvals.waitForAnswer(
        h,
        deadline: DateTime.now().add(const Duration(seconds: 30)),
      );
      expect(
        res,
        isA<AgentApprovalNotAnswered>().having(
          (r) => r.state,
          'state',
          ApprovalState.expired,
        ),
      );
      final closed = await nextEvent<ApprovalClosedEvent>(
        bEvents,
        (e) => e.approvalId == h.approvalId,
        reason: 'approval_closed (expired) on B',
      );
      expect(closed.outcome, AgentApprovalOutcome.expired);
      final info = await b.approvals.fetchRequest(h.approvalId);
      expect(info.state, ApprovalState.expired);
      expect(info.request, isNull);
      await skewed.dispose();
    });

    test('server refuses an answer from a CLI device', () async {
      final h = await request(a.approvals);
      // A answers its own request through a host that skips the local approver check.
      final self = AgentApprovalService.withHost(
        _SkewedHost(a, Duration.zero, forceApprover: true),
      );
      await self.fetchRequest(h.approvalId);
      await expectLater(
        self.answer(h.approvalId, decision: AgentApprovalDecision.approve),
        throwsA(isA<LisoApiException>().having((e) => e.status, 'status', 403)),
      );
      await a.approvals.cancel(h);
      await self.dispose();
    });

    test(
      'a revoked approver is refused (server and CLI verification)',
      () async {
        // C answers one request; keep that signed answer to replay after revocation.
        final h1 = await request(a.approvals);
        await nextEvent<ApprovalRequestedEvent>(
          cEvents,
          (e) => e.approvalId == h1.approvalId,
        );
        await c.approvals.fetchRequest(h1.approvalId);
        final answered = await c.approvals.answer(
          h1.approvalId,
          decision: AgentApprovalDecision.approve,
          grantSeconds: 60,
        );
        final cAnswer = answered.answer!;
        expect(
          await a.approvals.verifyAnswer(h1, cAnswer),
          isA<VerifiedAgentApproval>(),
        );

        // C fetches a second request, then A revokes C before C answers.
        final h2 = await request(a.approvals);
        await nextEvent<ApprovalRequestedEvent>(
          cEvents,
          (e) => e.approvalId == h2.approvalId,
        );
        await c.approvals.fetchRequest(h2.approvalId);
        await a.devices.revoke(c.deviceId);
        await expectLater(
          c.approvals.answer(
            h2.approvalId,
            decision: AgentApprovalDecision.approve,
          ),
          throwsA(isA<LisoSdkException>()),
        );
        // The request is still open for B.
        final infoB = await b.approvals.fetchRequest(h2.approvalId);
        expect(infoB.isPending, isTrue);

        // C's old signed answer no longer verifies on A: the device list shows it revoked.
        final v = await a.approvals.verifyAnswer(h1, cAnswer);
        expect(
          v,
          isA<RejectedAgentApproval>().having(
            (r) => r.reason,
            'reason',
            AgentApprovalRejection.deviceRevoked,
          ),
        );
        await a.approvals.cancel(h2);
      },
    );

    test('pending() catches up on requests nobody announced', () async {
      final h1 = await request(a.approvals);
      final h2 = await request(a.approvals, action: AgentApprovalAction.write);
      final list = await b.approvals.pending();
      final ids = list.map((i) => i.approvalId).toList();
      expect(ids, containsAll([h1.approvalId, h2.approvalId]));
      expect(list.every((i) => i.isPending), isTrue);
      final first = list.firstWhere((i) => i.approvalId == h1.approvalId);
      expect(first.requestHash, h1.requestHash);
      // The requester (a CLI device) may not list.
      await expectLater(
        a.approvals.pending(),
        throwsA(isA<LisoApiException>().having((e) => e.status, 'status', 403)),
      );
      // Answer straight from the list, without a separate fetch.
      final wait = a.approvals.waitForAnswer(h1);
      await b.approvals.answer(
        h1.approvalId,
        decision: AgentApprovalDecision.approve,
      );
      expect(await wait, isA<AgentApprovalAnswered>());
      await a.approvals.cancel(h2);
      final after = (await b.approvals.pending()).map((i) => i.approvalId);
      expect(after, isNot(contains(h1.approvalId)));
      expect(after, isNot(contains(h2.approvalId)));
    });

    test('a locked approver keeps its socket: approvals flow, vault changes wait for unlock', () async {
      final statuses = <AccountSocketStatus>[];
      final statusSub = b.accountSocketStatus.listen(statuses.add);
      b.keepAccountSocketWhenLocked = true;
      await b.lock();
      expect(b.isUnlocked, isFalse);
      expect(b.hasAccountSocketWhileLocked, isTrue);
      expect(b.sync, isNull);
      expect(() => b.engine, throwsA(isA<LisoLockedException>()));
      expect(b.accountSocketStatusNow, AccountSocketStatus.connected);

      // Approval events still arrive while locked.
      final h = await request(a.approvals);
      await nextEvent<ApprovalRequestedEvent>(
        bEvents,
        (e) => e.approvalId == h.approvalId,
        reason: 'approval_requested on locked B',
      );
      // The ids are listable while locked (no decryption) ...
      expect(await b.approvals.pendingIds(), contains(h.approvalId));
      // ... but decrypting needs the AMK: listing requests while locked refuses.
      await expectLater(
        b.approvals.pending(),
        throwsA(isA<LisoLockedException>()),
      );

      // A vault change is noted, not applied, while locked.
      final note = await a.items.create(
        templateId: 'liso.secure-note',
        title: 'Written while B was locked',
      );
      await a.syncNow();
      await eventually(
        () => b.changedWhileLocked,
        reason: 'vault_changed noted on locked B',
      );
      expect(b.isUnlocked, isFalse);
      expect(() => b.engine, throwsA(isA<LisoLockedException>()));

      // Unlock reuses the open socket (no reconnect) and catches up.
      await b.unlockWithPassword('approvals pw');
      expect(b.hasAccountSocketWhileLocked, isFalse);
      await eventually(
        () => b.items.get(b.personalVaultId, note.id) != null,
        reason: 'B catches up at unlock',
      );
      expect(b.changedWhileLocked, isFalse);
      expect(
        statuses.where((st) => st != AccountSocketStatus.connected),
        isEmpty,
        reason: 'the socket stayed up across lock and unlock',
      );
      final listed = await b.approvals.pending();
      expect(listed.map((i) => i.approvalId), contains(h.approvalId));
      await a.approvals.cancel(h);

      // Turning the option off while locked closes the socket.
      await b.lock();
      expect(b.hasAccountSocketWhileLocked, isTrue);
      b.keepAccountSocketWhenLocked = false;
      await eventually(
        () => !b.hasAccountSocketWhileLocked,
        reason: 'socket closed when the option is turned off',
      );
      // A locked cold start can open it again when the option is turned on.
      b.keepAccountSocketWhenLocked = true;
      await eventually(
        () => b.accountSocketStatusNow == AccountSocketStatus.connected,
        reason: 'socket opened while locked',
      );
      final h3 = await request(a.approvals);
      await nextEvent<ApprovalRequestedEvent>(
        bEvents,
        (e) => e.approvalId == h3.approvalId,
        reason: 'approval_requested on B after opening while locked',
      );
      await a.approvals.cancel(h3);
      await b.unlockWithPassword('approvals pw');
      b.keepAccountSocketWhenLocked = false;
      await statusSub.cancel();
    });

    test('sign-out and revocation still tear down a kept socket', () async {
      bool? online(String deviceId, List<DeviceInfo> list) =>
          list.firstWhere((d) => d.deviceId == deviceId).online;

      final d = await pair(DevicePlatform.windows, 'approver-win');
      d.keepAccountSocketWhenLocked = true;
      await d.lock();
      await eventually(
        () => d.accountSocketStatusNow == AccountSocketStatus.connected,
      );
      final dId = d.deviceId;
      expect(online(dId, await a.requireApi.devices()), isTrue);
      await d.signOut();
      expect(d.state, LisoState.noAccount);
      expect(d.hasAccountSocketWhileLocked, isFalse);
      final end = DateTime.now().add(const Duration(seconds: 15));
      while (online(dId, await a.requireApi.devices()) == true &&
          DateTime.now().isBefore(end)) {
        await Future<void>.delayed(const Duration(milliseconds: 200));
      }
      expect(online(dId, await a.requireApi.devices()), isNot(isTrue));

      final e = await pair(DevicePlatform.linux, 'approver-linux-2');
      e.keepAccountSocketWhenLocked = true;
      await e.lock();
      await eventually(
        () => e.accountSocketStatusNow == AccountSocketStatus.connected,
      );
      await a.devices.revoke(e.deviceId);
      await eventually(
        () => e.state == LisoState.noAccount,
        reason: 'a revoked locked device wipes itself',
      );
      expect(e.hasAccountSocketWhileLocked, isFalse);
    });
  });
}

/// Delegates to [liso] but with a shifted clock (and optionally claims to be an approver), to
/// drive server-side expiry and server-side checks the normal API refuses locally.
class _SkewedHost implements AgentApprovalHost {
  _SkewedHost(this.liso, Duration offset, {this.forceApprover = false})
    : clock = _OffsetClock(offset);

  final Liso liso;
  final bool forceApprover;

  @override
  final Clock clock;

  @override
  String get accountId => liso.accountId;
  @override
  String get deviceId => liso.deviceId;
  @override
  ApiClient get api => liso.requireApi;
  @override
  Uint8List approvalKey() => cr.deriveAgentApprovalKey(liso.keys.amk);
  @override
  Uint8List get identityPublicKey =>
      cr.fromBase64Url(liso.account!.info.identityPubkey);
  @override
  Uint8List get pqIdentityPublicKey =>
      cr.fromBase64Url(liso.account!.info.pqIdentityPubkey);
  @override
  cr.HybridSignature sign(cr.AgentApprovalAnswerStatement statement) =>
      liso.session!.signAgentApprovalAnswer(statement);
  @override
  Map<String, Object?>? settingsPrefs() {
    final p = liso.devices.settingsPrefs();
    if (!forceApprover) return p;
    return {
      ...?p,
      approverDevicesPrefKey: [
        {'device_id': liso.deviceId, 'added_at': 1},
      ],
    };
  }

  @override
  Future<void> updateSettingsPrefs(
    void Function(Map<String, Object?> prefs) mutate,
  ) => liso.devices.updateSettingsPrefs(mutate);
  @override
  Future<void> refresh() => liso.syncNow();
}

class _OffsetClock implements Clock {
  _OffsetClock(this.offset);
  final Duration offset;
  @override
  int nowMs() => DateTime.now().millisecondsSinceEpoch + offset.inMilliseconds;
}
