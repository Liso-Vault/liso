// SPDX-License-Identifier: Apache-2.0
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:liso_cli/liso_cli.dart';
import 'package:liso_contracts/liso_contracts.dart';
import 'package:liso_sdk/liso_sdk.dart';
import 'package:test/test.dart';

import 'mcp_support.dart';
import 'support.dart';

/// Tests for the extended MCP tools (tags, history/rollback, inject_secrets, SSH public keys,
/// hybrid signing/verify, contacts, masked email aliases, file attachments, Cipher Tool, and
/// `liso serve` REST parity).
void main() {
  late McpFixture fx;
  late Directory tmp;
  late String auditPath;

  setUp(() async {
    fx = McpFixture();
    await fx.setUp();
    tmp = await Directory.systemTemp.createTemp('liso-mcp-ext-');
    auditPath = '${tmp.path}/audit.jsonl';
  });

  tearDown(() async {
    await fx.tearDown();
    await tmp.delete(recursive: true);
  });

  McpProfile prof({
    ApprovalMode approval = ApprovalMode.each,
    bool write = false,
    bool delete = false,
    bool files = false,
    bool share = false,
    bool exec = false,
    bool read = true,
    List<String> folders = const [],
    List<String> tags = const [],
    List<String> vaults = const [],
    String? fileDir,
  }) => McpProfile(
    name: 'ext',
    approval: approval,
    write: write,
    delete: delete,
    files: files,
    share: share,
    exec: exec,
    read: read,
    folders: folders,
    tags: tags,
    vaults: vaults,
    fileDir: fileDir,
  );

  Future<McpClient> client(
    McpProfile p, {
    List<Approver>? approvers,
    http.Client Function()? httpClient,
  }) async {
    final c = McpClient(
      fixture: fx,
      auditPath: auditPath,
      profile: p,
      approvers: approvers ?? [FakeApprover()],
      httpClient: httpClient,
    );
    await c.initialize();
    return c;
  }

  Future<Map<String, Object?>> callOk(
    McpClient c,
    String tool,
    Map<String, Object?> args,
  ) async {
    final r = await c.call(tool, args);
    expect(r.isError, isFalse, reason: '$tool failed: ${r.text}');
    return r.data;
  }

  Future<String> callErr(
    McpClient c,
    String tool,
    Map<String, Object?> args,
  ) async {
    final r = await c.call(tool, args);
    expect(r.isError, isTrue, reason: '$tool unexpectedly succeeded');
    return r.text;
  }

  group('list_tags', () {
    test('aggregates tags in scope with counts', () async {
      final c = await client(prof(approval: ApprovalMode.none, write: true));
      await callOk(c, 'create_item', {
        'title': 'App A',
        'tags': ['prod', 'backend'],
      });
      await callOk(c, 'create_item', {
        'title': 'App B',
        'tags': ['prod', 'frontend'],
      });
      final res = await callOk(c, 'list_tags', {});
      final tags = (res['tags']! as List).cast<Map<String, Object?>>();
      expect(tags, contains(equals({'tag': 'prod', 'count': 2})));
      expect(tags, contains(equals({'tag': 'backend', 'count': 1})));
      expect(tags, contains(equals({'tag': 'frontend', 'count': 1})));
      await c.close();
    });
  });

  group('item history and rollback', () {
    test('list_item_history omits values and restore_item_version rolls back without exposing secrets', () async {
      final c = await client(prof(approval: ApprovalMode.none, write: true));
      final created = await callOk(c, 'create_item', {
        'title': 'API Key',
        'password': 'first-password-111',
      });
      final id = created['id']! as String;

      await callOk(c, 'update_item', {
        'item': id,
        'password': 'second-password-222',
      });

      final hist = await callOk(c, 'list_item_history', {'item': id});
      expect(hist['count'], 1);
      final entries = (hist['history']! as List).cast<Map<String, Object?>>();
      expect(entries.single['index'], 0);
      expect(entries.single['field_id'], 'password');
      expect(entries.single.containsKey('value'), isFalse);
      expect(jsonEncode(hist), isNot(contains('first-password-111')));

      final restored = await callOk(c, 'restore_item_version', {
        'item': id,
        'index': 0,
        'reason': 'Roll back broken rotation',
      });
      expect(restored['updated'], isTrue);
      expect(jsonEncode(restored), isNot(contains('first-password-111')));

      // Verify the secret actually rolled back to the first password
      final secret = await callOk(c, 'get_secret', {'item': id, 'field': 'password'});
      expect(secret['value'], 'first-password-111');
      await c.close();
    });

    test('restore_item_version requires --write', () async {
      final c = await client(prof(approval: ApprovalMode.none, write: false));
      final err = await callErr(c, 'restore_item_version', {
        'item': 'missing',
        'index': 0,
      });
      expect(err, contains('--write'));
      await c.close();
    });
  });

  group('inject_secrets', () {
    test('renders template into --file-dir with mode 0600 without returning secret values', () async {
      final fileDir = await Directory('${tmp.path}/agent-files').create();
      final c = await client(
        prof(
          approval: ApprovalMode.none,
          write: true,
          files: true,
          exec: true,
          fileDir: fileDir.path,
        ),
      );
      await callOk(c, 'create_item', {
        'title': 'Staging DB',
        'username': 'stageadmin',
        'password': 'super-secret-db-pass',
      });

      final tplFile = File('${fileDir.path}/db.env.tpl')
        ..writeAsStringSync(
          'DB_USER={{ liso://Staging%20DB/username }}\nDB_PASS={{ liso://Staging%20DB/password }}\n',
        );
      expect(tplFile.existsSync(), isTrue);

      final res = await callOk(c, 'inject_secrets', {
        'template_path': 'db.env.tpl',
        'output_path': 'db.env',
        'reason': 'Render staging env',
      });
      expect(res['references_resolved'], 2);
      expect(jsonEncode(res), isNot(contains('super-secret-db-pass')));

      final outFile = File('${fileDir.path}/db.env');
      expect(outFile.existsSync(), isTrue);
      expect(
        outFile.readAsStringSync(),
        'DB_USER=stageadmin\nDB_PASS=super-secret-db-pass\n',
      );
      if (!Platform.isWindows) {
        final mode = outFile.statSync().mode & 0x1ff;
        expect(mode, 0x180); // 0600
      }

      // Path traversal outside --file-dir is refused
      final escapeErr = await callErr(c, 'inject_secrets', {
        'template': 'X={{ liso://Staging%20DB/password }}',
        'output_path': '../escaped.env',
      });
      expect(escapeErr, contains('outside'));
      await c.close();
    });

    test('requires --exec and --files', () async {
      final c = await client(prof(approval: ApprovalMode.none, files: true, exec: false));
      final err = await callErr(c, 'inject_secrets', {
        'template': 'X={{ liso://A/password }}',
        'output_path': 'out.env',
      });
      expect(err, contains('--exec'));
      await c.close();
    });
  });

  group('file attachments', () {
    test('upload_file with item, list_files by item, attach_file and detach_file', () async {
      final c = await client(
        prof(approval: ApprovalMode.none, write: true, files: true),
      );
      final item = await callOk(c, 'create_item', {'title': 'Server Cert'});
      final itemId = item['id']! as String;

      final up1 = await callOk(c, 'upload_file', {
        'text': 'cert-contents-1',
        'name': 'cert1.pem',
        'item': itemId,
      });
      final fileId1 = up1['id']! as String;
      expect(up1['attached_item_id'], itemId);

      final up2 = await callOk(c, 'upload_file', {
        'text': 'cert-contents-2',
        'name': 'cert2.pem',
      });
      final fileId2 = up2['id']! as String;

      // Filter list_files by item
      var listed = await callOk(c, 'list_files', {'item': itemId});
      expect(listed['count'], 1);

      // Attach second file
      final att = await callOk(c, 'attach_file', {
        'file': fileId2,
        'item': itemId,
      });
      expect(att['attached'], isTrue);

      listed = await callOk(c, 'list_files', {'item': itemId});
      expect(listed['count'], 2);

      // Detach first file
      final det = await callOk(c, 'detach_file', {
        'file': fileId1,
        'item': itemId,
      });
      expect(det['detached'], isTrue);

      listed = await callOk(c, 'list_files', {'item': itemId});
      expect(listed['count'], 1);
      await c.close();
    });
  });

  group('SSH public keys and hybrid signing', () {
    test('list_ssh_keys returns public key and fingerprint, never private key', () async {
      final ssh = SshKeys.generateEd25519(comment: 'deploy@liso');
      final item = fx.liso.items.newItem(
        templateId: 'liso.ssh-key',
        title: 'Deploy Key',
      );
      final withKey = patchItem(item, {
        'fields': [
          for (final f in item.fields)
            if (f is ItemFieldSshKey)
              ItemFieldSshKey(
                id: f.id,
                label: f.label,
                sensitive: f.sensitive,
                section: f.section,
                value: ssh,
              ).toJson()
            else
              f.toJson(),
        ],
      });
      await fx.liso.items.save(fx.liso.personalVaultId, withKey);

      final c = await client(prof(approval: ApprovalMode.none));
      final res = await callOk(c, 'list_ssh_keys', {});
      expect(res['count'], 1);
      final keys = (res['keys']! as List).cast<Map<String, Object?>>();
      expect(keys.single['public_key'], ssh.publicKey);
      expect(keys.single['fingerprint'], ssh.fingerprint);
      expect(jsonEncode(res), isNot(contains('BEGIN OPENSSH PRIVATE KEY')));
      await c.close();
    });

    test('sign_data requires approval/--exec and verify_signature validates it', () async {
      final approver = FakeApprover();
      final c = await client(
        prof(approval: ApprovalMode.writes, exec: true),
        approvers: [approver],
      );
      final signed = await callOk(c, 'sign_data', {
        'message': 'release-v2.0.0',
        'reason': 'Sign release manifest',
      });
      expect(approver.requests.length, 1);
      expect(signed['alg'], 'ed25519+ml-dsa-65');
      expect(signed['quantum_safe'], isTrue);

      final verified = await callOk(c, 'verify_signature', {
        'armored': signed['armored'],
        'expected_public_key': signed['public_key'],
        'expected_pq_public_key': signed['pq_public_key'],
      });
      expect(verified['valid'], isTrue);
      expect(verified['message'], 'release-v2.0.0');

      final tampered = await callOk(c, 'verify_signature', {
        'armored': (signed['armored']! as String).replaceFirst(
          'release-v2.0.0',
          'release-v2.0.1',
        ),
      });
      expect(tampered['valid'], isFalse);
      await c.close();
    });
  });

  group('contacts and email aliases', () {
    test('list_contacts requires --share and returns encrypted contacts', () async {
      await fx.liso.contacts.set(
        'acc_alice',
        name: 'Alice',
        lisoId: 'alice#1234',
        note: 'Security Lead',
      );
      final noShare = await client(prof(approval: ApprovalMode.none, share: false));
      expect(await callErr(noShare, 'list_contacts', {}), contains('--share'));
      await noShare.close();

      final c = await client(prof(approval: ApprovalMode.none, share: true));
      final res = await callOk(c, 'list_contacts', {'query': 'alice'});
      expect(res['count'], 1);
      final list = (res['contacts']! as List).cast<Map<String, Object?>>();
      expect(list.single['liso_id'], 'alice#1234');
      await c.close();
    });

    test('email_alias_status never leaks api_key and create_email_alias calls provider', () async {
      await fx.liso.aliases.saveConfig(
        const EmailAliasConfig(
          provider: EmailAliasProvider.simpleLogin,
          apiKey: 'sl-secret-api-key-999',
        ),
      );
      final mockHttp = MockClient((req) async {
        expect(req.headers['Authentication'], 'sl-secret-api-key-999');
        return http.Response(
          jsonEncode({'email': 'masked.test123@simplelogin.co'}),
          201,
        );
      });
      final c = await client(
        prof(approval: ApprovalMode.none, write: true),
        httpClient: () => mockHttp,
      );

      final st = await callOk(c, 'email_alias_status', {});
      expect(st['configured'], isTrue);
      expect(st['provider'], 'simplelogin');
      expect(jsonEncode(st), isNot(contains('sl-secret-api-key-999')));

      final created = await callOk(c, 'create_email_alias', {
        'for_site': 'example.com',
        'note': 'Agent signup',
      });
      expect(created['email'], 'masked.test123@simplelogin.co');
      expect(created['provider'], 'simplelogin');
      await c.close();
    });
  });

  group('Cipher Tool (encrypt_text / decrypt_text)', () {
    test('round-trips account-keyed LISO2T and blocks recovery phrase on decrypt', () async {
      final c = await client(prof(approval: ApprovalMode.none));
      final enc = await callOk(c, 'encrypt_text', {
        'text': 'hello confidential world',
      });
      expect(enc['format'], 'LISO2T');
      expect(enc['mode'], 'account');

      final dec = await callOk(c, 'decrypt_text', {
        'ciphertext': enc['ciphertext'],
      });
      expect(dec['text'], 'hello confidential world');
      expect(dec['was_v1'], isFalse);

      // Even if a ciphertext contains the account's recovery phrase, decrypt_text hard-blocks it
      final phraseCt = await fx.liso.cipherTool.encryptTextAsync(fx.phrase);
      final blocked = await callErr(c, 'decrypt_text', {
        'ciphertext': phraseCt,
      });
      expect(blocked.toLowerCase(), contains('recovery phrase'));
      await c.close();
    });
  });

  group('liso serve REST parity', () {
    test('exposes routes for all new tools and previously missing routes', () {
      final routedTools = {for (final r in restRoutes) r.tool};
      for (final name in [
        'http_with_secrets',
        'delete_item_permanently',
        'list_packs',
        'check_pack',
        'list_tags',
        'list_item_history',
        'restore_item_version',
        'inject_secrets',
        'list_ssh_keys',
        'sign_data',
        'verify_signature',
        'list_contacts',
        'email_alias_status',
        'create_email_alias',
        'encrypt_text',
        'decrypt_text',
        'attach_file',
        'detach_file',
      ]) {
        expect(
          routedTools,
          contains(name),
          reason: 'restRoutes should expose $name',
        );
      }
      // Every non-alias MCP tool in toolDefinitions has a dedicated REST route
      final definedTools = {for (final t in toolDefinitions) t['name']! as String};
      expect(
        definedTools.difference(routedTools),
        isEmpty,
        reason: 'every MCP tool in toolDefinitions should have a dedicated liso serve REST route',
      );
    });
  });

  group('liso mcp connect', () {
    test('auto-detects installed clients, writes --token-file config, and creates approval key', () async {
      final home = await Directory('${tmp.path}/home').create();
      await Directory('${home.path}/.claude').create();
      await Directory('${home.path}/.cursor').create();

      final h = await CliHome.create();
      addTearDown(h.dispose);
      h.env['HOME'] = home.path;
      final detected = detectInstalledClients(h.env, windows: false);
      expect(detected, containsAll(['claude-code', 'cursor']));

      // Init a local-only vault
      final pwFile = File('${tmp.path}/pw')..writeAsStringSync('connect-test-pw\n');
      final initRes = await h.run(
        ['--json', 'init', '--local-only', '--passwordfile', pwFile.path],
      );
      expect(initRes.code, 0, reason: initRes.err);
      h.session = (jsonDecode(initRes.out) as Map)['session']! as String;

      // Run `liso mcp connect --yes`
      final connRes = await h.run(
        ['--json', 'mcp', 'connect', '--yes'],
      );
      expect(connRes.code, 0, reason: connRes.err);
      final data = jsonDecode(connRes.out) as Map<String, Object?>;
      expect(data['connected'], containsAll(['claude-code', 'cursor']));
      expect(data['profile'], 'agent');
      expect(data['profile_created'], isTrue);
      expect(data['approval_key_created'], isTrue);

      final tokenFile = File(data['token_file']! as String);
      expect(tokenFile.existsSync(), isTrue);
      expect(tokenFile.readAsStringSync().trim(), startsWith('la1.'));

      // Client config points to --token-file (raw token is NOT embedded in ~/.claude.json)
      final claudeCfg = File('${home.path}/.claude.json').readAsStringSync();
      expect(claudeCfg, contains('--token-file'));
      expect(claudeCfg, isNot(contains('la1.')));

      // The new profile lets the user's other devices approve reads and edits.
      final cfg = jsonDecode(File('${h.dir}/config.json').readAsStringSync()) as Map;
      expect(((cfg['mcp'] as Map)['profiles'] as Map)['agent']['remote_approve'], 'writes');
    });
  });
}
