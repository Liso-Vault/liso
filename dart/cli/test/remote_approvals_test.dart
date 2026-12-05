// SPDX-License-Identifier: Apache-2.0
// Remote approvals (plan §6.6): the approval race, the remote approver against an in-memory
// relay, pauses, the --remote-approve scope and `liso approvals test`.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:liso_cli/liso_cli.dart';
import 'package:liso_contracts/liso_contracts.dart';
import 'package:liso_crypto/liso_crypto.dart' as cr;
import 'package:liso_sdk/liso_sdk.dart';
import 'package:liso_sdk/testing.dart';
import 'package:test/test.dart';

import 'support.dart';

ApprovalRequest _req({ApprovalAction action = ApprovalAction.read, String profile = 'dev'}) => ApprovalRequest(
  action: action,
  tool: 'get_secret',
  profile: profile,
  clientName: 'Claude Code',
  clientVersion: '2.1',
  itemId: 'item-1',
  itemTitle: 'GitHub',
  vaultId: 'vault-1',
  vaultName: 'Personal',
  field: 'password',
  reason: 'push',
);

/// A local approver that answers after [delay] and records whether it was cancelled.
class _SlowLocal implements CancellableApprover {
  _SlowLocal({this.approve = true, this.delay = const Duration(seconds: 5), this.noAnswer = false});

  final bool approve;
  final Duration delay;
  final bool noAnswer;
  bool cancelled = false;
  int asked = 0;

  @override
  String get id => 'slow-local';

  @override
  Future<bool> isAvailable() async => true;

  @override
  Future<ApprovalDecision> request(ApprovalRequest r) => requestCancellable(r, ApprovalCancellation());

  @override
  Future<ApprovalDecision> requestCancellable(ApprovalRequest r, ApprovalCancellation cancel) async {
    asked++;
    await Future.any([Future<void>.delayed(delay), cancel.whenCancelled]);
    if (cancel.isCancelled) {
      cancelled = true;
      throw const ApproverUnavailable('cancelled');
    }
    if (noAnswer) return ApprovalDecision.noAnswer(id, 'no answer');
    return approve ? ApprovalDecision(approved: true, approver: id) : ApprovalDecision.denied(id);
  }
}

class _Unavailable implements Approver {
  @override
  String get id => 'gone';
  @override
  Future<bool> isAvailable() async => false;
  @override
  Future<ApprovalDecision> request(ApprovalRequest r) => throw StateError('not asked');
}

class _ThrowsUnavailable implements Approver {
  @override
  String get id => 'flaky';
  @override
  Future<bool> isAvailable() async => true;
  @override
  Future<ApprovalDecision> request(ApprovalRequest r) async => throw const ApproverUnavailable('went away');
}

/// The user's phone: answers every new request on the relay.
class _Phone {
  _Phone(this.relay, this.svc, {this.delay = Duration.zero}) {
    _sub = relay.created.listen((id) async {
      await Future<void>.delayed(delay);
      if (!answer) return;
      try {
        final inc = await svc.fetchRequest(id);
        seen.add(inc);
        if (!inc.isPending) return;
        await svc.answer(id, decision: decision, grantSeconds: grant, pauseSeconds: pause);
      } on Object {
        // closed meanwhile
      }
    });
  }

  final FakeApprovalRelay relay;
  final AgentApprovalService svc;
  AgentApprovalDecision decision = AgentApprovalDecision.approve;
  int grant = 0;
  int pause = 0;
  Duration delay;
  bool answer = true;
  final List<AgentApprovalIncoming> seen = [];
  late final StreamSubscription<String> _sub;

  Future<void> close() => _sub.cancel();
}

void main() {
  setUpAll(cr.ready);

  late TestApprovalAccount account;
  late FakeApprovalRelay relay;
  late TestApprovalDevice cliDevice;
  late TestApprovalDevice phoneDevice;
  late AgentApprovalService cliSvc;
  late AgentApprovalService phoneSvc;
  late _Phone phone;

  setUp(() async {
    account = TestApprovalAccount.create();
    relay = FakeApprovalRelay(maxWait: const Duration(milliseconds: 100));
    cliDevice = account.enroll(platform: DevicePlatform.cli, name: 'laptop');
    phoneDevice = account.enroll(platform: DevicePlatform.ios, name: 'iPhone 14 Pro Max');
    relay.devices.addAll([cliDevice, phoneDevice]);
    cliSvc = AgentApprovalService.withHost(TestApprovalHost(cliDevice, relay))..retryDelay = const Duration(milliseconds: 20);
    phoneSvc = AgentApprovalService.withHost(TestApprovalHost(phoneDevice, relay));
    await phoneSvc.setThisDeviceApprover(true);
    phone = _Phone(relay, phoneSvc, delay: const Duration(milliseconds: 50));
  });
  tearDown(() => phone.close());

  final rejected = <String>[];
  setUp(rejected.clear);

  RemoteApprover remote({RemoteApproveScope scope = RemoteApproveScope.writes, Duration maxGrant = ApprovalRace.appGrantLimit}) =>
      RemoteApprover(
        service: () => cliSvc,
        scope: scope,
        hostname: 'build-box',
        maxGrant: maxGrant,
        onRejectedAnswer: (r, rejection) => rejected.add('${r.tool}:${rejection.reason.name}'),
      );

  /// Makes the tablet (enrolled, not an approver) answer every new request with approve.
  StreamSubscription<String> forgeFromTablet() {
    final tablet = account.enroll(platform: DevicePlatform.android);
    relay.devices.add(tablet);
    return relay.created.listen((id) async {
      final inc = await phoneSvc.fetchRequest(id);
      final s = cr.AgentApprovalAnswerStatement(
        accountId: account.accountId,
        approvalId: id,
        requestHash: cr.toBase64Url(inc.requestHash!),
        requesterDeviceId: cliDevice.deviceId,
        approverDeviceId: tablet.deviceId,
        decision: 'approve',
        grantSeconds: 0,
        pauseSeconds: 0,
        decidedAt: DateTime.now().millisecondsSinceEpoch,
      );
      final sig = cr.signAgentApprovalAnswer(s, tablet.keys.secretKey, tablet.pqKeys.secretKey);
      relay.forceAnswer(id, ApprovalAnswerRequest(
        statement: ApprovalAnswerStatement.fromJson(s.toJson()),
        signature: cr.toBase64Url(sig.ed25519),
        pqSignature: cr.toBase64Url(sig.mldsa65),
      ));
    });
  }

  group('scope', () {
    test('mapping: reads, writes (read + write), all', () {
      for (final a in ApprovalAction.values) {
        expect(RemoteApproveScope.none.covers(a), isFalse);
        expect(RemoteApproveScope.reads.covers(a), a == ApprovalAction.read);
        expect(RemoteApproveScope.writes.covers(a), a == ApprovalAction.read || a == ApprovalAction.write);
        expect(RemoteApproveScope.all.covers(a), isTrue);
      }
      expect(() => RemoteApproveScope.parse('some'), throwsFormatException);
    });

    test('out-of-scope actions stay local', () async {
      final local = FakeApprover();
      final race = ApprovalRace([local], remote: remote());
      final d = await race.approve(_req(action: ApprovalAction.create));
      expect(d.approver, 'fake');
      expect(relay.calls.where((c) => c == 'POST /v1/approvals'), isEmpty);
    });

    test('unavailable without server support or approvers', () async {
      relay.agentApprovals = false;
      expect(await remote().isAvailable(), isFalse);
      relay.agentApprovals = true;
      final r = remote();
      expect(await r.isAvailable(), isTrue);
      await phoneSvc.setThisDeviceApprover(false);
      await cliSvc.approverDevicesFresh(force: true);
      expect(await r.isAvailable(), isFalse);
      expect(await RemoteApprover(service: () => null, scope: RemoteApproveScope.all, hostname: 'h').isAvailable(), isFalse);
      expect(await remote(scope: RemoteApproveScope.none).isAvailable(), isFalse);
    });
  });

  group('remote approver', () {
    test('sends the full request and records remote:<device_id>', () async {
      phone.grant = 3600;
      final d = await remote(maxGrant: const Duration(minutes: 5)).request(_req());
      expect(d.approved, isTrue);
      expect(d.approver, 'remote:${phoneDevice.deviceId}');
      expect(d.grant, const Duration(minutes: 5));
      expect(d.deviceName, 'iPhone 14 Pro Max');
      final req = phone.seen.single.request!;
      expect(req.requester.hostname, 'build-box');
      expect(req.requester.deviceId, cliDevice.deviceId);
      expect(req.client.nameValue, 'Claude Code');
      expect(req.item!.title, 'GitHub');
      expect(req.item!.vault, 'Personal');
      expect(req.field, 'password');
      expect(req.reason, 'push');
      expect(req.profile, 'dev');
      expect(req.grantable, isTrue);
      expect(req.maxGrantSeconds, 300);
    });

    test('an answer that fails verification is ignored (no answer) and audited', () async {
      phone.answer = false;
      final sub = forgeFromTablet();
      addTearDown(sub.cancel);
      final d = await remote().request(_req());
      expect(d.approved, isFalse);
      expect(d.noAnswer, isTrue);
      expect(d.note, contains('notApprover'));
      expect(rejected, ['get_secret:notApprover']);
    });

    test('a failed post after isAvailable is no answer, not unavailable', () async {
      phone.answer = false;
      relay.createFault = () => const LisoApiException(
        status: 429,
        code: ErrorCode.rateLimited,
        wireCode: 'rate_limited',
        message: 'slow down',
      );
      final r = remote();
      expect(await r.isAvailable(), isTrue);
      final d = await r.request(_req());
      expect(d.approved, isFalse);
      expect(d.noAnswer, isTrue);
      expect(d.note, contains('HTTP 429'));
      // In the race it does not fall back to elicitation: deny by default.
      final fallback = FakeApprover();
      final race = ApprovalRace([_Unavailable()], remote: remote(), fallback: [fallback]);
      final rd = await race.approve(_req());
      expect(rd.approved, isFalse);
      expect(fallback.requests, isEmpty);
    });

    test('the device name is sanitized', () async {
      final evil = account.enroll(platform: DevicePlatform.ios, name: 'Phone\u202e\u2028\u061cX');
      relay.devices.add(evil);
      final evilSvc = AgentApprovalService.withHost(TestApprovalHost(evil, relay));
      await evilSvc.setThisDeviceApprover(true);
      await phoneSvc.setThisDeviceApprover(false);
      await cliSvc.approverDevicesFresh(force: true);
      phone.answer = false;
      final evilPhone = _Phone(relay, evilSvc)..decision = AgentApprovalDecision.deny;
      evilPhone.pause = 600;
      addTearDown(evilPhone.close);
      final race = ApprovalRace([_Unavailable()], remote: remote());
      final d = await race.approve(_req());
      expect(d.deviceName, 'Phone X');
      expect(d.note, 'denied and paused on Phone X');
      final again = await race.approve(_req());
      expect(again.approver, 'pause');
      expect(again.note, contains('paused by the user on Phone X'));
    });
  });

  group('race', () {
    test('local wins: the remote request is withdrawn', () async {
      phone.answer = false;
      final local = _SlowLocal(delay: const Duration(milliseconds: 400));
      final race = ApprovalRace([local], remote: remote());
      final d = await race.approve(_req());
      expect(d.approved, isTrue);
      expect(d.approver, 'slow-local');
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(relay.calls.where((c) => c.startsWith('DELETE /v1/approvals/')), hasLength(1));
      expect(relay.pending, 0);
    });

    test('remote wins: the local approver is cancelled', () async {
      final local = _SlowLocal(delay: const Duration(seconds: 30));
      final race = ApprovalRace([local], remote: remote());
      final d = await race.approve(_req());
      expect(d.approved, isTrue);
      expect(d.approver, 'remote:${phoneDevice.deviceId}');
      await Future<void>.delayed(Duration.zero);
      expect(local.cancelled, isTrue);
    });

    test('a remote denial is final', () async {
      phone.decision = AgentApprovalDecision.deny;
      final local = _SlowLocal(delay: const Duration(seconds: 30));
      final d = await ApprovalRace([local], remote: remote()).approve(_req());
      expect(d.approved, isFalse);
      expect(d.approver, 'remote:${phoneDevice.deviceId}');
      await Future<void>.delayed(Duration.zero);
      expect(local.cancelled, isTrue);
    });

    test('a local denial is final and withdraws the remote request', () async {
      phone.answer = false;
      final local = _SlowLocal(approve: false, delay: const Duration(milliseconds: 400));
      final d = await ApprovalRace([local], remote: remote()).approve(_req());
      expect(d.approved, isFalse);
      expect(d.approver, 'slow-local');
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(relay.pending, 0);
    });

    test('a rejected remote answer does not cancel the local prompt', () async {
      phone.answer = false;
      final sub = forgeFromTablet();
      addTearDown(sub.cancel);
      final local = _SlowLocal(delay: const Duration(milliseconds: 600));
      final d = await ApprovalRace([local], remote: remote()).approve(_req());
      expect(d.approved, isTrue);
      expect(d.approver, 'slow-local');
      expect(local.cancelled, isFalse);
      expect(rejected, ['get_secret:notApprover']);
    });

    test('a remote "Approve" stays once even with --approve-for', () async {
      phone.grant = 0;
      final race = ApprovalRace([_Unavailable()], remote: remote(maxGrant: const Duration(hours: 1)), approveFor: const Duration(hours: 1));
      expect((await race.approve(_req())).approved, isTrue);
      final again = await race.approve(_req());
      expect(again.approver, startsWith('remote:'));
      expect(relay.calls.where((c) => c == 'POST /v1/approvals'), hasLength(2));
    });

    test('a local "no answer" waits for the remote side', () async {
      phone.delay = const Duration(milliseconds: 300);
      final local = _SlowLocal(noAnswer: true, delay: const Duration(milliseconds: 10));
      final d = await ApprovalRace([local], remote: remote()).approve(_req());
      expect(d.approved, isTrue);
      expect(d.approver, startsWith('remote:'));
    });

    test('elicitation runs only when neither side is available', () async {
      final fallback = FakeApprover();
      final race = ApprovalRace([_Unavailable()], remote: remote(scope: RemoteApproveScope.none), fallback: [fallback]);
      expect((await race.approve(_req())).approver, 'fake');
      final local = FakeApprover(approve: false);
      final race2 = ApprovalRace([local], fallback: [fallback]);
      expect((await race2.approve(_req())).approver, 'fake');
      expect(fallback.requests, hasLength(1));
      expect(local.requests, hasLength(1));
    });

    test('nothing available: deny by default', () async {
      final d = await ApprovalRace([_Unavailable()]).approve(_req());
      expect(d.approved, isFalse);
      expect(d.approver, 'none');
    });

    test('a local approver that goes away hands over to the next local one', () async {
      final next = FakeApprover();
      final d = await ApprovalRace([_ThrowsUnavailable(), next]).approve(_req());
      expect(d.approver, 'fake');
    });

    test('remote grants are capped like app grants and reused', () async {
      phone.grant = 28800;
      final race = ApprovalRace([_Unavailable()], remote: remote(maxGrant: const Duration(hours: 8)));
      expect((await race.approve(_req())).approved, isTrue);
      final again = await race.approve(_req());
      expect(again.approver, 'grant');
      expect(relay.calls.where((c) => c == 'POST /v1/approvals'), hasLength(1));
    });
  });

  group('pause', () {
    late Directory dir;
    setUp(() async => dir = await Directory.systemTemp.createTemp('liso-pause-'));
    tearDown(() => dir.delete(recursive: true));

    test('deny and pause blocks the profile, survives a restart and ends', () async {
      phone
        ..decision = AgentApprovalDecision.deny
        ..pause = 3600;
      var now = DateTime.now();
      final registry = AgentRegistry('${dir.path}/agents.json');
      final race = ApprovalRace([_Unavailable()], remote: remote(), pauses: AgentFilePauses(registry), now: () => now);
      final first = await race.approve(_req());
      expect(first.approved, isFalse);
      expect(first.pause, const Duration(hours: 1));

      final local = FakeApprover();
      final again = await ApprovalRace([local], pauses: AgentFilePauses(registry), now: () => now).approve(_req());
      expect(again.approved, isFalse);
      expect(again.approver, 'pause');
      expect(again.note, contains('paused by the user on iPhone 14 Pro Max'));
      expect(local.requests, isEmpty);
      // other profiles are not paused
      expect((await ApprovalRace([local], pauses: AgentFilePauses(registry)).approve(_req(profile: 'other'))).approved, isTrue);
      final stored = jsonDecode(File(registry.path).readAsStringSync()) as Map<String, Object?>;
      expect(((stored['meta']! as Map)['pauses'] as Map).keys, ['dev']);

      now = now.add(const Duration(hours: 1, seconds: 1));
      final after = await ApprovalRace([local], pauses: AgentFilePauses(registry), now: () => now).approve(_req());
      expect(after.approved, isTrue);
    });

    test('agent slots and meta coexist', () {
      final registry = AgentRegistry('${dir.path}/agents.json');
      registry.saveMeta({'x': 1});
      expect(registry.load(), isEmpty);
      registry.save(const []);
      expect(registry.loadMeta(), {'x': 1});
      registry.saveMeta({});
      expect(File(registry.path).existsSync(), isFalse);
    });
  });

  group('profiles', () {
    test('saved without the field: none; stored only when set; not in the policy hash', () {
      final old = McpProfile.fromJson('p', {'read': true});
      expect(old.remoteApprove, RemoteApproveScope.none);
      expect(old.toJson().containsKey('remote_approve'), isFalse);
      expect(old.toDisplayJson()['remote_approve'], 'none');
      final set = old.withRemoteApprove(RemoteApproveScope.writes);
      expect(set.toJson()['remote_approve'], 'writes');
      expect(set.policyHash, old.policyHash);
      expect(McpProfile.fromJson('p', set.toJson()).remoteApprove, RemoteApproveScope.writes);
      expect(McpProfile.fromJson('p', {'remote_approve': 'bogus'}).remoteApprove, RemoteApproveScope.none);
    });

    test('profile add defaults to writes; profile set changes it and keeps tokens', () async {
      final home = await CliHome.create();
      addTearDown(home.dispose);
      await home.init();
      var r = await home.run(['--json', 'mcp', 'profile', 'add', 'dev']);
      expect(r.code, 0, reason: '$r');
      expect(r.map['remote_approve'], 'writes');
      expect(r.map['token'], isNotNull);
      r = await home.run(['--json', 'mcp', 'profile', 'add', 'loc', '--remote-approve', 'none', '--no-token']);
      expect(r.map['remote_approve'], 'none');
      r = await home.run(['--json', 'mcp', 'token', 'list']);
      final before = (r.json! as List).length;
      r = await home.run(['--json', 'mcp', 'profile', 'set', 'dev', '--remote-approve', 'reads']);
      expect(r.code, 0, reason: '$r');
      expect(r.map['remote_approve'], 'reads');
      r = await home.run(['--json', 'mcp', 'token', 'list']);
      expect((r.json! as List).length, before);
      r = await home.run(['--json', 'mcp', 'profile', 'show', 'dev']);
      expect(r.map['remote_approve'], 'reads');
      r = await home.run(['mcp', 'profile', 'set', 'dev', '--remote-approve', 'maybe']);
      expect(r.code, ExitCodes.usage);
      r = await home.run(['mcp', 'profile', 'set', 'nope', '--remote-approve', 'all']);
      expect(r.code, ExitCodes.notFound);
      final cfg = jsonDecode(File('${home.dir}/config.json').readAsStringSync()) as Map<String, Object?>;
      final profiles = (cfg['mcp']! as Map)['profiles']! as Map;
      expect((profiles['dev']! as Map)['remote_approve'], 'reads');
      expect((profiles['loc']! as Map).containsKey('remote_approve'), isFalse);
    });
  });

  group('liso approvals test', () {
    late CliHome home;
    setUp(() async {
      home = await CliHome.create();
      await home.init();
    });
    tearDown(() => home.dispose());

    CliOverrides overrides() => CliOverrides(
      kdf: LisoKdfConfig.testing,
      approvals: (_) => cliSvc,
      hostname: 'build-box',
    );

    test('reports the device that answered', () async {
      final r = await home.run(['--json', 'approvals', 'test', '--timeout', '10'], overrides: overrides());
      expect(r.code, 0, reason: '$r');
      expect(r.map['outcome'], 'approved');
      expect(r.map['approver_device_id'], phoneDevice.deviceId);
      expect(r.map['approver'], 'iPhone 14 Pro Max');
      final req = phone.seen.single.request!;
      expect(req.detail, 'Test approval from liso CLI');
      expect(req.action, AgentApprovalAction.read);
      expect(req.item, isNull);
      expect(req.grantable, isFalse);
      expect(req.requester.hostname, 'build-box');
    });

    test('a denial still proves delivery', () async {
      phone.decision = AgentApprovalDecision.deny;
      final r = await home.run(['approvals', 'test', '--timeout', '10'], overrides: overrides());
      expect(r.code, 0, reason: '$r');
      expect(r.out, contains('iPhone 14 Pro Max denied the test request'));
    });

    test('no answer, no approvers, no server support', () async {
      phone.answer = false;
      var r = await home.run(['--json', 'approvals', 'test', '--timeout', '1'], overrides: overrides());
      expect(r.code, ExitCodes.error);
      expect(r.map['outcome'], 'no_answer');
      await phoneSvc.setThisDeviceApprover(false);
      r = await home.run(['approvals', 'test'], overrides: overrides());
      expect(r.code, ExitCodes.error);
      expect(r.err, contains('no approver devices'));
      relay.agentApprovals = false;
      r = await home.run(['approvals', 'test'], overrides: overrides());
      expect(r.code, ExitCodes.error);
      expect(r.err, contains('does not relay agent approvals'));
    });

    test('local-only accounts without an override are refused', () async {
      final r = await home.run(['approvals', 'test']);
      expect(r.code, ExitCodes.error);
      expect(r.err, contains('local-only'));
    });
  });

  test('liso mcp doctor reports remote approval status', () async {
    final home = await CliHome.create();
    addTearDown(home.dispose);
    await home.init();
    final o = CliOverrides(kdf: LisoKdfConfig.testing, approvals: (_) => cliSvc);
    Map<Object?, Object?> remoteCheck(CliResult r) =>
        [for (final c in r.map['checks']! as List) c as Map].firstWhere((c) => c['check'] == 'remote-approval');

    var r = await home.run(['--json', 'mcp', 'doctor'], overrides: o);
    expect(remoteCheck(r)['status'], 'info');
    expect(remoteCheck(r)['message'], contains('off for profile "default"'));

    final add = await home.run(['--json', 'mcp', 'profile', 'add', 'dev']);
    final token = add.map['token']! as String;
    r = await home.run(['--json', 'mcp', 'doctor'], env: {'LISO_AGENT_TOKEN': token}, overrides: o);
    expect(remoteCheck(r)['status'], 'ok', reason: '$r');
    expect(remoteCheck(r)['message'], contains('allows writes'));
    expect(remoteCheck(r)['message'], contains(phoneDevice.deviceId));

    await phoneSvc.setThisDeviceApprover(false);
    r = await home.run(['--json', 'mcp', 'doctor'], env: {'LISO_AGENT_TOKEN': token}, overrides: o);
    expect(remoteCheck(r)['status'], 'warn');
    relay.agentApprovals = false;
    r = await home.run(['--json', 'mcp', 'doctor'], env: {'LISO_AGENT_TOKEN': token}, overrides: o);
    expect(remoteCheck(r)['message'], contains('old server'));
  });
}
