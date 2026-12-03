// SPDX-License-Identifier: Apache-2.0
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:liso_cli/liso_cli.dart';
import 'package:liso_sdk/liso_sdk.dart' show LisoKdfConfig;
import 'package:test/test.dart';

import 'mcp_support.dart';
import 'support.dart';

const _token = 'la1.test.token-value';

class _Res {
  _Res(this.status, this.headers, this.body);
  final int status;
  final HttpHeaders headers;
  final String body;
  Map<String, Object?> get json => jsonDecode(body) as Map<String, Object?>;
  Object? get data => json['data'];
  String? get code => (json['error'] as Map?)?['code'] as String?;
  @override
  String toString() => '$status $body';
}

/// One HTTP request to the local server; [host] and [origin] override the headers.
Future<_Res> _req(
  int port,
  String method,
  String path, {
  Object? body,
  String? token = _token,
  String? host,
  String? origin,
  Map<String, String> headers = const {},
}) async {
  final c = HttpClient();
  try {
    final r = await c.openUrl(method, Uri.parse('http://127.0.0.1:$port$path'));
    if (host != null) r.headers.host = host;
    if (host != null) r.headers.port = port;
    if (origin != null) r.headers.set('origin', origin);
    if (token != null) {
      r.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
    }
    headers.forEach(r.headers.set);
    if (body != null) {
      r.headers.contentType = ContentType.json;
      r.write(jsonEncode(body));
    }
    final res = await r.close();
    return _Res(
      res.statusCode,
      res.headers,
      await res.transform(utf8.decoder).join(),
    );
  } finally {
    c.close(force: true);
  }
}

void main() {
  group('liso serve REST API', () {
    late McpFixture fx;
    late Directory tmp;
    late LisoRestServer server;
    late int port;
    late FakeApprover approver;

    Future<void> start(
      McpProfile profile, {
      Set<String> origins = const {},
    }) async {
      approver = FakeApprover();
      final tools = AgentTools(
        liso: fx.liso,
        profile: profile,
        audit: AuditLog('${tmp.path}/audit.jsonl'),
        chain: ApprovalChain([approver]),
        packs: testPacks(),
        transport: 'serve',
      );
      final guard = LocalHttpGuard(
        token: _token,
        port: 0,
        allowedOrigins: origins,
      );
      server = LisoRestServer(tools: tools, guard: guard);
      final h = await server.bind(InternetAddress.loopbackIPv4, 0);
      port = guard.port = h.port;
    }

    setUp(() async {
      fx = McpFixture();
      await fx.setUp();
      tmp = await Directory.systemTemp.createTemp('liso-serve-');
    });
    tearDown(() async {
      await server.close();
      await fx.tearDown();
      await tmp.delete(recursive: true);
    });

    test(
      'refuses a missing or wrong token, a foreign Host and web origins',
      () async {
        await start(McpProfile(name: 'p'));
        final none = await _req(port, 'GET', '/status', token: null);
        expect(none.status, 401);
        expect(none.headers.value('www-authenticate'), contains('Bearer'));
        expect(
          (await _req(port, 'GET', '/status', token: 'la1.test.wrong')).status,
          401,
        );
        final host = await _req(port, 'GET', '/status', host: 'evil.example');
        expect(host.status, 421, reason: 'DNS rebinding');
        expect(host.code, 'bad_host');
        final origin = await _req(
          port,
          'GET',
          '/status',
          origin: 'https://evil.example',
        );
        expect(origin.status, 403);
        expect(origin.code, 'bad_origin');
        final ok = await _req(port, 'GET', '/status', host: 'localhost');
        expect(ok.status, 200, reason: '$ok');
        expect(
          readAudit('${tmp.path}/audit.jsonl'),
          contains('"reason":"bad_host"'),
        );
        expect(
          readAudit('${tmp.path}/audit.jsonl'),
          isNot(contains('token-value')),
        );
      },
    );

    test('an allowed origin is accepted', () async {
      await start(McpProfile(name: 'p'), origins: {'http://localhost:3000'});
      expect(
        (await _req(
          port,
          'GET',
          '/status',
          origin: 'http://localhost:3000',
        )).status,
        200,
      );
    });

    test(
      'routes map to the same tools with the {success, data} envelope',
      () async {
        await start(
          McpProfile(name: 'p', write: true, approval: ApprovalMode.writes),
        );
        final st = await _req(port, 'GET', '/status');
        expect(st.json['success'], true);
        expect((st.data! as Map)['profile'], isA<Map<String, Object?>>());
        final list = await _req(
          port,
          'GET',
          '/list/items?folder=Deploy&limit=1',
        );
        expect(list.status, 200, reason: '$list');
        expect(((list.data! as Map)['items']! as List<Object?>), hasLength(1));
        expect(
          ((await _req(port, 'GET', '/list/trash')).data! as Map)['count'],
          1,
        );
        final sec = await _req(port, 'GET', '/object/secret/${fx.ids['db']}');
        expect((sec.data! as Map)['value'], 'db-secret-1');
        expect(
          approver.requests,
          isEmpty,
          reason: 'writes mode: reads are free',
        );
        final made = await _req(
          port,
          'POST',
          '/object/item',
          body: {'title': 'From REST', 'password': 'rest-pw'},
        );
        expect(made.status, 200, reason: '$made');
        final id = (made.data! as Map)['id']! as String;
        final upd = await _req(
          port,
          'PUT',
          '/object/item/$id',
          body: {'item': 'ignored', 'notes': 'n'},
        );
        expect(upd.status, 200, reason: '$upd');
        expect(fx.liso.items.find(id)!.item.notes, 'n');
        expect((await _req(port, 'DELETE', '/object/item/$id')).status, 200);
        expect((await _req(port, 'POST', '/restore/item/$id')).status, 200);
        final gen = await _req(port, 'GET', '/generate?length=24');
        expect(((gen.data! as Map)['value']! as String).length, 24);
        final viaTool = await _req(
          port,
          'POST',
          '/tools/list_folders',
          body: <String, Object?>{},
        );
        expect(viaTool.status, 200);
        expect(
          ((await _req(port, 'GET', '/tools')).data! as Map)['tools'],
          isNotEmpty,
        );
        expect(approver.requests.map((r) => r.action), [
          ApprovalAction.create,
          ApprovalAction.write,
          ApprovalAction.delete,
          ApprovalAction.write,
        ]);
      },
    );

    test(
      'errors map to HTTP statuses; permanent delete needs --delete',
      () async {
        await start(
          McpProfile(name: 'p', write: true, approval: ApprovalMode.none),
        );
        expect((await _req(port, 'GET', '/object/item/nope')).status, 404);
        expect((await _req(port, 'GET', '/nope')).status, 404);
        expect(
          (await _req(
            port,
            'GET',
            '/object/secret/${fx.ids['phrase']}',
          )).status,
          403,
        );
        final perm = await _req(
          port,
          'DELETE',
          '/object/item/${fx.ids['trashed']}?permanent=true',
        );
        expect(perm.status, 403);
        expect(perm.code, 'scope_denied');
        expect(fx.liso.items.find(fx.ids['trashed']!), isNotNull);
        final bad = await _req(port, 'POST', '/object/item', body: ['x']);
        expect(bad.status, 400);
      },
    );

    test('permanent delete with --delete', () async {
      await start(
        McpProfile(
          name: 'p',
          write: true,
          delete: true,
          approval: ApprovalMode.none,
        ),
      );
      final perm = await _req(
        port,
        'DELETE',
        '/object/item/${fx.ids['trashed']}?permanent=true',
      );
      expect(perm.status, 200, reason: '$perm');
      expect(fx.liso.items.find(fx.ids['trashed']!), isNull);
    });
  });

  group('liso mcp --http (Streamable HTTP)', () {
    late McpFixture fx;
    late Directory tmp;
    late McpHttpTransport transport;
    late int port;

    setUp(() async {
      fx = McpFixture();
      await fx.setUp();
      tmp = await Directory.systemTemp.createTemp('liso-mcp-http-');
      final server = LisoMcpServer(
        input: null,
        output: null,
        liso: fx.liso,
        profile: McpProfile(name: 'p', approval: ApprovalMode.none),
        audit: AuditLog('${tmp.path}/audit.jsonl'),
        approvers: const [],
        packs: testPacks(),
        transport: 'http',
      );
      final guard = LocalHttpGuard(token: _token, port: 0);
      transport = McpHttpTransport(server: server, guard: guard);
      final h = await transport.bind(InternetAddress.loopbackIPv4, 0);
      port = guard.port = h.port;
    });
    tearDown(() async {
      await transport.close();
      await fx.tearDown();
      await tmp.delete(recursive: true);
    });

    final init = {
      'jsonrpc': '2.0',
      'id': 1,
      'method': 'initialize',
      'params': {
        'protocolVersion': '2025-06-18',
        'capabilities': <String, Object?>{},
        'clientInfo': {'name': 'h', 'version': '1'},
      },
    };

    test('sessions: initialize issues an id; calls need it', () async {
      final r = await _req(port, 'POST', '/mcp', body: init);
      expect(r.status, 200, reason: '$r');
      final sid = r.headers.value('mcp-session-id');
      expect(sid, isNotNull);
      expect((r.json['result']! as Map)['protocolVersion'], '2025-06-18');
      final call = {
        'jsonrpc': '2.0',
        'id': 2,
        'method': 'tools/call',
        'params': {
          'name': 'get_secret',
          'arguments': {'item': fx.ids['db']},
        },
      };
      expect((await _req(port, 'POST', '/mcp', body: call)).status, 400);
      expect(
        (await _req(
          port,
          'POST',
          '/mcp',
          body: call,
          headers: {'mcp-session-id': 'nope'},
        )).status,
        404,
      );
      final ok = await _req(
        port,
        'POST',
        '/mcp',
        body: call,
        headers: {'mcp-session-id': sid!},
      );
      expect(ok.status, 200, reason: '$ok');
      expect(
        ((ok.json['result']! as Map)['structuredContent']! as Map)['value'],
        'db-secret-1',
      );
      final note = await _req(
        port,
        'POST',
        '/mcp',
        body: {'jsonrpc': '2.0', 'method': 'notifications/initialized'},
        headers: {'mcp-session-id': sid},
      );
      expect(note.status, 202);
      final batch = await _req(
        port,
        'POST',
        '/mcp',
        body: [
          {'jsonrpc': '2.0', 'id': 3, 'method': 'ping'},
          {'jsonrpc': '2.0', 'id': 4, 'method': 'tools/list'},
        ],
        headers: {'mcp-session-id': sid},
      );
      expect(jsonDecode(batch.body), hasLength(2));
      expect(
        (await _req(
          port,
          'GET',
          '/mcp',
          headers: {'mcp-session-id': sid},
        )).status,
        405,
      );
      expect(
        (await _req(
          port,
          'DELETE',
          '/mcp',
          headers: {'mcp-session-id': sid},
        )).status,
        204,
      );
      expect(
        (await _req(
          port,
          'POST',
          '/mcp',
          body: call,
          headers: {'mcp-session-id': sid},
        )).status,
        404,
      );
    });

    test('the same Host, Origin and token checks', () async {
      expect(
        (await _req(port, 'POST', '/mcp', body: init, token: null)).status,
        401,
      );
      expect(
        (await _req(
          port,
          'POST',
          '/mcp',
          body: init,
          host: 'attacker.test',
        )).status,
        421,
      );
      expect(
        (await _req(
          port,
          'POST',
          '/mcp',
          body: init,
          origin: 'https://attacker.test',
        )).status,
        403,
      );
      expect((await _req(port, 'POST', '/other', body: init)).status, 404);
    });
  });

  group('CLI wiring', () {
    late CliHome home;
    setUp(() async {
      home = await CliHome.create();
      await home.init(password: 'pw');
      await home.run([
        'create',
        'item',
        '--title',
        'Deploy key',
        '--secret',
        'password=cli-fake-secret',
        '--tag',
        'ci',
      ]);
    });
    tearDown(() => home.dispose());

    Future<String> profileToken(List<String> args) async {
      final add = await home.run([
        '--json',
        'mcp',
        'profile',
        'add',
        'ci',
        '--tag',
        'ci',
        ...args,
      ]);
      expect(add.code, 0, reason: '$add');
      return add.map['token']! as String;
    }

    test('liso serve needs an agent token', () async {
      final r = await home.run(['serve', '--port', '0'], withSession: true);
      expect(r.code, ExitCodes.locked, reason: '$r');
      final remote = await home.run(['serve', '--hostname', '0.0.0.0']);
      expect(remote.code, ExitCodes.usage);
    });

    test(
      'liso serve answers on the bound port with the profile scope',
      () async {
        final t = await profileToken(['--approval', 'writes']);
        final stop = Completer<void>();
        final ported = Completer<int>();
        final run = home.run(
          ['serve', '--port', '0'],
          withSession: false,
          env: {'LISO_AGENT_TOKEN': t},
          overrides: CliOverrides(
            kdf: LisoKdfConfig.testing,
            approvers: [FakeApprover()],
            serveUntil: stop.future,
            onListening: ported.complete,
          ),
        );
        final port = await Future.any([
          ported.future,
          run.then<int>((r) => throw StateError('$r')),
        ]);
        try {
          final sec = await _req(
            port,
            'GET',
            '/object/secret/Deploy%20key',
            token: t,
          );
          expect(sec.status, 200, reason: '$sec');
          expect((sec.data! as Map)['value'], 'cli-fake-secret');
          expect(
            ((await _req(port, 'GET', '/list/items', token: t)).data!
                as Map)['count'],
            1,
          );
          expect(
            (await _req(port, 'GET', '/status', token: 'la1.x.y')).status,
            401,
          );
        } finally {
          stop.complete();
        }
        final res = await run;
        expect(res.code, 0, reason: '$res');
        expect(res.err, contains('listening on http://127.0.0.1:$port'));
        expect(res.out + res.err, isNot(contains(t)));
      },
    );

    test(
      'liso mcp --http serves Streamable HTTP with the agent token',
      () async {
        final t = await profileToken(['--approval', 'none']);
        final stop = Completer<void>();
        final ported = Completer<int>();
        final run = home.run(
          ['mcp', '--http', '--port', '0'],
          withSession: false,
          env: {'LISO_AGENT_TOKEN': t},
          overrides: CliOverrides(
            kdf: LisoKdfConfig.testing,
            approvers: const [],
            serveUntil: stop.future,
            onListening: ported.complete,
          ),
        );
        final port = await Future.any([
          ported.future,
          run.then<int>((r) => throw StateError('$r')),
        ]);
        try {
          expect(
            (await _req(
              port,
              'POST',
              '/mcp',
              body: {'jsonrpc': '2.0', 'id': 1, 'method': 'ping'},
            )).status,
            401,
          );
          final r = await _req(
            port,
            'POST',
            '/mcp',
            token: t,
            body: {
              'jsonrpc': '2.0',
              'id': 1,
              'method': 'initialize',
              'params': {
                'protocolVersion': '2025-06-18',
                'capabilities': <String, Object?>{},
                'clientInfo': {'name': 'h', 'version': '1'},
              },
            },
          );
          expect(r.status, 200, reason: '$r');
          final sid = r.headers.value('mcp-session-id')!;
          final c = await _req(
            port,
            'POST',
            '/mcp',
            token: t,
            headers: {'mcp-session-id': sid},
            body: {
              'jsonrpc': '2.0',
              'id': 2,
              'method': 'tools/call',
              'params': {
                'name': 'get_secret',
                'arguments': {'item': 'Deploy key'},
              },
            },
          );
          expect(
            ((c.json['result']! as Map)['structuredContent']! as Map)['value'],
            'cli-fake-secret',
          );
        } finally {
          stop.complete();
        }
        expect((await run).code, 0);
      },
    );

    test(
      'liso mcp --http refuses a non-loopback host without --allow-remote',
      () async {
        final t = await profileToken([]);
        final r = await home.run(
          ['mcp', '--http', '--host', '0.0.0.0'],
          withSession: false,
          env: {'LISO_AGENT_TOKEN': t},
        );
        expect(r.code, ExitCodes.usage, reason: '$r');
      },
    );
  });
}
