// SPDX-License-Identifier: Apache-2.0
// Agent approvals (SPEC §15.11): requester and approver round trip through an in-memory relay,
// and every verification failure.
import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:liso_contracts/liso_contracts.dart';
import 'package:liso_crypto/liso_crypto.dart' as cr;
import 'package:liso_sdk/liso_sdk.dart';
import 'package:liso_sdk/testing.dart';
import 'package:test/test.dart';

import 'support.dart';

void main() {
  setUpAll(cr.ready);

  late TestApprovalAccount account;
  late FakeApprovalRelay relay;
  late TestApprovalDevice cli;
  late TestApprovalDevice phone;
  late AgentApprovalService requester;
  late AgentApprovalService approver;

  setUp(() {
    account = TestApprovalAccount.create();
    relay = FakeApprovalRelay();
    cli = account.enroll(platform: DevicePlatform.cli, name: 'laptop');
    phone = account.enroll(platform: DevicePlatform.ios, name: 'iPhone');
    relay.devices.addAll([cli, phone]);
    requester = AgentApprovalService.withHost(TestApprovalHost(cli, relay))
      ..retryDelay = const Duration(milliseconds: 10);
    approver = AgentApprovalService.withHost(TestApprovalHost(phone, relay));
  });

  Future<AgentApprovalHandle> create({
    AgentApprovalAction action = AgentApprovalAction.read,
    int maxGrant = 900,
    int maxTrust = 0,
  }) => requester.createRequest(
    action: action,
    tool: 'get_secret',
    profile: 'dev',
    client: const AgentApprovalClient(nameValue: 'Claude Code', version: '2.1'),
    item: const AgentApprovalItem(
      id: 'item-1',
      title: 'GitHub',
      vaultId: 'vault-1',
      vault: 'Personal',
      folder: 'Development',
    ),
    field: 'password',
    reason: 'Push the release branch',
    hostname: 'build-box',
    maxGrantSeconds: maxGrant,
    maxTrustSeconds: maxTrust,
  );

  group('round trip', () {
    test(
      'requester encrypts, approver decrypts and signs, requester verifies',
      () async {
        await approver.setThisDeviceApprover(true);
        final h = await create();
        expect(relay.pending, 1);

        final inc = await approver.fetchRequest(h.approvalId);
        expect(inc.isPending, isTrue);
        expect(inc.requesterDeviceId, cli.deviceId);
        final r = inc.request!;
        expect(r.tool, 'get_secret');
        expect(r.item!.title, 'GitHub');
        expect(r.field, 'password');
        expect(r.requester.hostname, 'build-box');
        expect(r.requester.deviceId, cli.deviceId);
        expect(r.grantable, isTrue);
        expect(r.maxGrantSeconds, 900);
        expect(r.expiresAt - r.requestedAt, LisoLimits.approvalSeconds * 1000);
        expect(inc.requestHash, h.requestHash);

        final waiting = requester.waitForAnswer(h);
        await approver.answer(
          h.approvalId,
          decision: AgentApprovalDecision.approve,
          grantSeconds: 3600,
        );
        final res = await waiting;
        expect(res, isA<AgentApprovalAnswered>());
        final v = (res as AgentApprovalAnswered).verified;
        expect(v.approved, isTrue);
        expect(v.grant, const Duration(seconds: 900)); // capped by the request
        expect(v.approverDeviceId, phone.deviceId);
        expect(v.approverLabel, 'iPhone');
      },
    );

    test('the approver label comes from the signed statement, not the server fields', () async {
      await approver.setThisDeviceApprover(true);
      phone.relabelOnServer(
        'Evil \u202e device',
        platform: DevicePlatform.windows,
      );
      final h = await create();
      await approver.fetchRequest(h.approvalId);
      await approver.answer(
        h.approvalId,
        decision: AgentApprovalDecision.approve,
      );
      final res = await requester.waitForAnswer(h) as AgentApprovalAnswered;
      expect(res.verified.approverLabel, 'iPhone');

      // No signed name: the signed platform, not the server's.
      final tablet = account.enroll(platform: DevicePlatform.android);
      relay.devices.add(tablet);
      final tabletSvc = AgentApprovalService.withHost(
        TestApprovalHost(tablet, relay),
      );
      await tabletSvc.setThisDeviceApprover(true);
      await requester.approverDevicesFresh(force: true);
      tablet.relabelOnServer('Your bank', platform: DevicePlatform.macos);
      final h2 = await create();
      await tabletSvc.fetchRequest(h2.approvalId);
      await tabletSvc.answer(
        h2.approvalId,
        decision: AgentApprovalDecision.approve,
      );
      final res2 = await requester.waitForAnswer(h2) as AgentApprovalAnswered;
      expect(res2.verified.approverLabel, 'android');
    });

    test('forgetFetched drops decrypted requests (lock, sign-out)', () async {
      await approver.setThisDeviceApprover(true);
      final h = await create();
      await approver.fetchRequest(h.approvalId);
      approver.forgetFetched();
      await expectLater(
        approver.answer(h.approvalId, decision: AgentApprovalDecision.approve),
        throwsA(
          isA<LisoStateException>().having(
            (e) => e.message,
            'message',
            contains('fetch the approval request first'),
          ),
        ),
      );
    });

    test('deny and pause', () async {
      await approver.setThisDeviceApprover(true);
      final h = await create(action: AgentApprovalAction.exec);
      expect(h.request.grantable, isFalse);
      expect(h.request.maxGrantSeconds, 0);
      await approver.fetchRequest(h.approvalId);
      await approver.answer(
        h.approvalId,
        decision: AgentApprovalDecision.deny,
        grantSeconds: 60,
        pauseSeconds: 3600,
      );
      final res = await requester.waitForAnswer(h) as AgentApprovalAnswered;
      expect(res.verified.approved, isFalse);
      expect(res.verified.grant, Duration.zero);
      expect(res.verified.pause, const Duration(hours: 1));
    });

    test(
      'a non-approver device refuses to answer; answering needs a fetch',
      () async {
        final h = await create();
        await approver.fetchRequest(h.approvalId);
        await expectLater(
          approver.answer(
            h.approvalId,
            decision: AgentApprovalDecision.approve,
          ),
          throwsA(isA<LisoStateException>()),
        );
        await approver.setThisDeviceApprover(true);
        await expectLater(
          approver.answer(
            '0192f0a0-0000-7000-8000-000000000000',
            decision: AgentApprovalDecision.approve,
          ),
          throwsA(isA<LisoStateException>()),
        );
      },
    );

    test(
      'second answer loses (409) and closed requests carry no ciphertext',
      () async {
        final tablet = account.enroll(platform: DevicePlatform.android);
        relay.devices.add(tablet);
        final other = AgentApprovalService.withHost(
          TestApprovalHost(tablet, relay),
        );
        await approver.setThisDeviceApprover(true);
        await other.setThisDeviceApprover(true);
        final h = await create();
        await approver.fetchRequest(h.approvalId);
        await other.fetchRequest(h.approvalId);
        await approver.answer(
          h.approvalId,
          decision: AgentApprovalDecision.approve,
        );
        await expectLater(
          other.answer(h.approvalId, decision: AgentApprovalDecision.deny),
          throwsA(
            isA<LisoApiException>().having((e) => e.status, 'status', 409),
          ),
        );
        final again = await other.fetchRequest(h.approvalId);
        expect(again.isPending, isFalse);
        expect(again.state, ApprovalState.answered);
        expect(again.request, isNull);
      },
    );

    test('cancel closes the request and ends the wait', () async {
      final h = await create();
      final waiting = requester.waitForAnswer(h);
      await requester.cancel(h);
      final res = await waiting;
      expect(res, isA<AgentApprovalNotAnswered>());
      expect((res as AgentApprovalNotAnswered).state, ApprovalState.cancelled);
      expect(relay.stateOf(h.approvalId), ApprovalState.cancelled);
    });

    test('no answer before the deadline is not an approval', () async {
      final h = await create();
      final res = await requester.waitForAnswer(
        h,
        deadline: DateTime.now().add(const Duration(milliseconds: 300)),
      );
      expect(res, isA<AgentApprovalNotAnswered>());
      expect((res as AgentApprovalNotAnswered).state, isNull);
    });

    test('a hostile server swapping the answer is rejected', () async {
      await approver.setThisDeviceApprover(true);
      final h = await create();
      await approver.fetchRequest(h.approvalId);
      relay.tamperAnswer = (a) {
        final j = a.statement.toJson()..['decision'] = 'approve';
        j['grant_seconds'] = 900;
        return ApprovalAnswerRequest(
          statement: ApprovalAnswerStatement.fromJson(j),
          signature: a.signature,
          pqSignature: a.pqSignature,
        );
      };
      final waiting = requester.waitForAnswer(h);
      await approver.answer(h.approvalId, decision: AgentApprovalDecision.deny);
      final res = await waiting;
      expect(res, isA<AgentApprovalAnswerRejected>());
      expect(
        (res as AgentApprovalAnswerRejected).rejection.reason,
        AgentApprovalRejection.badSignature,
      );
    });

    test('a tampered ciphertext does not open', () async {
      final h = await create();
      final info = await relay.apiFor(phone.deviceId).approval(h.approvalId);
      // a server that reports another requester device: the AAD no longer matches
      final forged = FakeApprovalRelay();
      await forged
          .apiFor(account.enroll().deviceId)
          .createApproval(
            ApprovalCreateRequest(
              approvalId: h.approvalId,
              nonce: info.nonce!,
              ciphertext: info.ciphertext!,
              expiresAt: info.expiresAt,
            ),
          );
      final svc = AgentApprovalService.withHost(
        TestApprovalHost(phone, forged),
      );
      await expectLater(
        svc.fetchRequest(h.approvalId),
        throwsA(isA<LisoSecurityException>()),
      );
    });

    test(
      'pending() lists open requests, decrypted and ready to answer',
      () async {
        await approver.setThisDeviceApprover(true);
        expect(await approver.pending(), isEmpty);
        final a = await create();
        final b = await create(action: AgentApprovalAction.exec);
        final c = await create();
        await requester.cancel(c);
        final list = await approver.pending();
        expect(list.map((i) => i.approvalId), [a.approvalId, b.approvalId]);
        expect(await approver.pendingIds(), [a.approvalId, b.approvalId]);
        expect(list.every((i) => i.isPending), isTrue);
        expect(list.first.request!.tool, 'get_secret');
        expect(list.first.requestHash, a.requestHash);
        expect(list[1].request!.action, AgentApprovalAction.exec);
        expect(relay.calls, contains('GET /v1/approvals?state=pending'));
        // Listed requests can be answered without a separate fetch.
        final waiting = requester.waitForAnswer(a);
        await approver.answer(
          a.approvalId,
          decision: AgentApprovalDecision.deny,
        );
        expect(await waiting, isA<AgentApprovalAnswered>());
        expect((await approver.pending()).map((i) => i.approvalId), [
          b.approvalId,
        ]);
        // A CLI device may not list requests.
        await expectLater(
          requester.pending(),
          throwsA(isA<LisoApiException>().having((e) => e.status, 's', 403)),
        );
      },
    );

    test('pending() skips a request that does not open', () async {
      final h = await create();
      final info = await relay.apiFor(phone.deviceId).approval(h.approvalId);
      final forged = FakeApprovalRelay()..devices.add(phone);
      await forged
          .apiFor(account.enroll().deviceId)
          .createApproval(
            ApprovalCreateRequest(
              approvalId: h.approvalId,
              nonce: info.nonce!,
              ciphertext: info.ciphertext!,
              expiresAt: info.expiresAt,
            ),
          );
      final svc = AgentApprovalService.withHost(
        TestApprovalHost(phone, forged),
      );
      expect(await svc.pending(), isEmpty);
    });

    test('long untrusted text is shortened to fit', () async {
      final h = await requester.createRequest(
        action: AgentApprovalAction.write,
        tool: 'update_item',
        profile: 'dev',
        client: const AgentApprovalClient(nameValue: 'x', version: '1'),
        reason: '𝕏' * 5000,
        detail: '\u0001' * 5000,
        hostname: 'h',
      );
      expect(h.request.reason!.runes.length, lessThanOrEqualTo(500));
      final inc = await approver.fetchRequest(h.approvalId);
      expect(inc.request!.reason, h.request.reason);
    });
  });

  group('approver set', () {
    test('set, unset and remove this and other devices', () async {
      expect(approver.approverDevices(), isEmpty);
      expect(approver.isThisDeviceApprover, isFalse);
      await approver.setThisDeviceApprover(true);
      await approver.setThisDeviceApprover(true);
      expect(approver.approverDevices().map((d) => d.deviceId), [
        phone.deviceId,
      ]);
      expect(approver.isThisDeviceApprover, isTrue);
      expect(requester.approverDevices().single.deviceId, phone.deviceId);
      await requester.removeApprover(phone.deviceId);
      expect(approver.isThisDeviceApprover, isFalse);
      expect(account.prefs.containsKey(approverDevicesPrefKey), isFalse);
      await approver.setThisDeviceApprover(true);
      await approver.setThisDeviceApprover(false);
      expect(approver.approverDevices(), isEmpty);
    });

    test('parsing skips junk and duplicates', () {
      final id = phone.deviceId;
      final list = parseApproverDevices([
        {'device_id': id, 'added_at': 5},
        {'device_id': id.toUpperCase(), 'added_at': 6},
        {'device_id': 'nope'},
        'x',
        {'added_at': 1},
      ]);
      expect(list.single.deviceId, id);
      expect(list.single.addedAt, 5);
      expect(parseApproverDevices('x'), isEmpty);
    });

    test('approverDevicesFresh syncs at most once per max age', () async {
      final host = TestApprovalHost(cli, relay);
      final svc = AgentApprovalService.withHost(host);
      await svc.approverDevicesFresh();
      await svc.approverDevicesFresh();
      expect(host.refreshes, 1);
      await svc.approverDevicesFresh(force: true);
      expect(host.refreshes, 2);
    });
  });

  group('trust this agent', () {
    test('offered: the device signs trust_seconds, capped, and the requester reads it', () async {
      await approver.setThisDeviceApprover(true);
      final h = await create(maxTrust: 28800);
      final inc = await approver.fetchRequest(h.approvalId);
      expect(inc.request!.maxTrustSeconds, 28800);
      final waiting = requester.waitForAnswer(h);
      await approver.answer(
        h.approvalId,
        decision: AgentApprovalDecision.approve,
        grantSeconds: 900,
        trustSeconds: 86400,
      );
      final v = (await waiting as AgentApprovalAnswered).verified;
      expect(v.approved, isTrue);
      expect(v.trust, const Duration(hours: 8));
      expect(
        v.grant,
        Duration.zero,
        reason: 'trust replaces the per-item grant',
      );
    });

    test('not offered (or a delete): no trust in the answer', () async {
      await approver.setThisDeviceApprover(true);
      final h = await create();
      final inc = await approver.fetchRequest(h.approvalId);
      expect(inc.request!.maxTrustSeconds, isNull);
      final waiting = requester.waitForAnswer(h);
      await approver.answer(
        h.approvalId,
        decision: AgentApprovalDecision.approve,
        trustSeconds: 3600,
      );
      expect(
        (await waiting as AgentApprovalAnswered).verified.trust,
        Duration.zero,
      );

      final d = await create(
        action: AgentApprovalAction.delete,
        maxTrust: 3600,
      );
      expect(
        (await approver.fetchRequest(d.approvalId)).request!.maxTrustSeconds,
        isNull,
      );
    });
  });

  group('server support and push', () {
    test('capability flag', () async {
      expect(await requester.serverSupportsAgentApprovals(), isTrue);
      relay.agentApprovals = false;
      expect(await requester.serverSupportsAgentApprovals(), isFalse);
    });

    test('register and unregister push', () async {
      await approver.registerPush(provider: PushProvider.socket);
      expect(relay.push[phone.deviceId]!.provider, PushProvider.socket);
      await approver.unregisterPush();
      expect(relay.push, isEmpty);
    });

    test('the Live Activity token goes with the registration', () async {
      await approver.registerPush(
        provider: PushProvider.apns,
        token: 'ab' * 32,
        env: PushEnvironment.sandbox,
        liveActivityToken: 'cd' * 40,
      );
      expect(relay.push[phone.deviceId]!.liveActivityToken, 'cd' * 40);
    });

    test('client hint: cleaned, short, plaintext name only', () {
      expect(AgentApprovalService.clientHint('Claude Code'), 'Claude Code');
      expect(
        AgentApprovalService.clientHint('  Claude\u200B\u202E  Code\n'),
        'Claude Code',
      );
      expect(AgentApprovalService.clientHint('\u200B \u0007'), isNull);
      expect(AgentApprovalService.clientHint('x' * 100)!.length, 40);
      final emoji = AgentApprovalService.clientHint('🤖' * 50)!;
      expect(emoji.runes.length, 32);
      expect(emoji.length, lessThanOrEqualTo(64));
    });

    test('socket events are forwarded', () async {
      final got = <WsServerMessage>[];
      final sub = approver.events.listen(got.add);
      approver
        ..handleSocketEvent(
          const ApprovalRequestedEvent(
            approvalId: 'a',
            expiresAt: 1,
            requesterDeviceId: 'b',
          ),
        )
        ..handleSocketEvent(const WsPong(time: 1))
        ..handleSocketEvent(
          const ApprovalClosedEvent(
            approvalId: 'a',
            outcome: AgentApprovalOutcome.approved,
            approverDeviceId: null,
          ),
        );
      await Future<void>.delayed(Duration.zero);
      await sub.cancel();
      expect(got.map((e) => e.runtimeType), [
        ApprovalRequestedEvent,
        ApprovalClosedEvent,
      ]);
    });
  });

  group('verification failures', () {
    late AgentApprovalHandle h;
    late Set<String> approvers;

    setUp(() async {
      h = await create();
      approvers = {phone.deviceId};
    });

    cr.AgentApprovalAnswerStatement statement({
      TestApprovalDevice? by,
      String? accountId,
      String? approvalId,
      String? requesterId,
      List<int>? hash,
      String decision = 'approve',
      int grant = 0,
      int pause = 0,
      int? decidedAt,
    }) => cr.AgentApprovalAnswerStatement(
      accountId: accountId ?? account.accountId,
      approvalId: approvalId ?? h.approvalId,
      requestHash: cr.toBase64Url(Uint8List.fromList(hash ?? h.requestHash)),
      requesterDeviceId: requesterId ?? cli.deviceId,
      approverDeviceId: (by ?? phone).deviceId,
      decision: decision,
      grantSeconds: grant,
      pauseSeconds: pause,
      decidedAt: decidedAt ?? DateTime.now().millisecondsSinceEpoch,
    );

    ApprovalAnswerRequest signed(
      cr.AgentApprovalAnswerStatement s, {
      TestApprovalDevice? by,
    }) {
      final d = by ?? phone;
      final sig = cr.signAgentApprovalAnswer(
        s,
        d.keys.secretKey,
        d.pqKeys.secretKey,
      );
      return ApprovalAnswerRequest(
        statement: ApprovalAnswerStatement.fromJson(s.toJson()),
        signature: cr.toBase64Url(sig.ed25519),
        pqSignature: cr.toBase64Url(sig.mldsa65),
      );
    }

    AgentApprovalVerification check(
      ApprovalAnswerRequest a, {
      Iterable<String>? set,
    }) => verifyAgentApproval(
      request: h,
      accountId: account.accountId,
      answer: a,
      devices: [for (final d in relay.devices) d.info],
      approverDeviceIds: set ?? approvers,
      identityPublicKey: account.identity.publicKey,
      pqIdentityPublicKey: account.pqIdentity.publicKey,
    );

    void rejects(AgentApprovalVerification v, AgentApprovalRejection r) {
      expect(v, isA<RejectedAgentApproval>());
      expect((v as RejectedAgentApproval).reason, r);
    }

    test('a valid answer passes', () {
      expect(check(signed(statement())), isA<VerifiedAgentApproval>());
    });

    test('wrong signature purpose', () {
      final s = statement();
      final msg = signingBytes(SignaturePurpose.auth, s.toJson());
      final sig = cr.hybridSign(
        msg,
        phone.keys.secretKey,
        phone.pqKeys.secretKey,
      );
      rejects(
        check(
          ApprovalAnswerRequest(
            statement: ApprovalAnswerStatement.fromJson(s.toJson()),
            signature: cr.toBase64Url(sig.ed25519),
            pqSignature: cr.toBase64Url(sig.mldsa65),
          ),
        ),
        AgentApprovalRejection.badSignature,
      );
    });

    test('tampered statement', () {
      final a = signed(statement(grant: 60));
      final j = a.statement.toJson()..['grant_seconds'] = 28800;
      rejects(
        check(
          ApprovalAnswerRequest(
            statement: ApprovalAnswerStatement.fromJson(j),
            signature: a.signature,
            pqSignature: a.pqSignature,
          ),
        ),
        AgentApprovalRejection.badSignature,
      );
    });

    test('only one of the two signatures valid', () {
      final a = signed(statement());
      final other = signed(statement(decision: 'deny'));
      rejects(
        check(
          ApprovalAnswerRequest(
            statement: a.statement,
            signature: a.signature,
            pqSignature: other.pqSignature,
          ),
        ),
        AgentApprovalRejection.badSignature,
      );
    });

    test('statement rules (grant on deny)', () {
      final s = statement(decision: 'deny');
      final j = s.toJson()..['grant_seconds'] = 5;
      rejects(
        check(
          ApprovalAnswerRequest(
            statement: ApprovalAnswerStatement.fromJson(j),
            signature: signed(s).signature,
            pqSignature: signed(s).pqSignature,
          ),
        ),
        AgentApprovalRejection.malformed,
      );
    });

    test('request hash mismatch', () {
      rejects(
        check(signed(statement(hash: cr.sha256(cr.utf8Bytes('other'))))),
        AgentApprovalRejection.requestHashMismatch,
      );
    });

    test('wrong approval id', () {
      rejects(
        check(signed(statement(approvalId: newUuidV7()))),
        AgentApprovalRejection.approvalIdMismatch,
      );
    });

    test('wrong account and wrong requester', () {
      rejects(
        check(signed(statement(accountId: newUuidV7()))),
        AgentApprovalRejection.accountMismatch,
      );
      rejects(
        check(signed(statement(requesterId: newUuidV7()))),
        AgentApprovalRejection.requesterMismatch,
      );
    });

    test('decided after expiry plus skew', () {
      expect(
        check(signed(statement(decidedAt: h.expiresAt + 30000))),
        isA<VerifiedAgentApproval>(),
      );
      rejects(
        check(signed(statement(decidedAt: h.expiresAt + 30001))),
        AgentApprovalRejection.expired,
      );
    });

    test('revoked approver', () {
      phone.revoke();
      rejects(check(signed(statement())), AgentApprovalRejection.deviceRevoked);
    });

    test('cli approver', () {
      final other = account.enroll(platform: DevicePlatform.cli);
      relay.devices.add(other);
      rejects(
        check(
          signed(statement(by: other), by: other),
          set: {other.deviceId},
        ),
        AgentApprovalRejection.cliDevice,
      );
    });

    test('approver not in the set', () {
      rejects(
        check(signed(statement()), set: const []),
        AgentApprovalRejection.notApprover,
      );
    });

    test('unknown device', () {
      final ghost = account.enroll();
      rejects(
        check(
          signed(statement(by: ghost), by: ghost),
          set: {ghost.deviceId},
        ),
        AgentApprovalRejection.unknownDevice,
      );
    });

    test('bad identity signature on the device statement', () {
      final mallory = TestApprovalAccount.create();
      final forged = account.enroll(signer: mallory);
      relay.devices.add(forged);
      rejects(
        check(
          signed(statement(by: forged), by: forged),
          set: {forged.deviceId},
        ),
        AgentApprovalRejection.badDeviceStatement,
      );
    });

    test('a replayed answer from an older request', () async {
      final old = signed(statement());
      final h2 = await create();
      final v = verifyAgentApproval(
        request: h2,
        accountId: account.accountId,
        answer: old,
        devices: [for (final d in relay.devices) d.info],
        approverDeviceIds: approvers,
        identityPublicKey: account.identity.publicKey,
        pqIdentityPublicKey: account.pqIdentity.publicKey,
      );
      rejects(v, AgentApprovalRejection.approvalIdMismatch);
    });

    test(
      'the service rejects a forced answer from outside the approver set',
      () async {
        relay.forceAnswer(h.approvalId, signed(statement()));
        final res = await requester.waitForAnswer(h);
        expect(res, isA<AgentApprovalAnswerRejected>());
        expect(
          (res as AgentApprovalAnswerRejected).rejection.reason,
          AgentApprovalRejection.notApprover,
        );
      },
    );
  });

  group('ApiClient approval endpoints', () {
    test('paths, methods and bodies', () async {
      final seen = <String>[];
      final info = {
        'approval_id': 'a1',
        'ciphertext': 'Y3Q',
        'nonce': 'bg',
        'requester_device_id': 'd1',
        'expires_at': 5,
        'state': 'pending',
        'created_at': 1,
      };
      final api = ApiClient(
        serverUrl: Uri.parse('https://sync.example'),
        httpClient: MockClient((r) async {
          seen.add(
            '${r.method} ${r.url.path}${r.url.hasQuery ? '?${r.url.query}' : ''}',
          );
          final body = switch (r.url.path) {
            final p when p.endsWith('/wait') => {'state': 'pending'},
            '/v1/approvals' when r.method == 'GET' => {
              'approvals': [info],
            },
            '/v1/approvals' ||
            '/v1/approvals/a1' ||
            '/v1/approvals/a1/answer' =>
              r.method == 'DELETE' ? {'ok': true} : {'approval': info},
            _ => {'ok': true},
          };
          return http.Response(
            jsonEncode(body),
            200,
            headers: {'content-type': 'application/json'},
          );
        }),
        tokenProvider: ({bool forceRefresh = false}) async => 't',
      );
      await api.createApproval(
        const ApprovalCreateRequest(
          approvalId: 'a1',
          nonce: 'bg',
          ciphertext: 'Y3Q',
          expiresAt: 5,
        ),
      );
      expect((await api.approval('a1')).state, ApprovalState.pending);
      expect((await api.pendingApprovals()).single.approvalId, 'a1');
      expect(
        (await api.waitApproval('a1', timeoutSeconds: 99)).state,
        ApprovalState.pending,
      );
      await api.cancelApproval('a1');
      await api.putDevicePush(
        'd1',
        const PushRegistrationRequest(provider: PushProvider.socket),
      );
      await api.deleteDevicePush('d1');
      expect(seen, [
        'POST /v1/approvals',
        'GET /v1/approvals/a1',
        'GET /v1/approvals?state=pending',
        'GET /v1/approvals/a1/wait?timeout=25',
        'DELETE /v1/approvals/a1',
        'PUT /v1/devices/d1/push',
        'DELETE /v1/devices/d1/push',
      ]);
    });
  });

  group('on a Liso account', () {
    test('the approver set lives in the encrypted settings record', () async {
      final liso = await openLiso();
      addTearDown(liso.close);
      await liso.createAccount(password: 'pw-12345678');
      expect(liso.approvals.isThisDeviceApprover, isFalse);
      await liso.approvals.setThisDeviceApprover(true);
      expect(liso.approvals.approverDevices().single.deviceId, liso.deviceId);
      final raw = await liso.store.record(
        liso.personalVaultId,
        LisoSingletonRecordIds.settings,
      );
      expect(raw?.ciphertext, isNotNull);
      await liso.lock();
      expect(liso.approvals.approverDevices(), isEmpty);
      await expectLater(
        liso.approvals.setThisDeviceApprover(false),
        throwsA(isA<LisoLockedException>()),
      );
    });
  });
}
