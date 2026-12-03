// SPDX-License-Identifier: Apache-2.0
import 'package:liso_cli/liso_cli.dart';
import 'package:test/test.dart';

import 'support.dart';

void main() {
  late CliHome home;
  setUp(() async => home = await CliHome.create());
  tearDown(() => home.dispose());

  test('--help lists every command', () async {
    final r = await home.run(['--help']);
    expect(r.code, 0);
    for (final c in [
      'login', 'logout', 'unlock', 'lock', 'sync', 'status', 'config', 'list', 'get', 'create', //
      'edit', 'delete', 'restore', 'generate', 'export', 'import', 'pack', 'run', 'device', 'mcp', 'init',
    ]) {
      expect(r.out, contains('  $c '), reason: c);
    }
  });

  test('--version', () async {
    final r = await home.run(['--version']);
    expect(r.code, 0);
    expect(r.out.trim(), lisoCliVersionLine);
    expect(r.out.trim(), startsWith('$lisoCliVersion ('));
    expect(r.out.trim(), matches(RegExp(r'^\S+ \((?:dev|[0-9a-f]{12})\)$')));
  });

  test('unknown command and missing arguments are usage errors (exit 2)', () async {
    expect((await home.run(['frobnicate'])).code, ExitCodes.usage);
    expect((await home.run(['get', 'password'])).code, ExitCodes.usage);
    expect((await home.run(['get', 'password', 'a', 'b'])).code, ExitCodes.usage);
    expect((await home.run(['generate', '--length', 'x'])).code, ExitCodes.usage);
    expect((await home.run(['export', '--format', 'xml'])).code, ExitCodes.usage);
  });

  test('--json errors are machine readable', () async {
    final r = await home.run(['--json', 'list', 'items']);
    expect(r.code, ExitCodes.notLoggedIn);
    final e = r.map['error']! as Map<String, Object?>;
    expect(e['exit_code'], ExitCodes.notLoggedIn);
    expect(e['message'], contains('not logged in'));
  });

  test('status is JSON and reports unauthenticated', () async {
    final r = await home.run(['status']);
    expect(r.code, 0);
    expect(r.map['status'], 'unauthenticated');
    expect(r.map['config_dir'], home.dir);
  });

  test('init requires a server choice', () async {
    final r = await home.run(['init', '--passwordenv', 'PW'], env: {'PW': 'x'});
    expect(r.code, ExitCodes.usage);
    expect(r.err, contains('--local-only'));
  });

  test('--nointeraction refuses to prompt', () async {
    await home.init();
    final r = await home.run(['--nointeraction', 'unlock']);
    expect(r.code, ExitCodes.usage);
    expect(r.err, contains('--nointeraction'));
  });

  group('generate', () {
    test('password classes', () async {
      final r = await home.run(['generate', '-n', '--length', '12']);
      expect(r.code, 0);
      expect(r.out.trim(), matches(RegExp(r'^[0-9]{12}$')));
      final r2 = await home.run(['generate', '-ul', '--length', '30']);
      expect(r2.out.trim(), matches(RegExp(r'^[A-Za-z]{30}$')));
    });

    test('passphrase and pin', () async {
      final r = await home.run(['--json', 'generate', '--passphrase', '--words', '5', '--separator', '_']);
      expect(r.code, 0, reason: '$r');
      expect((r.map['value']! as String).split('_'), hasLength(5));
      expect(r.map['mode'], 'passphrase');
      final p = await home.run(['generate', '--pin', '--length', '8']);
      expect(p.out.trim(), matches(RegExp(r'^[0-9]{8}$')));
    });

    test('pack policy', () async {
      final r = await home.run(['--json', 'generate', '--policy', 'liso.policy.passphrase']);
      expect(r.code, 0, reason: '$r');
      expect(r.map['mode'], 'passphrase');
    });
  });

  test('parseDuration', () {
    expect(parseDuration('30s'), const Duration(seconds: 30));
    expect(parseDuration('15m'), const Duration(minutes: 15));
    expect(parseDuration('8h'), const Duration(hours: 8));
    expect(parseDuration('2d'), const Duration(days: 2));
    expect(parseDuration('45'), const Duration(seconds: 45));
    expect(() => parseDuration('soon'), throwsFormatException);
  });

  test('mcp profile add/list/show/remove', () async {
    var r = await home.run([
      'mcp', 'profile', 'add', 'ci', '--vault', 'Personal', '--folder', 'Deploy', '--tag', 'ci', //
      '--no-read', '--write', '--ttl', '2h',
    ]);
    expect(r.code, 0, reason: '$r');
    r = await home.run(['--json', 'mcp', 'profile', 'show', 'ci']);
    expect(r.map['vaults'], ['Personal']);
    expect(r.map['folders'], ['Deploy']);
    expect(r.map['tags'], ['ci']);
    expect(r.map['read'], false);
    expect(r.map['write'], true);
    expect(r.map['ttl_seconds'], 7200);
    expect((await home.run(['mcp', 'profile', 'add', 'ci'])).code, ExitCodes.error);
    expect((await home.run(['mcp', 'profile', 'add', 'bad name'])).code, ExitCodes.usage);
    r = await home.run(['--json', 'mcp', 'profile', 'list']);
    expect(r.json, hasLength(1));
    expect((await home.run(['mcp', 'profile', 'remove', 'ci'])).code, 0);
    expect((await home.run(['mcp', 'profile', 'show', 'ci'])).code, ExitCodes.notFound);
  });

  test('mcp --approve-for is capped', () async {
    final r = await home.run(['mcp', '--approve-for', '9h']);
    expect(r.code, ExitCodes.usage);
  });

  test('init/login refuse when logged in and leave the server setting alone', () async {
    await home.init();
    final r = await home.run(['init', '--server', 'https://other.example.test', '--passwordenv', 'PW'], env: {'PW': 'x'});
    expect(r.code, ExitCodes.error);
    expect((await home.run(['login', '--server', 'https://other.example.test'])).code, ExitCodes.error);
    expect((await home.run(['--json', 'config', 'show'])).map['local_only'], true);
    expect((await home.run(['config', 'server', 'https://x.example.test'])).code, ExitCodes.error);
  });

  test('config server', () async {
    expect((await home.run(['config', 'server', 'ftp://x'])).code, ExitCodes.usage);
    expect((await home.run(['config', 'server', 'https://sync.example.test'])).code, 0);
    var r = await home.run(['--json', 'config', 'show']);
    expect(r.map['server'], 'https://sync.example.test');
    expect((await home.run(['config', 'server', 'local-only'])).code, 0);
    r = await home.run(['--json', 'config', 'show']);
    expect(r.map['local_only'], true);
  });
}
