// SPDX-License-Identifier: Apache-2.0
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:liso_cli/liso_cli.dart';
import 'package:liso_sdk/liso_sdk.dart' show LisoKdfConfig;
import 'package:test/test.dart';

import 'support.dart';

/// `liso mcp` wired through the CLI (config dir, agent tokens, profiles, audit file).
void main() {
  late CliHome home;
  setUp(() async {
    home = await CliHome.create();
    await home.init(password: 'pw');
    final r = await home.run(['create', 'item', '--title', 'Deploy key', '--secret', 'password=cli-fake-secret', '--tag', 'ci']);
    expect(r.code, 0, reason: '$r');
    await home.run(['create', 'item', '--title', 'Private', '--secret', 'password=private-fake']);
  });
  tearDown(() => home.dispose());

  Future<String> token(List<String> args) async {
    final r = await home.run(['--json', 'mcp', 'token', 'create', ...args]);
    expect(r.code, 0, reason: '$r');
    return r.map['token']! as String;
  }

  /// Runs `liso mcp` with [requests]; [onSent] runs after each request with an id was answered.
  Future<(List<Map<String, Object?>>, CliResult)> session(
    List<Map<String, Object?>> requests, {
    List<String> args = const [],
    List<Approver> approvers = const [],
    bool withSession = false,
    String? agentToken,
    Map<String, String> env = const {},
    Future<void> Function(int id)? onAnswered,
    DateTime Function()? now,
    int expectCode = 0,
  }) async {
    final input = StreamController<List<int>>();
    final output = StreamController<List<int>>();
    final lines = <Map<String, Object?>>[];
    final pending = <int, Completer<void>>{};
    output.stream.transform(utf8.decoder).transform(const LineSplitter()).listen((l) {
      final m = jsonDecode(l) as Map<String, Object?>;
      lines.add(m);
      if (m['method'] == 'elicitation/create') {
        input.add(utf8.encode('${jsonEncode({'jsonrpc': '2.0', 'id': m['id'], 'result': {'action': 'accept', 'content': {'approve': true}}})}\n'));
      }
      pending.remove(m['id'])?.complete();
    });
    final run = home.run(
      ['mcp', ...args],
      withSession: withSession,
      env: {'LISO_AGENT_TOKEN': ?agentToken, ...env},
      overrides: CliOverrides(kdf: LisoKdfConfig.testing, approvers: approvers, mcpInput: input.stream, mcpOutput: output.sink, now: now),
    );
    for (final r in requests) {
      final c = Completer<void>();
      final id = r['id'] as int?;
      if (id != null) pending[id] = c;
      input.add(utf8.encode('${jsonEncode({'jsonrpc': '2.0', ...r})}\n'));
      if (id != null) {
        await Future.any([c.future, run]).timeout(const Duration(seconds: 20));
        await onAnswered?.call(id);
      }
    }
    unawaited(input.close());
    final res = await run;
    expect(res.code, expectCode, reason: '$res');
    if (expectCode == 0) expect(res.out, isEmpty, reason: 'nothing but JSON-RPC goes to the MCP output');
    return (lines, res);
  }

  Map<String, Object?> init(int id, {bool elicitation = false}) => {
    'id': id,
    'method': 'initialize',
    'params': {
      'protocolVersion': '2025-06-18',
      'capabilities': {if (elicitation) 'elicitation': <String, Object?>{}},
      'clientInfo': {'name': 't', 'version': '1'},
    },
  };

  Map<String, Object?> call(int id, String tool, [Map<String, Object?> args = const {}]) =>
      {'id': id, 'method': 'tools/call', 'params': {'name': tool, 'arguments': args}};

  Map<String, Object?> result(List<Map<String, Object?>> out, int id) =>
      out.firstWhere((m) => m['id'] == id)['result']! as Map<String, Object?>;

  Map<String, Object?> data(List<Map<String, Object?>> out, int id) =>
      result(out, id)['structuredContent']! as Map<String, Object?>;

  String? errorCode(List<Map<String, Object?>> out, int id) =>
      (data(out, id)['error'] as Map?)?['code'] as String?;

  test('locked without an agent token; tools report it', () async {
    final (out, _) = await session([init(1), call(2, 'list_items')]);
    expect(result(out, 2)['isError'], true);
    expect(jsonEncode(out), contains('agent token'));
  });

  group('M7b: agent tokens vs human sessions', () {
    test('liso mcp refuses a `liso unlock` session key', () async {
      final (out, res) = await session([init(1), call(2, 'list_items'), call(3, 'get_secret', {'item': 'Deploy key'})],
          withSession: true, approvers: [FakeApprover()]);
      expect(errorCode(out, 2), 'locked');
      expect(errorCode(out, 3), 'locked');
      expect(res.err, contains('does not run on a `liso unlock` session key'));
      expect(jsonEncode(out), isNot(contains('cli-fake-secret')));
    });

    test('CLI commands refuse agent tokens (no approval-free `liso get password`)', () async {
      final t = await token([]);
      for (final args in [
        ['get', 'password', 'Deploy key'],
        ['list', 'items'],
        ['export', '--format', 'json', '--output', '${home.dir}/x.json'],
        ['run', '--item', 'Deploy key', '--env', 'X=password', '--', '/usr/bin/true'],
        ['mcp', 'token', 'create'],
      ]) {
        final r = await home.run(args, withSession: false, env: {'LISO_SESSION': t});
        expect(r.code, ExitCodes.denied, reason: '$args: $r');
        expect(r.out, isNot(contains('cli-fake-secret')));
      }
      final viaFlag = await home.run(['--session-file', _write(home, 't.txt', t), 'get', 'password', 'Deploy key'], withSession: false);
      expect(viaFlag.code, ExitCodes.denied);
    });

    test('profile add prints a token bound to that profile; approvals still apply', () async {
      final add = await home.run(['--json', 'mcp', 'profile', 'add', 'ci', '--tag', 'ci']);
      expect(add.code, 0, reason: '$add');
      final t = add.map['token']! as String;
      expect(t, startsWith('la1.'));
      final deny = FakeApprover(approve: false);
      final (out, _) = await session([
        init(1),
        call(2, 'list_items'),
        call(3, 'get_secret', {'item': 'Deploy key'}),
        call(4, 'get_secret', {'item': 'Private'}),
      ], agentToken: t, approvers: [deny]);
      expect(data(out, 2)['count'], 1, reason: 'the token carries the ci profile');
      expect(errorCode(out, 3), 'approval_denied');
      expect(errorCode(out, 4), 'not_found');
      final allow = FakeApprover();
      final (out2, _) = await session([init(1), call(2, 'get_secret', {'item': 'Deploy key'})], agentToken: t, approvers: [allow]);
      expect(data(out2, 2)['value'], 'cli-fake-secret');
      expect(allow.requests, hasLength(1));
      // a token for one profile cannot be used with another
      expect((await home.run(['mcp', 'profile', 'add', 'all', '--no-token'])).code, 0);
      final (_, wrong) = await session([init(1)], agentToken: t, args: ['--profile', 'all'], expectCode: ExitCodes.denied);
      expect(wrong.err, contains('profile "ci"'));
      // audit
      final v = await home.run(['--json', 'mcp', 'audit', 'verify']);
      expect(v.code, 0);
      final tail = await home.run(['mcp', 'audit', 'tail', '50']);
      expect(tail.out, isNot(contains('cli-fake-secret')));
      expect(tail.out, contains('"profile":"ci"'));
    });

    test('editing the profile (widening scope or enabling elicitation) invalidates its tokens', () async {
      final t = (await home.run(['--json', 'mcp', 'profile', 'add', 'ci', '--tag', 'ci'])).map['token']! as String;
      // the token holder edits config.json directly
      final f = File('${home.dir}/config.json');
      final cfg = jsonDecode(f.readAsStringSync()) as Map<String, Object?>;
      final prof = ((cfg['mcp']! as Map)['profiles']! as Map)['ci']! as Map;
      prof['tags'] = <String>[];
      prof['elicitation'] = true;
      f.writeAsStringSync(jsonEncode(cfg));
      final (out, res) = await session([init(1), call(2, 'list_items')], agentToken: t, approvers: [FakeApprover()]);
      expect(errorCode(out, 2), 'locked');
      expect(res.err, contains('profile changed'));
    });

    test('lock, profile remove and token revoke end tokens; a running server notices', () async {
      final t1 = await token([]);
      expect((await home.run(['mcp', 'profile', 'add', 'ci', '--tag', 'ci', '--no-token'])).code, 0);
      final t2 = await token(['--profile', 'ci']);
      final t3 = await token(['--profile', 'ci']);
      final list = await home.run(['--json', 'mcp', 'token', 'list']);
      expect(list.json, hasLength(3));
      expect(list.out, isNot(contains('la1.')), reason: 'listing never shows tokens or wrapped keys');
      expect(list.out, isNot(contains('wrapped')));

      // revoke by id while a server is running with it
      final id3 = t3.split('.')[1];
      final (out, _) = await session([init(1), call(2, 'list_items'), call(3, 'list_items')], agentToken: t3,
          onAnswered: (id) async {
        if (id == 2) expect((await home.run(['mcp', 'token', 'revoke', id3])).code, 0);
      });
      expect(result(out, 2)['isError'], false);
      expect(errorCode(out, 3), 'locked');

      expect((await home.run(['--json', 'mcp', 'profile', 'remove', 'ci'])).map['agent_tokens_revoked'], 1);
      final (o2, _) = await session([init(1), call(2, 'list_items')], agentToken: t2);
      expect(errorCode(o2, 2), 'locked');

      final (o1, _) = await session([init(1), call(2, 'list_items')], agentToken: t1);
      expect(result(o1, 2)['isError'], false);
      final lock = await home.run(['--json', 'lock']);
      expect(lock.map['agent_tokens_revoked'], 1);
      final (o3, _) = await session([init(1), call(2, 'list_items')], agentToken: t1);
      expect(errorCode(o3, 2), 'locked');
      expect(File('${home.dir}/agents.json').existsSync(), isFalse);
    });

    test('a new `liso unlock` does not end agent tokens', () async {
      final t = await token([]);
      final u = await home.run(['unlock', '--passwordenv', 'PW', '--raw'], env: {'PW': 'pw'}, withSession: false);
      expect(u.code, 0, reason: '$u');
      final (out, _) = await session([init(1), call(2, 'list_items')], agentToken: t);
      expect(result(out, 2)['isError'], false);
    });

    test('agent tokens expire', () async {
      final t = await token(['--ttl', '1h']);
      var now = DateTime.now();
      final (out, _) = await session([init(1), call(2, 'list_items'), call(3, 'list_items')], agentToken: t, now: () => now,
          onAnswered: (id) async {
        if (id == 2) now = now.add(const Duration(hours: 2));
      });
      expect(result(out, 2)['isError'], false);
      expect(errorCode(out, 3), anyOf('expired', 'locked'));
      final (o2, res) = await session([init(1), call(2, 'list_items')], agentToken: t,
          now: () => DateTime.now().add(const Duration(hours: 2)));
      expect(errorCode(o2, 2), 'locked');
      expect(res.err, contains('expired'));
      expect((await home.run(['--json', 'mcp', 'token', 'create', '--ttl', '400d'])).code, ExitCodes.usage);
    });

    test('a tampered agent slot (extended expiry) is rejected', () async {
      final t = await token(['--ttl', '1h']);
      final f = File('${home.dir}/agents.json');
      final j = jsonDecode(f.readAsStringSync()) as Map<String, Object?>;
      ((j['agents']! as List).first as Map)['expires_at'] = DateTime.now().add(const Duration(days: 999)).millisecondsSinceEpoch;
      f.writeAsStringSync(jsonEncode(j));
      final (out, res) = await session([init(1), call(2, 'list_items')], agentToken: t,
          now: () => DateTime.now().add(const Duration(hours: 2)));
      expect(errorCode(out, 2), 'locked');
      expect(res.err, contains('modified'));
    });

    test('agents.json holds no token and is 0600', () async {
      final t = await token([]);
      final text = File('${home.dir}/agents.json').readAsStringSync();
      expect(text, isNot(contains(t.split('.').last)));
      if (!Platform.isWindows) {
        expect(File('${home.dir}/agents.json').statSync().mode & 0x1ff, 0x180);
      }
    });
  });

  group('M2e: elicitation and --approve-for are profile options', () {
    test('elicitation is off unless the profile opts in', () async {
      final t = await token([]);
      final (out, _) = await session([init(1, elicitation: true), call(2, 'get_secret', {'item': 'Deploy key'})], agentToken: t);
      expect(errorCode(out, 2), 'approval_denied');
      expect(out.where((m) => m['method'] == 'elicitation/create'), isEmpty);

      final add = await home.run(['--json', 'mcp', 'profile', 'add', 'eli', '--elicitation']);
      expect(add.err, contains('warning'));
      final (o2, res) = await session([init(1, elicitation: true), call(2, 'get_secret', {'item': 'Deploy key'})],
          agentToken: add.map['token']! as String);
      expect(data(o2, 2)['value'], 'cli-fake-secret');
      expect(res.err, contains('elicitation'));
    });

    test('an old global "elicitation": true in config.json is ignored', () async {
      final t = await token([]);
      final f = File('${home.dir}/config.json');
      final cfg = jsonDecode(f.readAsStringSync()) as Map<String, Object?>;
      ((cfg['mcp']! as Map)['approvals']! as Map)['elicitation'] = true;
      f.writeAsStringSync(jsonEncode(cfg));
      final (out, _) = await session([init(1, elicitation: true), call(2, 'get_secret', {'item': 'Deploy key'})], agentToken: t);
      expect(errorCode(out, 2), 'approval_denied');
    });

    test('--approve-for needs the profile to allow it', () async {
      final t = await token([]);
      final (_, r) = await session([], agentToken: t, args: ['--approve-for', '5m'], expectCode: ExitCodes.usage);
      expect(r.err, contains('does not allow --approve-for'));
      final t2 = (await home.run(['--json', 'mcp', 'profile', 'add', 'g', '--approve-for-max', '10m'])).map['token']! as String;
      await session([], agentToken: t2, args: ['--approve-for', '5m']);
      await session([], agentToken: t2, args: ['--approve-for', '1h'], expectCode: ExitCodes.usage);
    });
  });

  test('link-app writes a private pairing key once', () async {
    final a = await home.run(['--json', 'mcp', 'link-app']);
    expect(a.code, 0, reason: '$a');
    expect(a.map['created'], true);
    expect(a.map.containsKey('key'), isFalse);
    final path = a.map['path']! as String;
    final k1 = File(path).readAsStringSync();
    if (!Platform.isWindows) expect(File(path).statSync().mode & 0x1ff, 0x180);
    final b = await home.run(['--json', 'mcp', 'link-app', '--print']);
    expect(b.map['created'], false);
    expect('${b.map['key']}\n', k1);
    final c = await home.run(['--json', 'mcp', 'link-app', '--rotate']);
    expect(c.map['created'], true);
    expect(File(path).readAsStringSync(), isNot(k1));
    expect(loadApprovalKey(path), hasLength(32));
  });

  test('unknown profile', () async {
    final r = await home.run(['mcp', '--profile', 'nope']);
    expect(r.code, ExitCodes.notFound);
    expect((await home.run(['mcp', 'token', 'create', '--profile', 'nope'])).code, ExitCodes.notFound);
  });
}

String _write(CliHome home, String name, String text) {
  final f = File('${home.dir}/$name')..writeAsStringSync('$text\n');
  return f.path;
}
