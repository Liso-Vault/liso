// SPDX-License-Identifier: AGPL-3.0-only
@TestOn('mac-os || linux')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:liso/features/agents/agent_bridge.dart';
import 'package:liso_crypto/liso_crypto.dart' as cr;

/// Plays the CLI side of the approval protocol (dart/cli DesktopIpcApprover).
Future<Map<String, Object?>?> _cliRequest(
  String socketPath,
  Uint8List key, {
  String action = 'read',
  String? itemId = 'item-1',
  bool badMac = false,
  void Function(Map<String, Object?> sent)? onSent,
}) async {
  final s = await Socket.connect(
    InternetAddress(socketPath, type: InternetAddressType.unix),
    0,
  );
  const id = 'req-1';
  const nonce = 'nonce-1';
  final mac = cr.toBase64Url(
    cr.hmacSha256(
      badMac ? Uint8List(32) : key,
      approvalRequestMacInput(id, nonce, action, itemId, 'password'),
    ),
  );
  final body = {
    'v': 1,
    'type': 'liso.approval.request',
    'request_id': id,
    'nonce': nonce,
    'action': action,
    'tool': 'get_secret',
    'profile': 'ci',
    'client': {'name': 'Claude\u202e Code', 'version': '1.0'},
    'item': {
      'id': itemId,
      'title': 'Prod DB',
      'vault_id': 'v',
      'vault': 'Personal',
      'folder': 'Deploy',
    },
    'field': 'password',
    'reason': 'deploy',
    'detail': null,
    'requested_at': 0,
    'timeout_ms': 5000,
    'mac': mac,
  };
  s.write('${jsonEncode(body)}\n');
  await s.flush();
  onSent?.call(body);
  try {
    final line = await s
        .cast<List<int>>()
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .first
        .timeout(const Duration(seconds: 5));
    return jsonDecode(line) as Map<String, Object?>;
  } on StateError {
    return null; // closed without an answer
  } finally {
    s.destroy();
  }
}

/// Plays the CLI side over the Windows loopback transport: reads the endpoint file, sends the
/// hello challenge, checks the app's key proof, then sends the same request as on the socket.
/// Returns null when the app closed without an answer, or throws when the hello failed.
Future<Map<String, Object?>?> _cliLoopbackRequest(
  String endpointFile,
  Uint8List key, {
  bool badMac = false,
  String? challenge,
}) async {
  final ep = jsonDecode(File(endpointFile).readAsStringSync()) as Map;
  final s = await Socket.connect(
    InternetAddress.loopbackIPv4,
    ep['port'] as int,
  );
  final lines = StreamIterator(
    s.cast<List<int>>().transform(utf8.decoder).transform(const LineSplitter()),
  );
  try {
    final c = challenge ?? cr.toBase64Url(cr.randomBytes(32));
    s.write(
      '${jsonEncode({'v': 1, 'type': 'liso.approval.hello', 'challenge': c})}\n',
    );
    await s.flush();
    if (!await lines.moveNext().timeout(const Duration(seconds: 5))) {
      throw StateError('no hello');
    }
    final h = jsonDecode(lines.current) as Map<String, Object?>;
    final want = cr.hmacSha256(key, approvalHelloMacInput(c));
    if (!cr.bytesEqual(cr.fromBase64Url(h['mac']! as String), want)) {
      throw StateError('bad hello');
    }
    const id = 'req-9';
    const nonce = 'nonce-9';
    final mac = cr.toBase64Url(
      cr.hmacSha256(
        badMac ? Uint8List(32) : key,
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
        'client': {'name': 'Codex', 'version': '1'},
        'item': {'id': 'item-1', 'title': 'Prod DB', 'vault': 'Personal'},
        'field': 'password',
        'reason': 'deploy',
        'timeout_ms': 5000,
        'mac': mac,
      })}\n',
    );
    await s.flush();
    if (!await lines.moveNext().timeout(const Duration(seconds: 5))) {
      return null;
    }
    return jsonDecode(lines.current) as Map<String, Object?>;
  } finally {
    s.destroy();
  }
}

void main() {
  late Directory tmp;
  late Uint8List key;

  setUpAll(cr.ready);
  setUp(() {
    // short path: Unix socket paths are limited to ~104 bytes on macOS
    tmp = Directory('/tmp').createTempSync('lag');
    key = cr.randomBytes(32);
  });
  tearDown(() => tmp.deleteSync(recursive: true));

  test(
    'socket and folder are private; an approved request gets a MACed answer',
    () async {
      final path = '${tmp.path}/run/approval.sock';
      final server = ApprovalServer(socketPath: path, key: key);
      await server.start();
      expect(FileStat.statSync(path).mode & 0x3f, 0);
      expect(FileStat.statSync('${tmp.path}/run').mode & 0x3f, 0);
      final got = Completer<PendingApproval>();
      final sub = server.changes.listen((l) {
        if (l.isNotEmpty && !got.isCompleted) got.complete(l.single);
      });
      final answer = _cliRequest(path, key);
      final p = await got.future.timeout(const Duration(seconds: 5));
      expect(p.info.tool, 'get_secret');
      expect(p.info.itemTitle, 'Prod DB');
      expect(p.info.clientName, isNot(contains('\u202e')));
      expect(p.info.grantable, isTrue);
      await server.approve(p, forAWhile: true);
      final r = (await answer)!;
      expect(r['decision'], 'approve');
      expect(r['grant_seconds'], 900);
      expect(r['request_id'], 'req-1');
      final want = cr.toBase64Url(
        cr.hmacSha256(
          key,
          approvalResponseMacInput('req-1', 'nonce-1', 'approve', 900),
        ),
      );
      expect(r['mac'], want);
      expect(server.pending, isEmpty);
      await sub.cancel();
      await server.dispose();
      expect(File(path).existsSync(), isFalse);
    },
  );

  test('deny; no grant for actions other than read and write', () async {
    final path = '${tmp.path}/a.sock';
    final server = ApprovalServer(socketPath: path, key: key);
    await server.start();
    final sub = server.changes.listen((l) {
      if (l.isEmpty) return;
      final p = l.single;
      if (p.info.action == 'delete') {
        unawaited(server.approve(p, forAWhile: true));
      } else {
        unawaited(server.deny(p));
      }
    });
    expect((await _cliRequest(path, key))!['decision'], 'deny');
    final del = (await _cliRequest(path, key, action: 'delete'))!;
    expect(del['decision'], 'approve');
    expect(del['grant_seconds'], 0);
    await sub.cancel();
    await server.dispose();
  });

  test('requests with a wrong MAC are dropped silently', () async {
    final path = '${tmp.path}/b.sock';
    final server = ApprovalServer(socketPath: path, key: key);
    await server.start();
    var seen = 0;
    final sub = server.changes.listen((l) => seen += l.length);
    expect(await _cliRequest(path, key, badMac: true), isNull);
    expect(await _cliRequest(path, key, action: 'format-disk'), isNull);
    expect(seen, 0);
    await sub.cancel();
    await server.dispose();
  });

  test('a request the CLI gave up on disappears', () async {
    final path = '${tmp.path}/c.sock';
    final server = ApprovalServer(socketPath: path, key: key);
    await server.start();
    final s = await Socket.connect(
      InternetAddress(path, type: InternetAddressType.unix),
      0,
    );
    final mac = cr.toBase64Url(
      cr.hmacSha256(key, approvalRequestMacInput('r', 'n', 'read', null, null)),
    );
    s.write(
      '${jsonEncode({'v': 1, 'type': 'liso.approval.request', 'request_id': 'r', 'nonce': 'n', 'action': 'read', 'tool': 't', 'profile': 'p', 'timeout_ms': 5000, 'mac': mac})}\n',
    );
    await s.flush();
    await server.changes.firstWhere((l) => l.isNotEmpty);
    s.destroy();
    await server.changes.firstWhere((l) => l.isEmpty);
    await server.dispose();
  });

  test('refuses to replace a regular file at the socket path', () async {
    final path = '${tmp.path}/d.sock';
    File(path).writeAsStringSync('x');
    final server = ApprovalServer(socketPath: path, key: key);
    await expectLater(server.start(), throwsA(isA<FileSystemException>()));
    await server.dispose();
  });

  test(
    'snapshot reads profiles, tokens (no keys) and the newest audit entries',
    () {
      final dir = tmp.path;
      File('$dir/config.json').writeAsStringSync(
        jsonEncode({
          'mcp': {
            'profiles': {
              'old': {'read': true, 'write': true, 'folders': <String>[]},
              'bot': {
                'read': true,
                'write': true,
                'exec': true,
                'approval': 'first-use',
                'tags': ['ci'],
              },
            },
          },
        }),
      );
      File('$dir/agents.json').writeAsStringSync(
        jsonEncode({
          'agents': [
            {
              'id': 'a1',
              'profile': 'bot',
              'policy': 'x',
              'created_at': 1,
              'expires_at': 2,
              'wrapped': 'SECRET',
            },
          ],
        }),
      );
      File('$dir/audit.jsonl').writeAsStringSync(
        [
          jsonEncode({'ts': 1, 'event': 'server_start'}),
          jsonEncode({
            'ts': 2,
            'event': 'tool_call',
            'tool': 'get_secret',
            'outcome': 'ok',
            'approver': 'policy:first-use',
          }),
          'not json',
        ].join('\n'),
      );
      final s = readCliSnapshot(dir);
      expect(s.profiles.map((p) => p.name), ['bot', 'old']);
      expect(s.profiles.first.approval, 'first-use');
      expect(s.profiles.first.permissions, ['read', 'write', 'exec']);
      expect(s.profiles.last.approval, 'each');
      expect(s.tokens.single.id, 'a1');
      expect(s.audit.first.tool, 'get_secret');
      expect(s.audit.first.approver, 'policy:first-use');
      expect(s.audit, hasLength(2));
      expect(
        () => readCliSnapshot('${tmp.path}/none'),
        throwsA(isA<FileSystemException>()),
      );
    },
  );

  test('paths and keys', () {
    expect(
      cliConfigDir({'HOME': '/Users/me/Library/Containers/app/Data'}),
      Platform.isMacOS
          ? '/Users/me/Library/Application Support/liso'
          : '/Users/me/.config/liso',
    );
    expect(cliConfigDir({'LISO_CONFIG_DIR': '/x'}), '/x');
    expect(approvalSocketPath('/c', {'LISO_APPROVAL_SOCKET': '/s'}), '/s');
    expect(parseApprovalKey(cr.toBase64Url(key)), key);
    expect(parseApprovalKey('short'), isNull);
  });

  group('Windows loopback endpoint', () {
    test(
      'private endpoint file; hello proves the key; same request and response',
      () async {
        final path = '${tmp.path}/run/approval-endpoint.json';
        final restricted = <String>[];
        final endpoint = LoopbackApprovalEndpoint(
          path,
          restrict: (p, {directory = false}) {
            restricted.add(p);
            return Process.runSync('chmod', [
                  directory ? '700' : '600',
                  p,
                ]).exitCode ==
                0;
          },
        );
        final server = ApprovalServer(endpoint: endpoint, key: key);
        await server.start();
        expect(restricted, ['${tmp.path}/run', '$path.tmp']);
        final ep = jsonDecode(File(path).readAsStringSync()) as Map;
        expect(ep['v'], 1);
        expect(ep['port'], isA<int>());
        expect(FileStat.statSync(path).mode & 0x3f, 0);
        final got = Completer<PendingApproval>();
        final sub = server.changes.listen((l) {
          if (l.isNotEmpty && !got.isCompleted) got.complete(l.single);
        });
        final answer = _cliLoopbackRequest(path, key);
        final p = await got.future.timeout(const Duration(seconds: 5));
        expect(p.info.clientName, 'Codex');
        await server.approve(p);
        final r = (await answer)!;
        expect(r['decision'], 'approve');
        expect(
          r['mac'],
          cr.toBase64Url(
            cr.hmacSha256(
              key,
              approvalResponseMacInput('req-9', 'nonce-9', 'approve', 0),
            ),
          ),
        );
        await sub.cancel();
        await server.dispose();
        expect(
          File(path).existsSync(),
          isFalse,
          reason: 'locking the app (stop) removes the endpoint',
        );
      },
    );

    test('no hello, a bad hello or a bad request MAC: dropped', () async {
      final path = '${tmp.path}/e.json';
      final server = ApprovalServer(
        endpoint: LoopbackApprovalEndpoint(
          path,
          restrict: (p, {directory = false}) => true,
        ),
        key: key,
      );
      await server.start();
      final port = (jsonDecode(File(path).readAsStringSync()) as Map)['port'];
      // a request without the hello first is not answered
      final s = await Socket.connect(InternetAddress.loopbackIPv4, port as int);
      s.write('{"v":1,"type":"liso.approval.request"}\n');
      await s.flush();
      expect(await s.isEmpty.timeout(const Duration(seconds: 5)), isTrue);
      s.destroy();
      // a malformed challenge gets no proof
      await expectLater(
        _cliLoopbackRequest(path, key, challenge: 'short'),
        throwsA(anything),
      );
      // the hello works but the request MAC is wrong: closed, nothing pending
      expect(await _cliLoopbackRequest(path, key, badMac: true), isNull);
      expect(server.pending, isEmpty);
      await server.dispose();
    });

    test('a failed ACL refuses to listen', () async {
      final server = ApprovalServer(
        endpoint: LoopbackApprovalEndpoint(
          '${tmp.path}/x/e.json',
          restrict: (p, {directory = false}) => false,
        ),
        key: key,
      );
      await expectLater(server.start(), throwsA(isA<FileSystemException>()));
      await server.dispose();
    });

    test(
      'a second instance takes over; the first does not delete its file',
      () async {
        final path = '${tmp.path}/e.json';
        LoopbackApprovalEndpoint ep() => LoopbackApprovalEndpoint(
          path,
          restrict: (p, {directory = false}) => true,
        );
        final a = ApprovalServer(endpoint: ep(), key: key);
        final b = ApprovalServer(endpoint: ep(), key: key);
        await a.start();
        await b.start();
        final port = (jsonDecode(File(path).readAsStringSync()) as Map)['port'];
        await a.dispose();
        expect(File(path).existsSync(), isTrue);
        expect(
          (jsonDecode(File(path).readAsStringSync()) as Map)['port'],
          port,
        );
        await b.dispose();
        expect(File(path).existsSync(), isFalse);
      },
    );

    test('hello lines', () {
      expect(approvalHelloLine('nope', key), isNull);
      expect(
        approvalHelloLine('{"v":1,"type":"liso.approval.hello"}', key),
        isNull,
      );
      final c = cr.toBase64Url(cr.randomBytes(32));
      final h = jsonDecode(
        approvalHelloLine(
          jsonEncode({'v': 1, 'type': 'liso.approval.hello', 'challenge': c}),
          key,
        )!,
      ) as Map;
      expect(
        h['mac'],
        cr.toBase64Url(cr.hmacSha256(key, approvalHelloMacInput(c))),
      );
    });

    test('Windows paths', () {
      final env = {
        'APPDATA': r'C:\Users\me\AppData\Roaming',
        'LOCALAPPDATA': r'C:\Users\me\AppData\Local',
      };
      expect(
        approvalDirFor(r'C:\Users\me\AppData\Roaming\liso', env, windows: true),
        r'C:\Users\me\AppData\Local\Liso',
      );
      expect(approvalDirFor(r'D:\other', env, windows: true), r'D:\other');
      expect(
        approvalSocketPath(
          r'C:\Users\me\AppData\Roaming\liso',
          env,
          windows: true,
        ),
        r'C:\Users\me\AppData\Local\Liso\run\approval-endpoint.json',
      );
      expect(approvalDirFor('/c', env, windows: false), '/c');
      final d = Directory('${tmp.path}/k')..createSync();
      File('${d.path}/approval-link.key')
          .writeAsStringSync(cr.toBase64Url(key));
      expect(readApprovalKeyFile(d.path, const {}), key);
    });
  });
}
