// SPDX-License-Identifier: Apache-2.0
@Timeout(Duration(minutes: 8))
library;

import 'dart:io';

import 'package:liso_cli/liso_cli.dart';
import 'package:liso_sdk/liso_sdk.dart' show LisoKdfConfig;
import 'package:test/test.dart';

import '../support.dart';
import 'server_harness.dart';

/// The CLI against the real sync server (`wrangler dev`): two config directories act as two
/// machines. Skipped when wrangler or server/sync/.dev.vars is missing.
void main() {
  final skip = SyncServerHarness.unavailableReason();
  if (skip != null) {
    // ignore: avoid_print
    print('Skipping CLI integration tests: $skip');
  }

  group('liso CLI against wrangler dev', skip: skip, () {
    late SyncServerHarness server;
    late CliHome a; // machine A: created the account
    late CliHome b; // machine B: recovery phrase login
    late String phrase;
    late String itemId;
    const pwA = 'cli integration master pw';

    setUpAll(() async {
      server = await SyncServerHarness.start();
      a = await CliHome.create();
      b = await CliHome.create();
    });

    tearDownAll(() async {
      if (Platform.environment['LISO_IT_LOG'] == '1') {
        // ignore: avoid_print
        print(server.recentLog);
      }
      await server.stop();
      await a.dispose();
      await b.dispose();
    });

    test('init on machine A with the setup code', () async {
      expect(server.setupCode, isNotNull, reason: 'SETUP_CODE missing in .dev.vars');
      final r = await a.init(password: pwA, extra: [
        '--server', server.url.toString(), '--setup-code', server.setupCode!,
      ]);
      phrase = r['recovery_phrase']! as String;
      expect(r['local_only'], false);
      final c = await a.run(['--json', 'create', 'item', '--title', 'Mail', '--field', 'username=alice', '--secret', 'password=mail-pw-1']);
      expect(c.code, 0, reason: '$c');
      itemId = c.map['id']! as String;
      final s = await a.run(['--json', 'sync']);
      expect(s.code, 0, reason: '$s');
      expect(s.map['pending_changes'], 0);
    });

    test('login with a wrong phrase fails, the right one works (machine B)', () async {
      final wrong = await b.run(['login', '--server', server.url.toString(), '--phrase-stdin'],
          input: ['abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon about']);
      expect(wrong.code, ExitCodes.authFailed, reason: '$wrong');
      final r = await b.run(['--json', 'login', '--phrase-stdin'], input: [phrase]);
      expect(r.code, 0, reason: '$r');
      b.session = r.map['session']! as String;
      expect((await b.run(['get', 'password', 'Mail'])).out.trim(), 'mail-pw-1');
      final st = await b.run(['status']);
      expect(st.map['status'], 'unlocked');
      expect(st.map['account_id'], (await a.run(['status'])).map['account_id']);
    });

    test('unlock / lock on machine B with the master password', () async {
      expect((await b.run(['lock'])).code, 0);
      expect((await b.run(['list', 'items'])).code, ExitCodes.locked);
      final u = await b.run(['unlock', '--passwordenv', 'PW', '--raw'], env: {'PW': pwA}, withSession: false);
      expect(u.code, 0, reason: '$u');
      b.session = u.out.trim();
      expect((await b.run(['--json', 'list', 'items'])).json, hasLength(1));
    });

    test('edit on B syncs to A; delete on A syncs to B', () async {
      final e = await b.run(['edit', 'item', 'Mail', '--secret', 'password=mail-pw-2', '--add-tag', 'synced']);
      expect(e.code, 0, reason: '$e');
      expect((await a.run(['sync'])).code, 0);
      expect((await a.run(['get', 'password', itemId])).out.trim(), 'mail-pw-2');
      final c = await a.run(['--json', 'create', 'item', '--title', 'Second', '--secret', 'password=s']);
      expect(c.code, 0);
      expect((await a.run(['delete', 'item', itemId])).code, 0);
      expect((await b.run(['sync'])).code, 0);
      expect((await b.run(['get', 'password', itemId])).code, ExitCodes.notFound);
      expect((await b.run(['--json', 'list', 'items', '--trash'])).json, hasLength(1));
      expect((await b.run(['get', 'password', 'Second'])).out.trim(), 's');
      expect((await a.run(['delete', 'item', itemId, '--permanent', '--yes'])).code, 0);
      expect((await b.run(['sync'])).code, 0);
      expect((await b.run(['--json', 'list', 'items', '--trash'])).json, isEmpty);
    });

    test('run -- injects a synced token into the child process only', () async {
      final c = await a.run(['create', 'item', '--template', 'liso.dev.github-token', '--title', 'gh', '--secret', 'token=fake-integration-token']);
      expect(c.code, 0, reason: '$c');
      expect((await b.run(['sync'])).code, 0);
      final r = await b.run(
        ['run', '--', 'gh-not-installed-use-recipe'],
      );
      expect(r.code, ExitCodes.notFound);
      final ok = await b.run(
        ['run', '--recipe', 'liso.cli.gh', '--', '/bin/sh', '-c', r'test "$GH_TOKEN" = fake-integration-token && test -z "$LISO_SESSION" && echo ok'],
        overrides: CliOverrides(kdf: LisoKdfConfig.testing, childEnvironment: {'PATH': '/usr/bin:/bin', 'LISO_SESSION': 'x'}),
      );
      expect(ok.code, 0, reason: '$ok');
      expect(ok.out.trim(), 'ok');
    }, skip: Platform.isWindows ? 'POSIX shell' : null);

    test('QR pairing: machine C logs in by approving from machine A', () async {
      final c = await CliHome.create();
      try {
        final cIo = QueueIo(env: {'LISO_CONFIG_DIR': c.dir, 'LISO_APPROVAL_NATIVE': '0'});
        final cRun = runLiso(['--json', 'login', '--server', server.url.toString(), '--qr', '--code-stdin'],
            io: cIo, overrides: const CliOverrides(kdf: LisoKdfConfig.testing));
        final qr = await waitFor(() => cIo.err.toString(), RegExp(r'^(\{"eph_pub_hash".*\})$', multiLine: true));
        final aIo = QueueIo(env: {'LISO_CONFIG_DIR': a.dir, 'LISO_SESSION': a.session!, 'PW': pwA, 'LISO_APPROVAL_NATIVE': '0'});
        final aRun = runLiso(['device', 'approve', qr, '--passwordenv', 'PW', '--yes'],
            io: aIo, overrides: const CliOverrides(kdf: LisoKdfConfig.testing));
        final code = await waitFor(() => aIo.err.toString(), RegExp(r'new device:\s+(\d{3} \d{3})'));
        cIo.push(code.replaceAll(' ', ''));
        expect(await aRun, 0, reason: 'approver: ${aIo.err}');
        expect(await cRun, 0, reason: 'new device: ${cIo.err}');
        final session = RegExp(r'"session":\s*"([^"]+)"').firstMatch(cIo.out.toString())!.group(1)!;
        c.session = session;
        expect((await c.run(['get', 'password', 'Second'])).out.trim(), 's');
      } finally {
        await c.dispose();
      }
    });

    test('device list, logout revokes machine B', () async {
      final d = await a.run(['--json', 'device', 'list']);
      expect(d.code, 0, reason: '$d');
      expect((d.json! as List).length, greaterThanOrEqualTo(2));
      final bId = (await b.run(['status'])).map['device_id'];
      final out = await b.run(['--json', 'logout']);
      expect(out.code, 0, reason: '$out');
      expect(out.map['device_revoked'], true);
      expect((await b.run(['status'])).map['status'], 'unauthenticated');
      final after = (await a.run(['--json', 'device', 'list'])).json! as List;
      final bRow = after.cast<Map<String, Object?>>().firstWhere((r) => r['id'] == bId);
      expect(bRow['revoked'], true);
    });
  });
}
