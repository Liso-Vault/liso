// SPDX-License-Identifier: Apache-2.0
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:liso_cli/liso_cli.dart';
import 'package:liso_sdk/liso_sdk.dart' show LisoKdfConfig;
import 'package:test/test.dart';

import 'support.dart';

void main() {
  late CliHome home;
  setUp(() async {
    home = await CliHome.create();
    await home.init(password: 'pw');
  });
  tearDown(() => home.dispose());

  Future<String> create(List<String> args) async {
    final r = await home.run(['--json', 'create', 'item', ...args]);
    expect(r.code, 0, reason: '$r');
    return r.map['id']! as String;
  }

  test('create, list, get, edit, trash, restore, delete', () async {
    final id = await create([
      '--title', 'GitHub', '--field', 'username=alice', '--field', 'password=gh-pass-1', //
      '--url', 'https://github.com', '--tag', 'dev', '--notes', 'work account',
      '--field', 'totp=JBSWY3DPEHPK3PXP',
    ]);
    final list = await home.run(['--json', 'list', 'items']);
    final rows = list.json! as List;
    expect(rows, hasLength(1));
    expect(jsonEncode(rows), isNot(contains('gh-pass-1')), reason: 'list shows no secrets');

    expect((await home.run(['get', 'password', 'GitHub'])).out.trim(), 'gh-pass-1');
    expect((await home.run(['get', 'username', id])).out.trim(), 'alice');
    expect((await home.run(['get', 'uri', 'github'])).out.trim(), 'https://github.com');
    expect((await home.run(['get', 'notes', 'GitHub'])).out.trim(), 'work account');
    final totp = await home.run(['--json', 'get', 'totp', 'GitHub']);
    expect(totp.map['totp'], matches(RegExp(r'^\d{6}$')));
    expect(totp.map['seconds_remaining'], isA<int>());
    expect((await home.run(['get', 'field', 'GitHub', 'Username'])).out.trim(), 'alice');

    final human = await home.run(['get', 'item', 'GitHub']);
    expect(human.out, contains('Username: alice'));
    expect(human.out, isNot(contains('gh-pass-1')), reason: 'masked without --reveal');
    final full = await home.run(['--json', 'get', 'item', 'GitHub']);
    expect(jsonEncode(full.json), contains('gh-pass-1'));

    final e = await home.run(['edit', 'item', id, '--field', 'password=gh-pass-2', '--add-tag', 'prod', '--title', 'GitHub (work)']);
    expect(e.code, 0, reason: '$e');
    expect((await home.run(['get', 'password', id])).out.trim(), 'gh-pass-2');
    final after = (await home.run(['--json', 'get', 'item', id])).map;
    expect(after['title'], 'GitHub (work)');
    expect(after['tags'], containsAll(['dev', 'prod']));

    expect((await home.run(['delete', 'item', id])).code, 0);
    expect((await home.run(['get', 'password', id])).code, ExitCodes.notFound);
    final trash = await home.run(['--json', 'list', 'items', '--trash']);
    expect(trash.json, hasLength(1));
    expect((await home.run(['restore', id])).code, 0);
    expect((await home.run(['get', 'password', id])).code, 0);
    expect((await home.run(['delete', 'item', id, '--permanent'])).code, ExitCodes.denied);
    expect((await home.run(['delete', 'item', id, '--permanent', '--yes'])).code, 0);
    expect((await home.run(['--json', 'list', 'items', '--trash'])).json, isEmpty);
  });

  test('create from template JSON on stdin; folders; filters; ambiguity', () async {
    final f = await home.run(['--json', 'create', 'folder', 'Work']);
    expect(f.code, 0, reason: '$f');
    final tpl = await home.run(['get', 'template', 'liso.login']);
    final j = jsonDecode(tpl.out) as Map<String, Object?>;
    j['title'] = 'Mail';
    j['folder'] = 'Work';
    j['tags'] = ['mail'];
    (j['fields']! as Map)['username'] = 'bob';
    (j['fields']! as Map)['password'] = 'mail-pw';
    final r = await home.run(['--json', 'create', 'item', '--json', '-'], input: [jsonEncode(j)]);
    expect(r.code, 0, reason: '$r');
    expect(r.map['folder'], 'Work');
    await create(['--title', 'Mail backup', '--field', 'password=x']);
    expect((await home.run(['--json', 'list', 'items', '--folder', 'Work'])).json, hasLength(1));
    expect((await home.run(['--json', 'list', 'items', '--tag', 'mail'])).json, hasLength(1));
    expect((await home.run(['--json', 'list', 'items', '--search', 'mail'])).json, hasLength(2));
    // exact title wins over a partial match
    expect((await home.run(['get', 'password', 'Mail'])).out.trim(), 'mail-pw');
    final amb = await home.run(['--json', 'get', 'password', 'mai']);
    expect(amb.code, ExitCodes.ambiguous);
    expect((amb.map['error']! as Map)['details'], hasLength(2));
    expect((await home.run(['get', 'password', 'nothing-like-this'])).code, ExitCodes.notFound);
    expect((await home.run(['--json', 'list', 'folders'])).json, hasLength(1));
  });

  test('identity address fields: create, edit by part, template JSON, get field', () async {
    final id = await create([
      '--template', 'liso.identity', '--title', 'Me', //
      '--field', 'first_name=Ana', '--field', 'last_name=Silva',
      '--field', 'address.street1=Rua Augusta 1, 2nd floor', '--field', 'address.city=Lisbon',
      '--field', 'Address.zip=1100-048', '--field', 'address.country=PT',
    ]);
    Future<Map<String, Object?>> address([String? itemId]) async {
      final item = (await home.run(['--json', 'get', 'item', itemId ?? id])).map;
      final fields = (item['fields']! as List).cast<Map<String, Object?>>();
      return fields.firstWhere((f) => f['id'] == 'address')['value']! as Map<String, Object?>;
    }

    expect(await address(), {
      'street1': 'Rua Augusta 1, 2nd floor',
      'city': 'Lisbon',
      'zip': '1100-048',
      'country': 'PT',
    }, reason: 'empty parts are omitted');
    expect((await home.run(['get', 'field', id, 'address.city'])).out.trim(), 'Lisbon');
    expect((await home.run(['get', 'field', id, 'first_name'])).out.trim(), 'Ana');

    // Edit one part; the others stay. An empty value clears a part.
    final e = await home.run(['edit', 'item', id, '--field', 'address.city=Porto', '--field', 'address.zip=']);
    expect(e.code, 0, reason: '$e');
    final edited = await address();
    expect(edited['city'], 'Porto');
    expect(edited['zip'], isNull);
    expect(edited['street1'], 'Rua Augusta 1, 2nd floor');

    // The whole address as a JSON object.
    final w = await home.run(['edit', 'item', id, '--field', 'address={"city":"Faro","state":"Algarve"}']);
    expect(w.code, 0, reason: '$w');
    final whole = await address();
    expect(whole['city'], 'Faro');
    expect(whole['state'], 'Algarve');
    expect(whole['street1'], isNull, reason: 'a whole object replaces the address');

    // Bad input is a usage error, not a silent custom field.
    final bad = await home.run(['edit', 'item', id, '--field', 'address.planet=Mars']);
    expect(bad.code, isNot(0));
    expect('$bad', contains('unknown address part'));
    final notJson = await home.run(['edit', 'item', id, '--field', 'address=Main St']);
    expect(notJson.code, isNot(0));

    // `get template` gives an address object that `create item --json` accepts.
    final tpl = await home.run(['get', 'template', 'liso.identity']);
    final j = jsonDecode(tpl.out) as Map<String, Object?>;
    final fields = j['fields']! as Map<String, Object?>;
    expect(fields['address'], {for (final p in ['street1', 'street2', 'city', 'state', 'zip', 'country']) p: ''});
    j['title'] = 'Work identity';
    fields['first_name'] = 'Bea';
    (fields['address']! as Map)['city'] = 'Berlin';
    (fields['address']! as Map)['country'] = 'DE';
    final r = await home.run(['--json', 'create', 'item', '--json', '-'], input: [jsonEncode(j)]);
    expect(r.code, 0, reason: '$r');
    final fromJson = await address(r.map['id']! as String);
    expect(fromJson['city'], 'Berlin');
    expect(fromJson['country'], 'DE');
    expect(fromJson['street1'], isNull);
  });

  test('generate a field, custom secret fields, value from a file', () async {
    final file = File('${home.dir}/token.txt')..writeAsStringSync('tok-123\n');
    final id = await create([
      '--title', 'API', '--generate', 'password', '--secret', 'api token=@${file.path}', '--field', 'region=eu',
    ]);
    final pw = (await home.run(['get', 'password', id])).out.trim();
    expect(pw.length, greaterThanOrEqualTo(16));
    expect((await home.run(['get', 'field', id, 'api token'])).out.trim(), 'tok-123');
    final item = (await home.run(['--json', 'get', 'item', id])).map;
    final fields = (item['fields']! as List).cast<Map<String, Object?>>();
    expect(fields.firstWhere((f) => f['label'] == 'api token')['sensitive'], true);
    expect(fields.firstWhere((f) => f['label'] == 'region')['sensitive'], false);
  });

  test('export liso and json, import back', () async {
    // A long, unique plaintext marker: random ciphertext would contain a 2-byte one by chance.
    await create(['--title', 'One', '--field', 'password=plaintext-canary-7Hq2xZ']);
    await create(['--title', 'Two', '--field', 'password=p2']);
    final out = '${home.dir}/backup.liso';
    final ex = await home.run(['export', '--output', out, '--passphraseenv', 'XP'], env: {'XP': 'export pass'});
    expect(ex.code, 0, reason: '$ex');
    expect(File(out).readAsBytesSync().length, greaterThan(100));
    expect(
      utf8.decode(File(out).readAsBytesSync(), allowMalformed: true),
      isNot(contains('plaintext-canary-7Hq2xZ')),
    );
    expect((await home.run(['export', '--format', 'json', '--output', '${home.dir}/x.json'])).code, ExitCodes.denied);
    final js = await home.run(['export', '--format', 'json', '--yes', '--output', '${home.dir}/x.json']);
    expect(js.code, 0, reason: '$js');
    if (!Platform.isWindows) expect(File('${home.dir}/x.json').statSync().mode & 0x1ff, 0x180);
    final csv = await home.run(['export', '--format', 'csv', '--yes']);
    expect(csv.out, contains('One'));

    final other = await CliHome.create();
    try {
      await other.init(password: 'pw2');
      final bad = await other.run(['import', 'liso', out, '--passphraseenv', 'XP'], env: {'XP': 'wrong'});
      expect(bad.code, ExitCodes.authFailed);
      final im = await other.run(['--json', 'import', 'liso2', out, '--passphraseenv', 'XP'], env: {'XP': 'export pass'});
      expect(im.code, 0, reason: '$im');
      expect((await other.run(['get', 'password', 'Two'])).out.trim(), 'p2');
    } finally {
      await other.dispose();
    }
  });

  test('import through a pack importer', () async {
    final csv = File('${home.dir}/bw.csv')
      ..writeAsStringSync('folder,favorite,type,name,notes,fields,reprompt,login_uri,login_username,login_password,login_totp\n'
          'Social,,login,Example,,,0,https://example.com,eve,eve-pw,\n');
    final dry = await home.run(['--json', 'import', 'bitwarden-csv', csv.path, '--dry-run']);
    expect(dry.code, 0, reason: '$dry');
    expect(dry.map['items'], 1);
    final r = await home.run(['--json', 'import', 'auto', csv.path]);
    expect(r.code, 0, reason: '$r');
    expect((await home.run(['get', 'password', 'Example'])).out.trim(), 'eve-pw');
    expect((await home.run(['import', 'nope-format', csv.path])).code, ExitCodes.usage);
    final formats = await home.run(['--json', 'import', '--list-formats']);
    expect(jsonEncode(formats.json), contains('bitwarden-csv'));
  });

  test('import reads zip exports (1Password .1pux) and refuses the wrong file', () async {
    final data = File('$repoRoot/packs/core-importers/tests/importers/onepassword-1pux/input.json').readAsBytesSync();
    final archive = Archive()
      ..addFile(ArchiveFile('export.attributes', 2, utf8.encode('{}')))
      ..addFile(ArchiveFile('export.data', data.length, data));
    final pux = File('${home.dir}/export.1pux')..writeAsBytesSync(ZipEncoder().encode(archive));
    final dry = await home.run(['--json', 'import', 'auto', pux.path, '--dry-run']);
    expect(dry.code, 0, reason: '$dry');
    expect(dry.map['importer'], 'liso.import.onepassword-1pux');
    expect(dry.map['items'], 19);
    final r = await home.run(['--json', 'import', 'onepassword-1pux', pux.path]);
    expect(r.code, 0, reason: '$r');
    expect((await home.run(['get', 'password', 'Example Mail'])).out.trim(), 'Corr3ct-H0rse!');
    final wrong = await home.run(['import', 'bitwarden-json', pux.path]);
    expect(wrong.code, ExitCodes.usage);
    expect(wrong.err, contains('not a Bitwarden (JSON) export'));
    final kdbx = File('${home.dir}/db.kdbx')..writeAsBytesSync([0x03, 0xD9, 0xA2, 0x9A, 0x67, 0xFB, 0x4B, 0xB5]);
    final k = await home.run(['import', 'auto', kdbx.path]);
    expect(k.code, ExitCodes.usage);
    expect(k.err, contains('.kdbx'));
  });

  test('pack list, check, install, remove', () async {
    final list = await home.run(['--json', 'pack', 'list']);
    final ids = [for (final p in list.json! as List) (p as Map)['id']];
    expect(ids, containsAll(['dev.liso.core-vault', 'dev.liso.developer-kit']));
    final hello = '$repoRoot/examples/hello-pack';
    final check = await home.run(['--json', 'pack', 'check', hello]);
    expect(check.code, 0, reason: '$check');
    final inst = await home.run(['--json', 'pack', 'install', hello]);
    expect(inst.code, 0, reason: '$inst');
    final again = await home.run(['pack', 'install', hello]);
    expect(again.code, ExitCodes.error);
    final list2 = await home.run(['--json', 'pack', 'list']);
    final installed = (list2.json! as List).cast<Map<String, Object?>>().where((p) => p['trust'] == 'third-party');
    expect(installed, hasLength(1));
    expect((await home.run(['pack', 'remove', inst.map['installed']! as String])).code, 0);
    expect((await home.run(['pack', 'install', '$repoRoot/packs/core-vault'])).code, ExitCodes.error);
  });

  test('run injects recipe secrets into the child only', () async {
    if (Platform.isWindows) return;
    final id = await create(['--template', 'liso.dev.github-token', '--title', 'gh', '--secret', 'token=fake-gh-token-value']);
    final r = await home.run(
      ['run', '--recipe', 'gh', '--', '/bin/sh', '-c', r'test "$GH_TOKEN" = fake-gh-token-value && test -z "$LISO_SESSION" && echo injected'],
      overrides: CliOverridesForTest.withChildEnv({'PATH': '/usr/bin:/bin', 'LISO_SESSION': 'should-not-leak'}),
    );
    expect(r.code, 0, reason: '$r');
    expect(r.out.trim(), 'injected');
    // no .env or other file was written
    expect(Directory.current.listSync().whereType<File>().where((f) => f.path.endsWith('.env')), isEmpty);
    final env = await home.run(
      ['run', '--item', id, '--env', 'TOKEN=token', '--', '/bin/sh', '-c', r'printf %s "$TOKEN" | wc -c'],
      overrides: CliOverridesForTest.withChildEnv({'PATH': '/usr/bin:/bin'}),
    );
    expect(env.code, 0, reason: '$env');
    expect(env.out.trim(), '${'fake-gh-token-value'.length}');
    final exit = await home.run(['run', '--item', id, '--env', 'T=token', '--', '/bin/sh', '-c', 'exit 7'],
        overrides: CliOverridesForTest.withChildEnv({}));
    expect(exit.code, 7);
    expect((await home.run(['run', '--', 'no-such-recipe-cmd'])).code, ExitCodes.notFound);
    final list = await home.run(['--json', 'run', '--list']);
    expect(jsonEncode(list.json), contains('liso.cli.gh'));
  });
}

abstract final class CliOverridesForTest {
  static CliOverrides withChildEnv(Map<String, String> env) =>
      CliOverrides(kdf: LisoKdfConfig.testing, childEnvironment: env);
}
