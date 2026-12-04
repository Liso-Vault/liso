// SPDX-License-Identifier: Apache-2.0
import 'dart:convert';
import 'dart:io';

import 'package:liso_cli/liso_cli.dart';
import 'package:liso_packs/liso_packs.dart' show PackTrust;
import 'package:liso_sdk/liso_sdk.dart' show LisoKdfConfig;
import 'package:test/test.dart';

import 'support.dart';

/// `liso run` flag bindings (security self-audit M8b): sensitive flags warn, and only first-party
/// or reviewed packs may bind flags without `--allow-flags`.
CliOverrides _childEnv(Map<String, String> env) => CliOverrides(kdf: LisoKdfConfig.testing, childEnvironment: env);

void main() {
  late CliHome home;
  late Directory tmp;
  setUp(() async {
    home = await CliHome.create();
    await home.init(password: 'pw');
    tmp = await Directory.systemTemp.createTemp('liso-runflags-');
  });
  tearDown(() async {
    await home.dispose();
    await tmp.delete(recursive: true);
  });

  Future<String> create(List<String> args) async {
    final r = await home.run(['--json', 'create', 'item', ...args]);
    expect(r.code, 0, reason: '$r');
    return r.map['id']! as String;
  }

  /// The hello example pack plus a recipe that binds [flags] (flag -> field) for `/bin/echo`.
  Future<String> thirdPartyPack(Map<String, String> flags) async {
    final dir = Directory('${tmp.path}/hello');
    for (final e in Directory('$repoRoot/examples/hello-pack').listSync(recursive: true).whereType<File>()) {
      final rel = e.path.substring('$repoRoot/examples/hello-pack/'.length);
      final out = File('${dir.path}/$rel')..parent.createSync(recursive: true);
      e.copySync(out.path);
    }
    final manifest = File('${dir.path}/dev.liso/pack.json');
    final m = jsonDecode(manifest.readAsStringSync()) as Map<String, Object?>;
    (m['kinds']! as Map<String, Object?>)['cliPlugins'] = 1;
    manifest.writeAsStringSync(jsonEncode(m));
    File('${dir.path}/dev.liso/cli-plugins/echo.json')
      ..parent.createSync(recursive: true)
      ..writeAsStringSync(
        jsonEncode({
          'id': 'com.example.hello.echo',
          'version': 1,
          'title': 'echo',
          'description': 'Echoes its flags.',
          'command': 'echo',
          'template': 'com.example.hello.library-card',
          'flags': [
            for (final e in flags.entries) {'flag': e.key, 'field': e.value},
          ],
        }),
      );
    final inst = await home.run(['--json', 'pack', 'install', dir.path]);
    expect(inst.code, 0, reason: '$inst');
    return inst.map['installed']! as String;
  }

  test('sensitive flag names', () {
    for (final f in ['--token', '--password', '--api-key', '--apikey', '--client-secret', '--auth', '--pin']) {
      expect(isSensitiveFlagName(f), isTrue, reason: f);
    }
    for (final f in ['--server', '--namespace', '--region', '--keyboard-layout', '--spin']) {
      expect(isSensitiveFlagName(f), isFalse, reason: f);
    }
    expect(recipeMayBindFlags(PackTrust.firstParty), isTrue);
    expect(recipeMayBindFlags(PackTrust.reviewed), isTrue);
    expect(recipeMayBindFlags(PackTrust.thirdParty), isFalse);
  });

  test('first-party flag recipe runs and warns about the secret flag only', () async {
    if (Platform.isWindows) return;
    await create([
      '--template', 'liso.dev.kubernetes', '--title', 'k8s', //
      '--field',
      'cluster=prod',
      '--field',
      'server=https://k8s.example.com',
      '--secret',
      'token=fake-k8s-token',
    ]);
    final r = await home.run([
      'run',
      '--recipe',
      'kubectl',
      '--',
      '/bin/echo',
    ], overrides: _childEnv({'PATH': '/usr/bin:/bin'}));
    expect(r.code, 0, reason: '$r');
    expect(r.out.trim(), '--server https://k8s.example.com --token fake-k8s-token');
    expect(r.err, contains('warning: liso.cli.kubectl passes field "token" as --token'));
    expect(r.err, isNot(contains('--server')));
    expect(r.err, isNot(contains('fake-k8s-token')));
    final list = await home.run(['--json', 'run', '--list']);
    final kubectl = (list.json! as List).cast<Map<String, Object?>>().firstWhere((x) => x['id'] == 'liso.cli.kubectl');
    expect(kubectl['trust'], 'first-party');
  });

  test('third-party flag recipe needs --allow-flags', () async {
    if (Platform.isWindows) return;
    await thirdPartyPack({'--library': 'library', '--pin': 'pin'});
    await create([
      '--template', 'com.example.hello.library-card', '--title', 'Library', //
      '--field',
      'library=City',
      '--field',
      'card_number=123456',
      '--secret',
      'pin=9876',
    ]);
    final env = _childEnv({'PATH': '/usr/bin:/bin'});
    final denied = await home.run(['run', '--recipe', 'com.example.hello.echo', '--', '/bin/echo'], overrides: env);
    expect(denied.code, ExitCodes.denied, reason: '$denied');
    expect(denied.err, contains('third-party pack'));
    expect(denied.err, contains('--allow-flags'));
    expect(denied.out, isNot(contains('9876')));
    // matched by command name too
    expect((await home.run(['run', '--', 'echo'], overrides: env)).code, ExitCodes.denied);

    final ok = await home.run([
      'run',
      '--recipe',
      'com.example.hello.echo',
      '--allow-flags',
      '--',
      '/bin/echo',
    ], overrides: env);
    expect(ok.code, 0, reason: '$ok');
    expect(ok.out.trim(), '--library City --pin 9876');
    // the PIN field is sensitive and --pin looks like a secret; --library is neither
    expect(ok.err, contains('as --pin'));
    expect(ok.err, isNot(contains('as --library')));
    final list = await home.run(['--json', 'run', '--list']);
    final echo = (list.json! as List).cast<Map<String, Object?>>().firstWhere(
      (x) => x['id'] == 'com.example.hello.echo',
    );
    expect(echo['trust'], 'third-party');
  });

  test('third-party env-only use is unaffected', () async {
    if (Platform.isWindows) return;
    await thirdPartyPack({'--card': 'card_number'});
    final id = await create([
      '--template',
      'com.example.hello.library-card',
      '--title',
      'Library',
      '--field',
      'card_number=123456',
    ]);
    final r = await home.run([
      'run',
      '--item',
      id,
      '--env',
      'CARD=card_number',
      '--',
      '/bin/sh',
      '-c',
      r'echo "$CARD"',
    ], overrides: _childEnv({'PATH': '/usr/bin:/bin'}));
    expect(r.code, 0, reason: '$r');
    expect(r.out.trim(), '123456');
  });
}
