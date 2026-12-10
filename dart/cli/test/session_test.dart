// SPDX-License-Identifier: Apache-2.0
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:liso_cli/liso_cli.dart';
import 'package:liso_crypto/liso_crypto.dart' as cr;
import 'package:liso_sdk/liso_sdk.dart' show LisoKdfConfig;
import 'package:test/test.dart';

import 'support.dart';

void main() {
  setUpAll(cr.ready);

  test('session key encoding round trip', () {
    final k = cr.randomBytes(32);
    final s = encodeSessionKey(k);
    expect(s, startsWith('ls1.'));
    expect(decodeSessionKey(s), k);
    expect(decodeSessionKey(' $s\n'), k);
    expect(decodeSessionKey('ls1.abc'), isNull);
    expect(decodeSessionKey(base64.encode(k)), isNull);
    expect(decodeSessionKey(null), isNull);
    expect(() => encodeSessionKey(Uint8List(16)), throwsArgumentError);
  });

  group('sessions (local-only account)', () {
    late CliHome home;
    late Map<String, Object?> created;
    setUp(() async {
      home = await CliHome.create();
      created = await home.init(password: 'master pw 1');
    });
    tearDown(() => home.dispose());

    test('init prints phrase and a working session', () async {
      expect(cr.validateMnemonic(created['recovery_phrase']! as String), isTrue);
      final st = await home.run(['status']);
      expect(st.map['status'], 'unlocked');
      final r = await home.run(['--json', 'list', 'vaults']);
      expect(r.code, 0, reason: '$r');
      expect(r.json, hasLength(1));
    });

    test('no session or a wrong session is locked (exit 4)', () async {
      expect((await home.run(['list', 'items'], withSession: false)).code, ExitCodes.locked);
      final wrong = encodeSessionKey(cr.randomBytes(32));
      final r = await home.run(['list', 'items'], env: {'LISO_SESSION': wrong});
      expect(r.code, ExitCodes.locked);
      expect((await home.run(['list', 'items'], env: {'LISO_SESSION': 'garbage'})).code, ExitCodes.locked);
      final st = await home.run(['status'], env: {'LISO_SESSION': wrong});
      expect(st.map['status'], 'locked');
    });

    test('--session overrides the environment (with a warning); --session-file and --session -', () async {
      final good = home.session!;
      final r = await home.run(['--session', good, 'list', 'items'], withSession: false);
      expect(r.code, 0, reason: '$r');
      expect(r.err, contains('warning: --session puts the session key in the process list'));
      final f = File('${home.dir}/s.txt')..writeAsStringSync('$good\n');
      final viaFile = await home.run(['--session-file', f.path, 'list', 'items'], withSession: false);
      expect(viaFile.code, 0, reason: '$viaFile');
      expect(viaFile.err, isNot(contains('warning')));
      final viaStdin = await home.run(['--session', '-', 'list', 'items'], withSession: false, input: [good]);
      expect(viaStdin.code, 0, reason: '$viaStdin');
      expect(viaStdin.err, isNot(contains('warning')));
      expect((await home.run(['--session', good, '--session-file', f.path, 'status'], withSession: false)).code, ExitCodes.usage);
    });

    test('sessions end after the absolute lifetime (default 12h) and remove the slot', () async {
      final later = DateTime.now().add(const Duration(hours: 13));
      // keep it "used" so only the absolute limit applies
      expect((await home.run(['config', 'session', '--idle', '0'])).code, 0);
      final r = await home.run(['list', 'items'], overrides: CliOverrides(kdf: LisoKdfConfig.testing, now: () => later));
      expect(r.code, ExitCodes.locked);
      expect(r.err, contains('session expired'));
      // the wrapped AMK is gone: the key no longer works even with the clock back
      expect((await home.run(['list', 'items'])).code, ExitCodes.locked);
      expect((await home.run(['status'])).map['session_active'], false);
    });

    test('idle sessions end; use keeps them alive; limits are configurable', () async {
      var now = DateTime.now();
      final o = CliOverrides(kdf: LisoKdfConfig.testing, now: () => now);
      expect((await home.run(['--json', 'config', 'session', '--idle', '30m'])).map['idle_seconds'], 1800);
      for (var i = 0; i < 3; i++) {
        now = now.add(const Duration(minutes: 20));
        expect((await home.run(['list', 'items'], overrides: o)).code, 0, reason: 'used every 20 minutes');
      }
      final st = await home.run(['status'], overrides: o);
      expect(st.map['session_expires_at'], isNotNull);
      now = now.add(const Duration(minutes: 31));
      final r = await home.run(['list', 'items'], overrides: o);
      expect(r.code, ExitCodes.locked);
      expect(r.err, contains('idle'));
      // 0 turns the absolute limit off
      final u = await home.run(['unlock', '--passwordenv', 'PW', '--raw'], env: {'PW': 'master pw 1'}, withSession: false, overrides: o);
      home.session = u.out.trim();
      expect((await home.run(['config', 'session', '--absolute', '0', '--idle', '0'])).code, 0);
      now = now.add(const Duration(days: 30));
      expect((await home.run(['list', 'items'], overrides: o)).code, 0);
    });

    test('a session slot without matching metadata is refused', () async {
      File('${home.dir}/session.json').deleteSync();
      expect((await home.run(['list', 'items'])).code, ExitCodes.locked);
    });

    test('lock ends the session; unlock issues a new one and ends the old one', () async {
      final first = home.session!;
      expect((await home.run(['lock'])).code, 0);
      expect((await home.run(['list', 'items'])).code, ExitCodes.locked);
      expect((await home.run(['status'])).map['session_active'], false);

      final bad = await home.run(['unlock', '--passwordenv', 'PW', '--raw'], env: {'PW': 'nope'}, withSession: false);
      expect(bad.code, ExitCodes.authFailed);
      expect(bad.err, isNot(contains('nope')));

      final u = await home.run(['unlock', '--passwordenv', 'PW', '--raw'], env: {'PW': 'master pw 1'}, withSession: false);
      expect(u.code, 0, reason: '$u');
      final second = u.out.trim();
      expect(decodeSessionKey(second), isNotNull);
      expect(second, isNot(first));
      expect((await home.run(['list', 'items'], env: {'LISO_SESSION': second})).code, 0);
      expect((await home.run(['list', 'items'], env: {'LISO_SESSION': first})).code, ExitCodes.locked);

      final again = await home.run(['unlock', '--passwordenv', 'PW', '--raw'], env: {'PW': 'master pw 1'}, withSession: false);
      expect((await home.run(['list', 'items'], env: {'LISO_SESSION': second})).code, ExitCodes.locked);
      expect((await home.run(['list', 'items'], env: {'LISO_SESSION': again.out.trim()})).code, 0);
    });

    test('password file and prompt', () async {
      final f = File('${home.dir}/pw.txt')..writeAsStringSync('master pw 1\n');
      final r = await home.run(['unlock', '--passwordfile', f.path, '--raw'], withSession: false);
      expect(r.code, 0, reason: '$r');
      final p = await home.run(['unlock', '--raw'], input: ['master pw 1'], withSession: false);
      expect(p.code, 0, reason: '$p');
    });

    test('unlock reports progress and success, and failure, in human mode', () async {
      final ok = await home.run(['unlock'], input: ['master pw 1'], withSession: false);
      expect(ok.code, 0, reason: '$ok');
      expect(ok.err, contains('Master password (typing is hidden): '));
      expect(ok.err, contains('Unlocking'));
      expect(ok.out, contains('Your vault is unlocked.'));
      expect(ok.out, contains('export LISO_SESSION="ls1.'));

      final bad = await home.run(['unlock'], input: ['nope'], withSession: false);
      expect(bad.code, ExitCodes.authFailed);
      expect(bad.err, contains('wrong password'));
    });

    test('nothing on disk holds the session key, the password or plaintext secrets', () async {
      final c = await home.run(['create', 'item', '--title', 'Bank', '--field', 'password=zebra-PLAINTEXT-1234']);
      expect(c.code, 0, reason: '$c');
      final key = decodeSessionKey(home.session)!;
      final needles = <List<int>>[
        utf8.encode('zebra-PLAINTEXT-1234'),
        utf8.encode('master pw 1'),
        utf8.encode(home.session!),
        utf8.encode(cr.toBase64Url(key)),
        key,
        utf8.encode((created['recovery_phrase']! as String).split(' ').take(4).join(' ')),
      ];
      for (final f in Directory(home.dir).listSync(recursive: true).whereType<File>()) {
        final bytes = f.readAsBytesSync();
        for (final n in needles) {
          expect(_contains(bytes, n), isFalse, reason: '${f.path} contains a secret');
        }
      }
      if (!Platform.isWindows) {
        final mode = File('${home.dir}/device-keys.json').statSync().mode & 0x1ff;
        expect(mode, 0x180, reason: 'device-keys.json must be 0600');
        expect(Directory(home.dir).statSync().mode & 0x1ff, 0x1c0);
        // B3b: every file, including SQLite's -wal/-shm and session.json, is owner-only
        for (final f in Directory(home.dir).listSync().whereType<File>()) {
          expect(f.statSync().mode & 0x3f, 0, reason: '${f.path} must not be group/other accessible');
        }
      }
    });
  });
}

bool _contains(List<int> hay, List<int> needle) {
  if (needle.isEmpty || needle.length > hay.length) return false;
  outer:
  for (var i = 0; i <= hay.length - needle.length; i++) {
    for (var j = 0; j < needle.length; j++) {
      if (hay[i + j] != needle[j]) continue outer;
    }
    return true;
  }
  return false;
}
