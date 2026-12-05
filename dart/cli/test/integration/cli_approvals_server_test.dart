// SPDX-License-Identifier: Apache-2.0
// Remote agent approvals (plan §6.6) against the real sync server (`wrangler dev`, local only):
// `liso approvals test` and the RemoteApprover / ApprovalRace on a CLI machine, answered by a
// desktop device enrolled with the SDK.
@Timeout(Duration(minutes: 6))
library;

import 'dart:async';
import 'dart:io';

import 'package:liso_cli/liso_cli.dart';
import 'package:liso_contracts/liso_contracts.dart';
import 'package:liso_packs/liso_packs.dart';
import 'package:liso_sdk/liso_sdk.dart';
import 'package:test/test.dart';

import '../support.dart';
import 'server_harness.dart';

/// A local approver that answers after [delay] unless cancelled first.
class _SlowLocal implements CancellableApprover {
  _SlowLocal({this.delay = const Duration(seconds: 30)});
  final Duration delay;
  bool cancelled = false;

  @override
  String get id => 'slow-local';
  @override
  Future<bool> isAvailable() async => true;
  @override
  Future<ApprovalDecision> request(ApprovalRequest r) =>
      requestCancellable(r, ApprovalCancellation());
  @override
  Future<ApprovalDecision> requestCancellable(ApprovalRequest r, ApprovalCancellation cancel) async {
    await Future.any([Future<void>.delayed(delay), cancel.whenCancelled]);
    if (cancel.isCancelled) {
      cancelled = true;
      throw const ApproverUnavailable('cancelled');
    }
    return ApprovalDecision(approved: true, approver: id);
  }
}

Future<Liso> _openSdk(Uri server, DevicePlatform platform, String name) => Liso.open(
  LisoConfig(
    store: MemoryLocalStore(),
    keyStore: InMemorySecureKeyStore(),
    serverUrl: server,
    platform: platform,
    deviceName: name,
    kdf: LisoKdfConfig.testing,
    packs: PackRegistry.loadBundled(
      (Directory('$repoRoot/packs').listSync().whereType<Directory>().map((d) => d.path).toList()..sort()),
    ),
  ),
);

void main() {
  final skip = SyncServerHarness.unavailableReason();
  if (skip != null) {
    // ignore: avoid_print
    print('Skipping CLI approvals integration tests: $skip');
  }

  group('remote approvals: liso CLI against wrangler dev', skip: skip, () {
    late SyncServerHarness server;
    late CliHome cli; // machine A (platform cli)
    late Liso mac; // approver device
    late Liso agent; // a second CLI device (SDK) for the RemoteApprover race
    final events = <WsServerMessage>[];
    StreamSubscription<WsServerMessage>? sub;

    /// What [mac] does with the next `approval_requested`: approve, deny, or ignore.
    var mode = 'approve';
    var pauseSeconds = 0;
    final answered = <String>[];

    setUpAll(() async {
      server = await SyncServerHarness.start();
      cli = await CliHome.create();
      final r = await cli.init(
        password: 'cli approvals pw',
        extra: ['--server', server.url.toString(), '--setup-code', server.setupCode!],
      );
      final phrase = r['recovery_phrase']! as String;
      mac = await _openSdk(server.url, DevicePlatform.macos, 'approver-mac');
      await mac.recoveryLogin(recoveryPhrase: phrase);
      agent = await _openSdk(server.url, DevicePlatform.cli, 'agent-box');
      await agent.recoveryLogin(recoveryPhrase: phrase);
      await mac.approvals.setThisDeviceApprover(true);
      await mac.approvals.registerPush(provider: PushProvider.socket);
      await mac.syncNow();
      // The approver app: answers each request as it arrives over the socket.
      sub = mac.approvals.events.listen((e) async {
        events.add(e);
        if (e is! ApprovalRequestedEvent || mode == 'ignore') return;
        final inc = await mac.approvals.fetchRequest(e.approvalId);
        if (!inc.isPending) return;
        await mac.approvals.answer(
          e.approvalId,
          decision: mode == 'approve' ? AgentApprovalDecision.approve : AgentApprovalDecision.deny,
          grantSeconds: 900,
          pauseSeconds: pauseSeconds,
        );
        answered.add(e.approvalId);
      });
    });

    tearDownAll(() async {
      await sub?.cancel();
      for (final l in [mac, agent]) {
        try {
          await l.close();
        } on Object {
          // best effort
        }
      }
      if (Platform.environment['LISO_IT_LOG'] == '1') {
        // ignore: avoid_print
        print(server.recentLog);
      }
      await server.stop();
      await cli.dispose();
    });

    test('liso approvals test: the approver device answers', () async {
      mode = 'approve';
      final r = await cli.run(['--json', 'approvals', 'test', '--timeout', '30']);
      expect(r.code, 0, reason: '$r');
      expect(r.map['outcome'], 'approved');
      expect(r.map['approver_device_id'], mac.deviceId);
      expect(r.map['approver'], 'approver-mac');
      expect(r.map['approver_devices'], 1);
      expect(answered, contains(r.map['approval_id']));
    });

    test('liso approvals test: a denial still proves delivery', () async {
      mode = 'deny';
      final r = await cli.run(['--json', 'approvals', 'test', '--timeout', '30']);
      expect(r.code, 0, reason: '$r');
      expect(r.map['outcome'], 'denied');
    });

    test('liso approvals test: no answer withdraws the request', () async {
      mode = 'ignore';
      final r = await cli.run(['--json', 'approvals', 'test', '--timeout', '2']);
      expect(r.code, ExitCodes.error, reason: '$r');
      expect(r.map['outcome'], 'no_answer');
      final id = r.map['approval_id']! as String;
      await _eventually(
        () => events.whereType<ApprovalClosedEvent>().any(
          (e) => e.approvalId == id && e.outcome == AgentApprovalOutcome.cancelled,
        ),
      );
      final info = await mac.approvals.fetchRequest(id);
      expect(info.state, ApprovalState.cancelled);
    });

    RemoteApprover remote() => RemoteApprover(
      service: () => approvalServiceFor(const CliOverrides(), agent),
      scope: RemoteApproveScope.writes,
      hostname: 'agent-box',
    );

    ApprovalRequest req() => ApprovalRequest(
      action: ApprovalAction.read,
      tool: 'get_secret',
      profile: 'dev',
      clientName: 'Claude Code',
      clientVersion: '2.1',
      itemId: 'item-1',
      itemTitle: 'Mail',
      vaultId: 'vault-1',
      vaultName: 'Personal',
      field: 'password',
    );

    test('ApprovalRace: the remote device wins and the local approver is cancelled', () async {
      mode = 'approve';
      pauseSeconds = 0;
      expect(await remote().isAvailable(), isTrue);
      final local = _SlowLocal();
      final d = await ApprovalRace([local], remote: remote()).approve(req());
      expect(d.approved, isTrue);
      expect(d.approver, 'remote:${mac.deviceId}');
      expect(d.grant, const Duration(minutes: 15));
      await Future<void>.delayed(Duration.zero);
      expect(local.cancelled, isTrue);
    });

    test('ApprovalRace: a remote deny with pause pauses the profile', () async {
      mode = 'deny';
      pauseSeconds = 600;
      final pauses = MemoryApprovalPauses();
      final race = ApprovalRace([_SlowLocal()], remote: remote(), pauses: pauses);
      final d = await race.approve(req());
      expect(d.approved, isFalse);
      expect(d.pause, const Duration(minutes: 10));
      final again = await race.approve(req());
      expect(again.approved, isFalse);
      expect(again.note, contains('paused'));
      pauseSeconds = 0;
    });

    test('ApprovalRace: the local approver wins and the remote request is withdrawn', () async {
      mode = 'ignore';
      final before = events.whereType<ApprovalRequestedEvent>().length;
      final local = _SlowLocal(delay: const Duration(seconds: 2));
      final d = await ApprovalRace([local], remote: remote()).approve(req());
      expect(d.approved, isTrue);
      expect(d.approver, 'slow-local');
      await _eventually(() => events.whereType<ApprovalRequestedEvent>().length > before);
      final id = events.whereType<ApprovalRequestedEvent>().last.approvalId;
      await _eventually(
        () => events.whereType<ApprovalClosedEvent>().any(
          (e) => e.approvalId == id && e.outcome == AgentApprovalOutcome.cancelled,
        ),
        reason: 'approval_closed (cancelled) after the local win',
      );
    });
  });
}

Future<void> _eventually(bool Function() cond, {String? reason}) async {
  final end = DateTime.now().add(const Duration(seconds: 15));
  while (!cond()) {
    if (DateTime.now().isAfter(end)) throw StateError('timed out waiting${reason == null ? '' : ' for $reason'}');
    await Future<void>.delayed(const Duration(milliseconds: 50));
  }
}
