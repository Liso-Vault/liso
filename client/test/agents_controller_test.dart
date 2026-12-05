// SPDX-License-Identifier: AGPL-3.0-only
// AgentsController with a fake OS layer and a real Unix socket: the approval server keeps
// running while the vault is locked, a pending request survives the lock and is answered
// through the shared queue, and the server stops once no account is left.
@TestOn('mac-os || linux')
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:liso/features/agents/agent_bridge.dart';
import 'package:liso/features/agents/agents_controller.dart';
import 'package:liso/features/agents/approval_queue.dart';
import 'package:liso/state/providers.dart';
import 'package:liso_crypto/liso_crypto.dart' as cr;
import 'package:liso_sdk/liso_sdk.dart';

class _FakePlatform extends AgentsPlatform {
  _FakePlatform(this.dir, this.key);
  final String dir;
  final Uint8List key;

  @override
  Future<bool> userUnlinked() async => false;
  @override
  Future<void> setUserUnlinked(bool value) async {}
  @override
  Future<String?> restoreFolder() async => null;

  @override
  bool get supported => true;
  @override
  Map<String, String> get environment => {
    'LISO_CONFIG_DIR': dir,
    'LISO_APPROVAL_SOCKET': '$dir/a.sock',
  };
  @override
  Future<String?> readKey() async => cr.toBase64Url(key);
  @override
  Future<void> writeKey(String value) async {}
  @override
  Future<void> deleteKey() async {}
}

/// No key in the keychain yet: only the CLI's `approval-link.key` (from `liso mcp connect`).
class _UnlinkedPlatform extends _FakePlatform {
  _UnlinkedPlatform(super.dir, super.key, {this.unlinkedByUser = false});
  final bool unlinkedByUser;
  String? stored;

  @override
  Future<bool> userUnlinked() async => unlinkedByUser;
  @override
  Future<String?> readKey() async => stored;
  @override
  Future<void> writeKey(String value) async => stored = value;
}

class _FakeLisoState extends LisoStateNotifier {
  @override
  LisoState? build() => LisoState.unlocked;
  void set(LisoState s) => state = s;
}

/// Sends one CLI request; the future completes with the app's answer line (or null).
Future<Map<String, Object?>?> _cliRequest(
  String socketPath,
  Uint8List key,
) async {
  final s = await Socket.connect(
    InternetAddress(socketPath, type: InternetAddressType.unix),
    0,
  );
  const id = 'req-1';
  const nonce = 'nonce-1';
  final mac = cr.toBase64Url(
    cr.hmacSha256(
      key,
      approvalRequestMacInput(id, nonce, 'read', 'item-1', 'password'),
    ),
  );
  s.write(
    '${jsonEncode({
      'v': 1,
      'type': 'liso.approval.request',
      'request_id': id,
      'nonce': nonce,
      'action': 'read',
      'tool': 'get_secret',
      'profile': 'ci',
      'client': {'name': 'Claude Code', 'version': '1.0'},
      'item': {'id': 'item-1', 'title': 'Prod DB', 'vault': 'Personal'},
      'field': 'password',
      'reason': 'deploy',
      'timeout_ms': 30000,
      'mac': mac,
    })}\n',
  );
  await s.flush();
  try {
    final line = await s
        .cast<List<int>>()
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .first
        .timeout(const Duration(seconds: 10));
    return jsonDecode(line) as Map<String, Object?>;
  } on StateError {
    return null;
  } finally {
    s.destroy();
  }
}

Future<void> _until(bool Function() ok, {String? reason}) async {
  for (var i = 0; i < 200; i++) {
    if (ok()) return;
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
  fail('timed out: ${reason ?? ''}');
}

void main() {
  late Directory tmp;
  setUp(() => tmp = Directory('/tmp').createTempSync('lac'));
  tearDown(() => tmp.deleteSync(recursive: true));

  for (final byUser in [false, true]) {
    test(
      byUser
          ? 'no auto-link after the user unlinked on purpose'
          : 'links by itself from the key file liso mcp connect left',
      () async {
        final key = Uint8List.fromList(List.generate(32, (i) => 255 - i));
        writeApprovalKeyFile(tmp.path, key, {'LISO_CONFIG_DIR': tmp.path});
        final platform = _UnlinkedPlatform(
          tmp.path,
          key,
          unlinkedByUser: byUser,
        );
        final c = ProviderContainer(
          overrides: [
            agentsPlatformProvider.overrideWithValue(platform),
            lisoStateProvider.overrideWith(_FakeLisoState.new),
          ],
        );
        addTearDown(c.dispose);
        final sub = c.listen(agentsProvider, (_, _) {});
        addTearDown(sub.close);
        if (byUser) {
          await Future<void>.delayed(const Duration(milliseconds: 200));
          expect(c.read(agentsProvider).linked, isFalse);
          expect(platform.stored, isNull);
        } else {
          await _until(
            () => c.read(agentsProvider).listening,
            reason: 'listening',
          );
          expect(c.read(agentsProvider).linked, isTrue);
          expect(platform.stored, cr.toBase64Url(key));
        }
      },
    );
  }

  test('the approval server keeps running while locked', () async {
    final key = Uint8List.fromList(List.generate(32, (i) => i));
    final c = ProviderContainer(
      overrides: [
        agentsPlatformProvider.overrideWithValue(_FakePlatform(tmp.path, key)),
        lisoStateProvider.overrideWith(_FakeLisoState.new),
      ],
    );
    addTearDown(c.dispose);
    final sub = c.listen(agentsProvider, (_, _) {});
    addTearDown(sub.close);
    await _until(() => c.read(agentsProvider).listening, reason: 'listening');
    final sock = '${tmp.path}/a.sock';

    final reply = _cliRequest(sock, key);
    await _until(
      () => c.read(agentApprovalQueueProvider).length == 1,
      reason: 'queued',
    );
    expect(c.read(pendingAgentApprovalsProvider), 1);

    (c.read(lisoStateProvider.notifier) as _FakeLisoState).set(
      LisoState.locked,
    );
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(c.read(agentsProvider).listening, isTrue);
    expect(
      FileSystemEntity.typeSync(sock, followLinks: false),
      FileSystemEntityType.unixDomainSock,
    );
    final queued = c.read(agentApprovalQueueProvider);
    expect(queued.single.id, 'local:req-1');
    expect(queued.single.itemTitle, 'Prod DB');
    expect(queued.single.canPause, isFalse);

    // answered through the queue while locked (the sheet re-authenticates first)
    await c
        .read(agentApprovalQueueProvider.notifier)
        .answer('local:req-1', ApprovalDecision.approve, forAWhile: true);
    final r = await reply;
    expect(r?['decision'], 'approve');
    expect(r?['grant_seconds'], ApprovalServer.grantSeconds);
    final want = cr.toBase64Url(
      cr.hmacSha256(
        key,
        approvalResponseMacInput(
          'req-1',
          'nonce-1',
          'approve',
          ApprovalServer.grantSeconds,
        ),
      ),
    );
    expect(r?['mac'], want);
    expect(c.read(agentApprovalQueueProvider), isEmpty);
    expect(
      c.read(agentApprovalActivityProvider).single.outcome,
      ApprovalOutcome.approvedForAWhile,
    );

    // no account left: the server stops and removes its socket
    (c.read(lisoStateProvider.notifier) as _FakeLisoState).set(
      LisoState.noAccount,
    );
    await _until(
      () =>
          FileSystemEntity.typeSync(sock, followLinks: false) ==
          FileSystemEntityType.notFound,
      reason: 'socket removed',
    );
    expect(c.read(agentsProvider).listening, isFalse);
  });

  test('a request the CLI withdraws leaves the queue as cancelled', () async {
    final key = Uint8List.fromList(List.generate(32, (i) => 255 - i));
    final c = ProviderContainer(
      overrides: [
        agentsPlatformProvider.overrideWithValue(_FakePlatform(tmp.path, key)),
        lisoStateProvider.overrideWith(_FakeLisoState.new),
      ],
    );
    addTearDown(c.dispose);
    final sub = c.listen(agentsProvider, (_, _) {});
    addTearDown(sub.close);
    await _until(() => c.read(agentsProvider).listening);
    final s = await Socket.connect(
      InternetAddress('${tmp.path}/a.sock', type: InternetAddressType.unix),
      0,
    );
    final mac = cr.toBase64Url(
      cr.hmacSha256(
        key,
        approvalRequestMacInput('r2', 'n2', 'exec', null, null),
      ),
    );
    s.write(
      '${jsonEncode({'v': 1, 'type': 'liso.approval.request', 'request_id': 'r2', 'nonce': 'n2', 'action': 'exec', 'tool': 'run_with_secrets', 'profile': 'ci', 'timeout_ms': 30000, 'mac': mac})}\n',
    );
    await s.flush();
    await _until(() => c.read(agentApprovalQueueProvider).length == 1);
    expect(c.read(agentApprovalQueueProvider).single.dangerous, isTrue);
    s.destroy();
    await _until(() => c.read(agentApprovalQueueProvider).isEmpty);
    expect(
      c.read(agentApprovalActivityProvider).single.outcome,
      ApprovalOutcome.cancelled,
    );
  });
}
