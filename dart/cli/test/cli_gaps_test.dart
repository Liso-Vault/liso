// SPDX-License-Identifier: Apache-2.0
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:liso_cli/liso_cli.dart';
import 'package:liso_sdk/liso_sdk.dart' show HibpClient, LisoKdfConfig;
import 'package:test/test.dart';

import 'support.dart';

/// CLI commands added for Bitwarden `bw` parity, output flags and `liso mcp setup|doctor`.
void main() {
  late CliHome home;
  late Directory work;
  setUp(() async {
    home = await CliHome.create();
    await home.init(password: 'pw');
    work = await Directory.systemTemp.createTemp('liso-gaps-');
  });
  tearDown(() async {
    await home.dispose();
    await work.delete(recursive: true);
  });

  Future<String> create(List<String> args) async {
    final r = await home.run(['--json', 'create', 'item', ...args]);
    expect(r.code, 0, reason: '$r');
    return r.map['id']! as String;
  }

  Future<String> folder(String name, [List<String> extra = const []]) async {
    final r = await home.run(['--json', 'create', 'folder', name, ...extra]);
    expect(r.code, 0, reason: '$r');
    return r.map['id']! as String;
  }

  group('items and folders', () {
    test('edit folder renames and re-parents; cycles are refused', () async {
      final a = await folder('A');
      final b = await folder('B');
      final r = await home.run([
        '--json',
        'edit',
        'folder',
        'A',
        '--name',
        'Alpha',
        '--parent',
        'B',
      ]);
      expect(r.code, 0, reason: '$r');
      expect(r.map['name'], 'Alpha');
      expect(r.map['parent_id'], b);
      final cyc = await home.run(['edit', 'folder', 'B', '--parent', a]);
      expect(cyc.code, ExitCodes.usage, reason: '$cyc');
      expect(
        (await home.run([
          '--json',
          'edit',
          'folder',
          'Alpha',
          '--parent',
          'none',
        ])).map['parent_id'],
        isNull,
      );
      expect(
        (await home.run(['edit', 'folder', 'nope', '--name', 'x'])).code,
        ExitCodes.notFound,
      );
    });

    test('move item to a folder and back; list trash', () async {
      await folder('Deploy');
      final id = await create([
        '--title',
        'Moving',
        '--secret',
        'password=m-1',
      ]);
      final mv = await home.run([
        '--json',
        'move',
        'item',
        'Moving',
        '--folder',
        'Deploy',
      ]);
      expect(mv.code, 0, reason: '$mv');
      final inFolder = await home.run([
        '--json',
        'list',
        'items',
        '--folder',
        'Deploy',
      ]);
      expect([for (final i in inFolder.json! as List) (i as Map)['id']], [id]);
      expect(
        (await home.run(['move', 'item', id, '--folder', 'none'])).code,
        0,
      );
      expect((await home.run(['move', 'item', id])).code, ExitCodes.usage);
      await home.run(['delete', 'item', id]);
      final trash = await home.run(['--json', 'list', 'trash']);
      expect([for (final i in trash.json! as List) (i as Map)['id']], [id]);
      expect((await home.run(['--json', 'list', 'items'])).json, isEmpty);
    });

    test('list items by url and favorite', () async {
      await create([
        '--title',
        'Shop',
        '--field',
        'website=https://shop.example.com',
        '--favorite',
      ]);
      await create([
        '--title',
        'Other',
        '--field',
        'website=https://other.test',
      ]);
      final byUrl = await home.run([
        '--json',
        'list',
        'items',
        '--url',
        'shop.example.com',
      ]);
      expect(
        [for (final i in byUrl.json! as List) (i as Map)['title']],
        ['Shop'],
      );
      final fav = await home.run(['--json', 'list', 'items', '--favorite']);
      expect(
        [for (final i in fav.json! as List) (i as Map)['title']],
        ['Shop'],
      );
    });

    test('get exposed checks a password with k-anonymity', () async {
      await create(['--title', 'Leaky', '--secret', 'password=leaky-pw']);
      final hash = HibpClient.sha1Hex('leaky-pw');
      final seen = <String>[];
      final mock = MockClient((req) async {
        seen.add(req.url.path);
        return http.Response('${hash.substring(5)}:7\r\n', 200);
      });
      final r = await home.run([
        '--json',
        'get',
        'exposed',
        'Leaky',
      ], overrides: CliOverrides(kdf: LisoKdfConfig.testing, httpClient: mock));
      expect(r.code, 0, reason: '$r');
      expect(r.map['breach_count'], 7);
      expect(r.map['exposed'], true);
      expect(seen.single, '/range/${hash.substring(0, 5)}');
      expect(r.out, isNot(contains('leaky-pw')));
    });
  });

  group('files', () {
    test('upload, list, get, rename, move, delete', () async {
      await folder('Docs');
      final src = File('${work.path}/report.txt')
        ..writeAsStringSync('file body');
      final up = await home.run([
        '--json',
        'file',
        'upload',
        src.path,
        '--folder',
        'Docs',
      ]);
      expect(up.code, 0, reason: '$up');
      expect(up.map['mime'], 'text/plain');
      expect(up.map['folder'], 'Docs');
      final id = up.map['id']! as String;
      final list = await home.run([
        '--json',
        'file',
        'list',
        '--folder',
        'Docs',
      ]);
      expect(
        [for (final f in list.json! as List) (f as Map)['name']],
        ['report.txt'],
      );
      final out = '${work.path}/out/copy.txt';
      final got = await home.run([
        '--json',
        'file',
        'get',
        'report.txt',
        '-o',
        out,
      ]);
      expect(got.code, 0, reason: '$got');
      expect(File(out).readAsStringSync(), 'file body');
      if (!Platform.isWindows) expect(File(out).statSync().mode & 0x1ff, 0x180);
      expect(
        (await home.run(['file', 'get', id, '-o', out])).code,
        ExitCodes.error,
        reason: 'no overwrite without --force',
      );
      final stdout = await home.run(['file', 'get', id, '-o', '-']);
      expect(stdout.out, 'file body');
      expect(
        (await home.run(['--json', 'file', 'rename', id, 'r2.txt']))
            .map['name'],
        'r2.txt',
      );
      expect(
        (await home.run(['--json', 'file', 'move', id, '--folder', 'none']))
            .map['folder_id'],
        isNull,
      );
      expect(
        (await home.run(['file', 'delete', id])).code,
        ExitCodes.denied,
        reason: 'needs --yes off a terminal',
      );
      expect((await home.run(['file', 'delete', id, '--yes'])).code, 0);
      expect((await home.run(['--json', 'file', 'list'])).json, isEmpty);
      final piped = await home.run(
        ['--json', 'file', 'upload', '-', '--name', 'in.txt'],
        input: ['from stdin'],
      );
      expect(piped.code, 0, reason: '$piped');
      expect((await home.run(['file', 'upload', '-'])).code, ExitCodes.usage);
    });

    test('upload --item attaches the file', () async {
      final item = await create([
        '--title',
        'Holder',
        '--secret',
        'password=h',
      ]);
      final src = File('${work.path}/a.pem')
        ..writeAsStringSync('-----BEGIN-----');
      final up = await home.run([
        '--json',
        'file',
        'upload',
        src.path,
        '--item',
        'Holder',
      ]);
      expect(up.code, 0, reason: '$up');
      expect(up.map['mime'], 'application/x-pem-file');
      final g = await home.run(['--json', 'get', 'item', item]);
      expect(jsonEncode(g.json), contains(up.map['id']! as String));
    });
  });

  test('vault member commands need a sync server and a shared vault', () async {
    final r = await home.run(['vault', 'member', 'list', 'Personal']);
    expect(r.code, ExitCodes.error, reason: '$r');
    expect(r.err, contains('local-only'));
    expect(
      (await home.run(['vault', 'member', 'invite', 'x'])).code,
      ExitCodes.usage,
    );
    expect(
      (await home.run(['vault', 'member', 'role', 'x', 'y', 'owner'])).code,
      isNot(0),
    );
  });

  group('encode, inject, run with references', () {
    test('encode and decode base64', () async {
      final e = await home.run(['encode'], input: ['{"title":"x"}']);
      expect(e.code, 0, reason: '$e');
      expect(
        utf8.decode(base64.decode(e.out.trim())),
        startsWith('{"title":"x"}'),
      );
      final d = await home.run(['encode', '--decode'], input: [e.out.trim()]);
      expect(d.out, startsWith('{"title":"x"}'));
      final u = await home.run(['encode', '--url'], input: ['??>>']);
      expect(u.out.trim(), isNot(contains('=')));
      expect(u.out.trim(), isNot(contains('+')));
    });

    test('inject fills {{ liso://... }} references into a 0600 file', () async {
      await create([
        '--title',
        'DB',
        '--field',
        'username=dbuser',
        '--secret',
        'password=db-pw-9',
      ]);
      final tpl = File('${work.path}/config.tpl')
        ..writeAsStringSync(
          'user: {{ liso://DB/username }}\npass: {{liso://DB/password}}\nkeep: {{ other }}\n',
        );
      final outFile = '${work.path}/config.yml';
      final r = await home.run(['inject', '-i', tpl.path, '-o', outFile]);
      expect(r.code, 0, reason: '$r');
      expect(
        File(outFile).readAsStringSync(),
        'user: dbuser\npass: db-pw-9\nkeep: {{ other }}\n',
      );
      if (!Platform.isWindows) {
        expect(File(outFile).statSync().mode & 0x1ff, 0x180);
      }
      expect(r.out + r.err, isNot(contains('db-pw-9')));
      expect(
        (await home.run(['inject', '-i', tpl.path, '-o', outFile])).code,
        isNot(0),
        reason: 'no overwrite',
      );
      final stdout = await home.run(
        ['inject'],
        input: ['{{ liso://DB/password }}'],
      );
      expect(stdout.out.trim(), 'db-pw-9');
      final missing = await home.run(
        ['inject'],
        input: ['{{ liso://Nope/password }}'],
      );
      expect(missing.code, ExitCodes.notFound);
    });

    test('run resolves --env and inherited liso:// references', () async {
      if (Platform.isWindows) return;
      await create([
        '--title',
        'API',
        '--secret',
        'password=api-key-1',
        '--field',
        'username=svc',
      ]);
      final r = await home.run(
        [
          'run',
          '--env',
          'KEY=liso://API/password',
          '--',
          '/bin/sh',
          '-c',
          r'test "$KEY" = api-key-1 && test "$U" = svc && echo ok',
        ],
        overrides: CliOverrides(
          kdf: LisoKdfConfig.testing,
          childEnvironment: {
            'PATH': '/usr/bin:/bin',
            'U': 'liso://API/username',
          },
        ),
      );
      expect(r.code, 0, reason: '$r');
      expect(r.out.trim(), 'ok');
      final bad = await home.run(
        ['run', '--env', 'KEY=liso://API', '--', '/bin/true'],
        overrides: CliOverrides(
          kdf: LisoKdfConfig.testing,
          childEnvironment: const {},
        ),
      );
      expect(bad.code, isNot(0));
    });
  });

  group('output flags', () {
    test('--raw prints bare values; --pretty indents JSON', () async {
      final id = await create([
        '--title',
        'Raw',
        '--secret',
        'password=raw-pw',
      ]);
      final raw = await home.run(['--raw', 'get', 'password', 'Raw']);
      expect(raw.out.trim(), 'raw-pw');
      expect(raw.err, isEmpty);
      final made = await home.run([
        '--raw',
        'create',
        'item',
        '--title',
        'R2',
        '--secret',
        'password=x',
      ]);
      expect(made.out.trim(), matches(RegExp(r'^[0-9a-f-]{36}$')));
      final pretty = await home.run(['--json', '--pretty', 'get', 'item', id]);
      expect(pretty.out, contains('\n  "'));
      final compact = await home.run(['--json', 'get', 'item', id]);
      expect(compact.out.trim(), isNot(contains('\n')));
      final gen = await home.run(['--raw', 'generate', '--length', '20']);
      expect(gen.out.trim(), hasLength(20));
    });
  });

  group('mcp profiles', () {
    test('new profiles default to first-use; flags are stored; legacy profiles act as each', () async {
      final add = await home.run([
        '--json',
        'mcp',
        'profile',
        'add',
        'bot',
        '--write',
        '--delete',
        '--files',
        '--exec',
        '--no-token',
      ]);
      expect(add.code, 0, reason: '$add');
      final show = await home.run(['--json', 'mcp', 'profile', 'show', 'bot']);
      expect(show.code, 0, reason: '$show');
      expect(show.map['approval'], 'first-use');
      expect(
        show.map['permissions'],
        containsAll(['read', 'write', 'delete', 'files', 'exec']),
      );
      expect(
        (await home.run([
          'mcp',
          'profile',
          'add',
          'x',
          '--delete',
          '--no-token',
        ])).code,
        ExitCodes.usage,
        reason: '--delete needs --write',
      );
      final none = await home.run([
        'mcp',
        'profile',
        'add',
        'trusted',
        '--approval',
        'none',
        '--no-token',
      ]);
      expect(none.err, contains('trusted'));
      // a profile saved before approval modes existed
      final legacy = McpProfile.fromJson('old', {
        'read': true,
        'write': true,
        'folders': <String>[],
      });
      expect(legacy.approval, ApprovalMode.each);
      expect(
        legacy.toJson().containsKey('approval'),
        isFalse,
        reason: 'policy hash of old profiles is unchanged',
      );
      expect(legacy.toJson().containsKey('delete'), isFalse);
      final unknown = McpProfile.fromJson('old', {'approval': 'sometimes'});
      expect(unknown.approval, ApprovalMode.each);
    });
  });

  group('mcp setup and doctor', () {
    test('prints a snippet per client', () async {
      for (final client in [
        'claude-code',
        'claude-desktop',
        'cursor',
        'vscode',
        'windsurf',
        'codex',
      ]) {
        final r = await home.run([
          '--json',
          'mcp',
          'setup',
          '--client',
          client,
          '--command',
          '/usr/local/bin/liso',
        ]);
        expect(r.code, 0, reason: '$client $r');
        final snippet = r.map['snippet']! as String;
        expect(snippet, contains('/usr/local/bin/liso'), reason: client);
        if (client == 'codex') {
          expect(snippet, contains('[mcp_servers.liso]'));
        } else if (client == 'vscode') {
          expect(jsonDecode(snippet), contains('servers'));
        } else {
          expect(jsonDecode(snippet), contains('mcpServers'));
        }
        expect(r.map['token_created'], false);
      }
      expect(
        (await home.run(['--json', 'mcp', 'setup', '--client', 'claude-code']))
            .map['claude_command'],
        contains('claude mcp add-json'),
      );
      expect((await home.run(['mcp', 'setup'])).code, ExitCodes.usage);
    });

    test('--write merges into an existing config with a backup; --create-token keeps it private', () async {
      final path = '${work.path}/cursor.json';
      File(path).writeAsStringSync(
        jsonEncode({
          'mcpServers': {
            'other': {'command': 'x'},
          },
          'theme': 'dark',
        }),
      );
      expect(
        (await home.run([
          'mcp',
          'setup',
          '--client',
          'cursor',
          '--config-path',
          path,
          '--write',
        ])).code,
        ExitCodes.denied,
        reason: 'needs --yes off a terminal',
      );
      final r = await home.run([
        '--json',
        'mcp',
        'setup',
        '--client',
        'cursor',
        '--config-path',
        path,
        '--write',
        '--yes',
        '--create-token',
        '--profile',
        'agent',
        '--approval',
        'writes',
        '--command',
        'liso',
      ]);
      expect(r.code, 0, reason: '$r');
      expect(r.map['token_created'], true);
      final backup = r.map['backup']! as String;
      expect(
        jsonDecode(File(backup).readAsStringSync()),
        containsPair('theme', 'dark'),
      );
      final merged =
          jsonDecode(File(path).readAsStringSync()) as Map<String, Object?>;
      expect(merged['theme'], 'dark');
      final servers = merged['mcpServers']! as Map<String, Object?>;
      expect(servers.keys, containsAll(['other', 'liso']));
      final env = (servers['liso']! as Map)['env']! as Map;
      expect(env['LISO_AGENT_TOKEN'], startsWith('la1.'));
      expect(r.out, isNot(contains(env['LISO_AGENT_TOKEN']! as String)));
      if (!Platform.isWindows) {
        expect(File(path).statSync().mode & 0x1ff, 0x180);
      }
      final prof = await home.run([
        '--json',
        'mcp',
        'profile',
        'show',
        'agent',
      ]);
      expect(prof.map['approval'], 'writes');
    });

    test('codex TOML: the liso section is replaced, others kept', () async {
      final path = '${work.path}/config.toml';
      File(path).writeAsStringSync(
        'model = "x"\n\n[mcp_servers.liso]\ncommand = "old"\n\n[mcp_servers.other]\ncommand = "y"\n',
      );
      final r = await home.run([
        'mcp',
        'setup',
        '--client',
        'codex',
        '--config-path',
        path,
        '--write',
        '--yes',
        '--command',
        'liso-new',
        '--token-file',
        '${work.path}/tok',
      ]);
      expect(r.code, 0, reason: '$r');
      final t = File(path).readAsStringSync();
      expect(t, contains('model = "x"'));
      expect(t, contains('[mcp_servers.other]'));
      expect(t, isNot(contains('"old"')));
      expect('[mcp_servers.liso]'.allMatches(t), hasLength(1));
      expect(t, contains('liso-new'));
      expect(t, contains('--token-file'));
    });

    test('mergeClientConfig and clientSnippet', () {
      final e = McpServerEntry(
        command: 'liso',
        args: ['mcp'],
        env: {'LISO_AGENT_TOKEN': 't'},
      );
      final vs = jsonDecode(mergeClientConfig('vscode', null, e)) as Map;
      expect((vs['servers'] as Map)['liso'], isA<Map<String, Object?>>());
      expect(() => mergeClientConfig('cursor', '[1,2]', e), throwsA(anything));
      expect(codexSection('liso', e), contains('LISO_AGENT_TOKEN = "t"'));
      expect(clientConfigPath('cursor', {'HOME': '/h'}), '/h/.cursor/mcp.json');
    });

    test('client config paths on Windows', () {
      final env = {
        'USERPROFILE': r'C:\Users\me',
        'HOME': '/c/Users/me', // Git Bash: ignored, the clients use the Windows profile
        'APPDATA': r'C:\Users\me\AppData\Roaming',
        'LOCALAPPDATA': r'C:\Users\me\AppData\Local',
      };
      String path(
        String c, {
        bool Function(String)? exists,
        List<String> Function(String)? dirs,
      }) => clientConfigPath(
        c,
        env,
        windows: true,
        exists: exists ?? (_) => false,
        listDirs: dirs ?? (_) => const [],
      );
      expect(path('claude-code'), r'C:\Users\me\.claude.json');
      expect(
        path('claude-desktop'),
        r'C:\Users\me\AppData\Roaming\Claude\claude_desktop_config.json',
      );
      expect(path('cursor'), r'C:\Users\me\.cursor\mcp.json');
      expect(
        path('windsurf'),
        r'C:\Users\me\.codeium\windsurf\mcp_config.json',
      );
      expect(path('vscode'), r'C:\Users\me\AppData\Roaming\Code\User\mcp.json');
      expect(path('codex'), r'C:\Users\me\.codex\config.toml');
      expect(
        clientConfigPath('codex', {
          ...env,
          'CODEX_HOME': r'D:\codex',
        }, windows: true),
        r'D:\codex\config.toml',
      );
      // Microsoft Store (MSIX) Claude Desktop
      const pkg = r'C:\Users\me\AppData\Local\Packages\Claude_pzs8sxrjxfjjc';
      const msix =
          '$pkg\\LocalCache\\Roaming\\Claude\\claude_desktop_config.json';
      expect(
        path(
          'claude-desktop',
          exists: (p) => p == msix,
          dirs: (_) => [r'C:\Users\me\AppData\Local\Packages\Other_1', pkg],
        ),
        msix,
      );
      // the plain file wins when both exist
      expect(
        path('claude-desktop', exists: (_) => true, dirs: (_) => [pkg]),
        r'C:\Users\me\AppData\Roaming\Claude\claude_desktop_config.json',
      );
      expect(shellQuote("it's", windows: true), "'it''s'");
      expect(shellQuote("it's", windows: false), "'it'\\''s'");
    });

    test(
      'doctor reports checks as JSON and fails without a usable token',
      () async {
        final r = await home.run(
          ['--json', 'mcp', 'doctor'],
          env: {'LISO_APPROVAL_NATIVE': '0'},
        );
        final checks = r.map['checks']! as List;
        expect(checks, isNotEmpty);
        expect([
          for (final c in checks) (c as Map)['check'],
        ], contains('account'));
        expect(r.map['ok'], r.code == 0);
        final bad = await home.run(
          ['--json', 'mcp', 'doctor'],
          env: {'LISO_AGENT_TOKEN': 'la1.bad.token'},
        );
        expect(bad.code, 1, reason: '$bad');
        expect(bad.out, isNot(contains('la1.bad.token')));
        final add = await home.run([
          '--json',
          'mcp',
          'profile',
          'add',
          'ok',
          '--approval',
          'writes',
        ]);
        final good = await home.run(
          ['--json', 'mcp', 'doctor'],
          env: {'LISO_AGENT_TOKEN': add.map['token']! as String},
        );
        final token = [for (final c in good.map['checks']! as List) c as Map]
            .firstWhere((c) => c['check'] == 'token');
        expect(token['status'], 'ok', reason: '$good');
      },
    );
  });
}
