// SPDX-License-Identifier: Apache-2.0
@Timeout(Duration(minutes: 8))
library;

import 'package:liso_cli/liso_cli.dart';
import 'package:test/test.dart';

import '../support.dart';
import 'server_harness.dart';

/// `liso account move` between two real servers: a self-hosted source and a target with open
/// registration standing in for Liso Cloud. Machine B follows the move with `account follow`.
void main() {
  final skip = SyncServerHarness.unavailableReason();

  group('liso account move against wrangler dev', skip: skip, () {
    late SyncServerHarness source;
    late SyncServerHarness target;
    late CliHome a;
    late CliHome b;

    setUpAll(() async {
      source = await SyncServerHarness.start();
      target = await SyncServerHarness.start(vars: {'REGISTRATION_MODE': 'open'});
      a = await CliHome.create();
      b = await CliHome.create();
    });

    tearDownAll(() async {
      await source.stop();
      await target.stop();
      await a.dispose();
      await b.dispose();
    });

    test('move, follow, status and remove the old copy', () async {
      final init = await a.init(extra: ['--server', source.url.toString(), '--setup-code', source.setupCode!]);
      final phrase = init['recovery_phrase']! as String;
      expect((await a.run(['create', 'item', '--title', 'Mail', '--secret', 'password=pw-1'])).code, 0);
      expect((await a.run(['sync'])).code, 0);

      final login = await b.run(['--json', 'login', '--server', source.url.toString(), '--phrase-stdin'],
          input: [phrase]);
      expect(login.code, 0, reason: '$login');
      b.session = login.map['session']! as String;

      final to = target.url.toString();
      final moved = await a.run(['--json', 'account', 'move', '--to', to, '--phrase-stdin', '--yes'],
          input: [phrase]);
      expect(moved.code, 0, reason: '$moved');
      expect(moved.map['server_url'], to);
      expect(moved.err, contains('Copying records'));
      expect((await a.run(['status'])).map['server_url'], to);
      expect((await a.run(['get', 'password', 'Mail'])).out.trim(), 'pw-1');

      final st = await a.run(['--json', 'account', 'move-status']);
      expect(st.code, 0, reason: '$st');
      expect((st.map['move']! as Map)['phase'], 'done');
      expect(st.map['devices_left_behind'], hasLength(1));

      // B finds the move (synced settings pref or the old server's signed notice).
      final bs = await b.run(['--json', 'account', 'move-status']);
      expect((bs.map['notice']! as Map)['to_server'], to, reason: '$bs');
      final f = await b.run(['--json', 'account', 'follow', '--yes']);
      expect(f.code, 0, reason: '$f');
      expect(f.map['server_url'], to);
      expect((await b.run(['get', 'password', 'Mail'])).out.trim(), 'pw-1');
      expect((await b.run(['account', 'follow', '--yes'])).code, ExitCodes.notFound);

      final left = await a.run(['--json', 'account', 'move-status']);
      expect(left.map['devices_left_behind'], isEmpty);
      final rm = await a.run(['--json', 'account', 'remove-old-copy', '--yes', '--delete-shared-vaults']);
      expect(rm.code, 0, reason: '$rm');
      expect(rm.map['removed'], true);
      expect((await a.run(['--json', 'account', 'move-status'])).map['move'], isNull);
      expect((await a.run(['sync'])).code, 0);
    });
  });
}
