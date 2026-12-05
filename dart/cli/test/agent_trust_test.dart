// SPDX-License-Identifier: Apache-2.0
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:liso_cli/liso_cli.dart';
import 'package:liso_crypto/liso_crypto.dart' as cr;
import 'package:test/test.dart';

import 'support.dart';

ApprovalRequest _req(ApprovalAction a, {String item = 'item-1', String profile = 'agent'}) =>
    ApprovalRequest(action: a, tool: 'tool', profile: profile, itemId: item, itemTitle: 'T');

void main() {
  group('trust in the approval race', () {
    test('a trust answer covers reads, changes and creates; deletes still ask', () async {
      final a = FakeApprover(trust: const Duration(hours: 8));
      final race = ApprovalRace([a], trusts: MemoryAgentTrusts());
      final first = _req(ApprovalAction.read);
      expect((await race.approve(first)).approved, isTrue);
      expect(first.maxTrust, ApprovalRace.trustLimit, reason: 'trust offered');
      a.trust = null;
      expect(a.requests, hasLength(1));

      for (final act in [ApprovalAction.read, ApprovalAction.write, ApprovalAction.create]) {
        final d = await race.approve(_req(act, item: 'other'));
        expect(d.approver, 'trust', reason: act.name);
      }
      expect(a.requests, hasLength(1));

      await race.approve(_req(ApprovalAction.delete));
      await race.approve(_req(ApprovalAction.exec));
      expect(a.requests, hasLength(3), reason: 'delete and exec ask');
      expect(a.requests.last.maxTrust, isNull, reason: 'trust not offered for exec');
    });

    test('trust is per profile, capped at 24 h, and off without a store', () async {
      var now = DateTime(2026, 12, 5, 9);
      final a = FakeApprover(trust: const Duration(days: 3));
      final race = ApprovalRace([a], trusts: MemoryAgentTrusts(), now: () => now);
      await race.approve(_req(ApprovalAction.read));
      a.trust = null;
      expect((await race.approve(_req(ApprovalAction.read, profile: 'other'))).approver, 'fake');
      now = now.add(const Duration(hours: 23));
      expect((await race.approve(_req(ApprovalAction.read))).approver, 'trust');
      now = now.add(const Duration(hours: 2));
      expect((await race.approve(_req(ApprovalAction.read))).approver, 'fake', reason: 'past 24 h');

      final noStore = ApprovalRace([FakeApprover(trust: const Duration(hours: 1))]);
      final r = _req(ApprovalAction.read);
      await noStore.approve(r);
      expect(r.maxTrust, isNull);
      expect((await noStore.approve(_req(ApprovalAction.read, item: 'x'))).approver, 'fake');
    });

    test('a burst of different items while trusted asks again', () async {
      final a = FakeApprover(trust: const Duration(hours: 1));
      final race = ApprovalRace([a], trusts: MemoryAgentTrusts());
      await race.approve(_req(ApprovalAction.read, item: 'seed'));
      a.trust = null;
      for (var i = 0; i < ApprovalRace.burstDistinctReads; i++) {
        expect((await race.approve(_req(ApprovalAction.read, item: 'i$i'))).approver, 'trust');
      }
      expect((await race.approve(_req(ApprovalAction.read, item: 'i0'))).approver, 'trust', reason: 'seen item');
      expect((await race.approve(_req(ApprovalAction.read, item: 'new'))).approver, 'fake');
      for (var i = 0; i < ApprovalRace.burstCreates; i++) {
        expect((await race.approve(_req(ApprovalAction.create, item: 'c$i'))).approver, 'trust');
      }
      expect((await race.approve(_req(ApprovalAction.create, item: 'c'))).approver, 'fake');
    });
  });

  group('AgentFileTrusts (SPEC §15.12)', () {
    late Directory tmp;
    late AgentRegistry reg;
    final key = Uint8List.fromList(List.generate(32, (i) => i));
    final account = Uint8List.fromList(List.generate(16, (i) => 100 + i));
    AgentFileTrusts make({String profile = 'agent', String policy = 'p1', Uint8List? k}) =>
        AgentFileTrusts(reg, profile: profile, policyHash: policy, trustKey: k ?? key, accountId: account);

    setUp(() {
      tmp = Directory.systemTemp.createTempSync('trust');
      reg = AgentRegistry('${tmp.path}/agents.json');
    });
    tearDown(() => tmp.deleteSync(recursive: true));

    test('survives a restart; a forged, edited or foreign record is ignored', () {
      final now = DateTime.now();
      make().trust('agent', now.add(const Duration(hours: 8)), 'iPhone');
      expect(make().trustOf('agent', now)?.by, 'iPhone');
      expect(listAgentTrusts(reg).keys, ['agent']);

      expect(make(policy: 'p2').trustOf('agent', now), isNull, reason: 'profile edited');
      expect(make(k: Uint8List(32)).trustOf('agent', now), isNull, reason: 'wrong key');
      expect(make(profile: 'other').trustOf('agent', now), isNull, reason: 'other runtime');

      // A process that can write the file but not open the vault extends the trust.
      final f = File('${tmp.path}/agents.json');
      final j = jsonDecode(f.readAsStringSync()) as Map<String, Object?>;
      (((j['meta'] as Map)['trusts'] as Map)['agent'] as Map)['until'] = now.add(const Duration(hours: 20)).millisecondsSinceEpoch;
      f.writeAsStringSync(jsonEncode(j));
      expect(make().trustOf('agent', now), isNull);

      // ... or writes a whole record with a made-up MAC.
      ((j['meta'] as Map)['trusts'] as Map)['agent'] = {
        'until': now.add(const Duration(hours: 1)).millisecondsSinceEpoch,
        'by': 'x',
        'mac': cr.toBase64Url(Uint8List(32)),
      };
      f.writeAsStringSync(jsonEncode(j));
      expect(make().trustOf('agent', now), isNull);
    });

    test('a record more than 24 h ahead is ignored even with a valid MAC', () {
      final now = DateTime.now();
      make().trust('agent', now.add(const Duration(hours: 30)), 'x');
      expect(make().trustOf('agent', now), isNull);
    });

    test('revoke takes effect at once in a running server', () {
      final now = DateTime.now();
      final running = make();
      running.trust('agent', now.add(const Duration(hours: 1)), 'x');
      expect(running.trustOf('agent', now), isNotNull);
      expect(revokeAgentTrust(reg, 'agent'), 1);
      expect(running.trustOf('agent', now), isNull);
      expect(revokeAgentTrust(reg), 0);
    });
  });
}
