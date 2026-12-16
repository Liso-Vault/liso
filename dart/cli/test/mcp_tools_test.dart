// SPDX-License-Identifier: Apache-2.0
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:liso_cli/liso_cli.dart';
import 'package:liso_sdk/liso_sdk.dart';
import 'package:test/test.dart';

import 'mcp_support.dart';
import 'support.dart';

/// The tools added for Bitwarden parity, the approval modes and the permission flags.
void main() {
  late McpFixture fx;
  late Directory tmp;
  late String auditPath;

  setUp(() async {
    fx = McpFixture();
    await fx.setUp();
    tmp = await Directory.systemTemp.createTemp('liso-mcp-tools-');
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
    name: 'p',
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
    Map<String, String>? env,
    ApprovalPauses? pauses,
  }) async {
    final c = McpClient(
      fixture: fx,
      auditPath: auditPath,
      profile: p,
      pauses: pauses,
      approvers: approvers ?? [FakeApprover()],
      httpClient: httpClient,
      childEnvironment:
          env ?? {'PATH': Platform.environment['PATH'] ?? '/usr/bin:/bin'},
    );
    await c.initialize();
    return c;
  }

  group('status and templates', () {
    test('status reports the profile, permissions and approval mode', () async {
      final c = await client(
        prof(approval: ApprovalMode.writes, write: true, exec: true),
      );
      final s = (await c.call('status')).data;
      expect(s['locked'], false);
      final p = s['profile']! as Map;
      expect(p['approval'], 'writes');
      expect(p['permissions'], ['read', 'write', 'exec']);
      expect(s['note'], contains('writes'));
      await c.close();
    });

    test('list_templates and get_template describe any item type', () async {
      final c = await client(prof());
      final ts = (await c.call('list_templates')).data['templates']! as List;
      final ids = [for (final t in ts) (t as Map)['id']];
      expect(
        ids,
        containsAll([
          'liso.login',
          'liso.card',
          'liso.identity',
          'liso.secure-note',
          'liso.ssh-key',
          'liso.wifi',
        ]),
      );
      final card = (await c.call('get_template', {
        'template': 'liso.card',
      })).data;
      final keys = [for (final f in card['fields']! as List) (f as Map)['key']];
      expect(keys, containsAll(['number', 'expiry', 'cvc']));
      expect(
        (await c.call('get_template', {'template': 'nope'})).errorCode,
        'not_found',
      );
      await c.close();
    });
  });

  group('approval modes', () {
    test('each: every secret read prompts', () async {
      final a = FakeApprover();
      final c = await client(prof(), approvers: [a]);
      await c.call('get_secret', {'item': fx.ids['db']});
      await c.call('get_secret', {'item': fx.ids['db']});
      expect(a.requests, hasLength(2));
      await c.close();
    });

    test(
      'first-use: once per item per session; creates always prompt',
      () async {
        final a = FakeApprover();
        final c = await client(
          prof(approval: ApprovalMode.firstUse, write: true),
          approvers: [a],
        );
        expect(
          (await c.call('get_secret', {'item': fx.ids['db']})).data['value'],
          'db-secret-1',
        );
        expect(
          (await c.call('get_secret', {
            'item': fx.ids['db'],
            'field': 'username',
          })).data['value'],
          'dbadmin',
        );
        expect(
          (await c.call('get_totp', {'item': fx.ids['db']})).errorCode,
          'field_not_found',
        );
        expect(a.requests, hasLength(1));
        await c.call('get_secret', {'item': fx.ids['mail']});
        expect(a.requests, hasLength(2));
        // writes are granted separately
        await c.call('update_item', {'item': fx.ids['db'], 'notes': 'x'});
        await c.call('update_item', {'item': fx.ids['db'], 'notes': 'y'});
        expect(a.requests, hasLength(3));
        await c.call('create_item', {'title': 'A', 'password': 'a'});
        await c.call('create_item', {'title': 'B', 'password': 'b'});
        expect(a.requests, hasLength(5));
        // a denial grants nothing
        a.approve = false;
        expect(
          (await c.call('get_secret', {'item': fx.ids['family']})).errorCode,
          'approval_denied',
        );
        a.approve = true;
        await c.call('get_secret', {'item': fx.ids['family']});
        expect(a.requests, hasLength(7));
        await c.close();
        final audit = readAudit(auditPath);
        expect(audit, contains('"approver":"policy:first-use"'));
      },
    );

    test('writes: reads free, writes and destructive actions prompt', () async {
      final a = FakeApprover();
      final c = await client(
        prof(approval: ApprovalMode.writes, write: true),
        approvers: [a],
      );
      expect(
        (await c.call('get_secret', {'item': fx.ids['db']})).data['value'],
        'db-secret-1',
      );
      final item = (await c.call('get_item', {
        'item': fx.ids['db'],
        'include_secrets': true,
      })).data;
      expect(jsonEncode(item), contains('db-secret-1'));
      expect(a.requests, isEmpty);
      await c.call('update_item', {'item': fx.ids['db'], 'notes': 'n'});
      await c.call('trash_item', {'item': fx.ids['mail']});
      expect(a.requests.map((r) => r.action), [
        ApprovalAction.write,
        ApprovalAction.delete,
      ]);
      await c.close();
    });

    test(
      'none: no prompts, but scope, flags and hard blocks still apply',
      () async {
        final a = FakeApprover(approve: false);
        final c = await client(
          prof(approval: ApprovalMode.none, write: true, folders: ['Deploy']),
          approvers: [a],
        );
        expect(
          (await c.call('get_secret', {'item': fx.ids['db']})).data['value'],
          'db-secret-1',
        );
        expect(
          (await c.call('update_item', {
            'item': fx.ids['db'],
            'notes': 'n',
          })).isError,
          isFalse,
        );
        expect(
          (await c.call('get_secret', {'item': fx.ids['mail']})).errorCode,
          'not_found',
        );
        expect(
          (await c.call('delete_item_permanently', {
            'item': fx.ids['db'],
          })).errorCode,
          'scope_denied',
        );
        expect(a.requests, isEmpty);
        await c.close();
        final c2 = await client(
          prof(approval: ApprovalMode.none),
          approvers: [a],
        );
        for (final key in ['phrase', 'master', 'amk']) {
          expect(
            (await c2.call('get_secret', {'item': fx.ids[key]})).errorCode,
            'blocked',
            reason: key,
          );
          expect(
            (await c2.call('get_item', {
              'item': fx.ids[key],
              'include_secrets': true,
            })).errorCode,
            'blocked',
            reason: key,
          );
        }
        await c2.close();
        final all = c2.rawLines.join('\n');
        expect(all, isNot(contains(fx.phrase)));
        expect(all, isNot(contains(fx.password)));
      },
    );

    test(
      'the approval dialog names the client, tool, item and reason',
      () async {
        final a = FakeApprover();
        final c = await client(prof(), approvers: [a]);
        await c.call('get_item', {
          'item': fx.ids['db'],
          'include_secrets': true,
          'reason': 'deploy the app',
        });
        final m = a.requests.single.message;
        expect(m, contains('test-client'));
        expect(m, contains('· get_item'));
        expect(m, contains('"Prod DB"'));
        expect(m, contains('deploy the app'));
        await c.close();
      },
    );
  });

  group('items', () {
    test('get_item hides values unless include_secrets', () async {
      final a = FakeApprover();
      final c = await client(prof(), approvers: [a]);
      final r = await c.call('get_item', {'item': fx.ids['totp']});
      expect(r.isError, isFalse, reason: r.text);
      final text = jsonEncode(r.data);
      expect(text, isNot(contains('totp-pass')));
      expect(text, isNot(contains('JBSWY3DPEHPK3PXP')));
      expect(a.requests, isEmpty);
      final full = await c.call('get_item', {
        'item': fx.ids['totp'],
        'include_secrets': true,
      });
      final fields = <Object?, Map<Object?, Object?>>{
        for (final f in full.data['fields']! as List) (f as Map)['key']: f,
      };
      expect(fields['password']!['value'], 'totp-pass');
      expect(fields['totp']!['value'], matches(RegExp(r'^\d{6}$')));
      expect(jsonEncode(full.data), isNot(contains('JBSWY3DPEHPK3PXP')));
      final t = await c.call('get_totp', {'item': fx.ids['totp']});
      expect(t.data['code'], matches(RegExp(r'^\d{6}$')));
      expect(t.data['seconds_remaining'], isA<int>());
      await c.close();
    });

    test('list_items filters and pagination', () async {
      final c = await client(prof(approval: ApprovalMode.none, write: true));
      final made = await c.call('create_item', {
        'title': 'Shop',
        'urls': [
          {'url': 'https://shop.example.com/login?token=abc', 'match': 'host'},
          'https://example.org',
        ],
        'favorite': true,
        'username': 'shopper',
      });
      expect(made.isError, isFalse, reason: made.text);
      final byUrl = await c.call('list_items', {'url': 'example.com'});
      expect(
        [for (final i in byUrl.data['items']! as List) (i as Map)['title']],
        ['Shop'],
      );
      expect(
        jsonEncode(byUrl.data),
        isNot(contains('token=abc')),
        reason: 'query strings are not listed',
      );
      expect((await c.call('list_items', {'favorite': true})).data['count'], 1);
      expect(
        (await c.call('list_items', {'template': 'liso.login'})).data['count'],
        greaterThan(3),
      );
      final trash = await c.call('list_items', {'trash': true});
      expect(
        [for (final i in trash.data['items']! as List) (i as Map)['title']],
        ['Trashed one'],
      );
      final p1 = await c.call('list_items', {'limit': 2});
      expect((p1.data['items']! as List), hasLength(2));
      expect(p1.data['next_offset'], 2);
      final p2 = await c.call('list_items', {'limit': 2, 'offset': 2});
      expect(
        (p2.data['items']! as List).first,
        isNot((p1.data['items']! as List).first),
      );
      // with reads free, search covers non-secret fields
      expect(
        (await c.call('list_items', {'query': 'shopper'})).data['count'],
        1,
      );
      expect(
        (await c.call('list_items', {'query': 'db-secret'})).data['count'],
        0,
        reason: 'never secret values',
      );
      await c.close();
    });

    test('create_item and update_item set identity address parts', () async {
      final c = await client(prof(approval: ApprovalMode.none, write: true));
      final tpl = (await c.call('get_template', {
        'template': 'liso.identity',
      })).data;
      final address = (tpl['fields']! as List).cast<Map<String, Object?>>().firstWhere(
        (f) => f['key'] == 'address',
      );
      expect(address.containsKey('settable'), isFalse);
      expect((tpl['example']! as Map)['fields'], containsPair('address.city', '<city>'));
      final made = await c.call('create_item', {
        'title': 'Me',
        'template': 'liso.identity',
        'fields': {
          'first_name': 'Ana',
          'address.street1': 'Rua Augusta 1',
          'address.city': 'Lisbon',
        },
      });
      expect(made.isError, isFalse, reason: made.text);
      final id = made.data['id']! as String;
      Map<String, Object?> value() =>
          fx.liso.items.find(id)!.item.fields.firstWhere((f) => f.id == 'address').toJson()['value']!
              as Map<String, Object?>;
      expect(value(), {'street1': 'Rua Augusta 1', 'city': 'Lisbon'});
      final upd = await c.call('update_item', {
        'item': id,
        'fields': {'address.country': 'PT'},
      });
      expect(upd.isError, isFalse, reason: upd.text);
      expect(value(), {'street1': 'Rua Augusta 1', 'city': 'Lisbon', 'country': 'PT'});
      await c.close();
    });

    test('create_item: any template, urls with match types, custom fields, TOTP, tags, favorite', () async {
      final c = await client(prof(approval: ApprovalMode.none, write: true));
      final card = await c.call('create_item', {
        'title': 'Visa',
        'template': 'liso.card',
        'fields': {
          'number': '4111111111111111',
          'cvc': '123',
          'cardholder': 'A B',
        },
        'tags': ['bank'],
      });
      expect(card.isError, isFalse, reason: card.text);
      final saved = fx.liso.items.find(card.data['id']! as String)!.item;
      expect(saved.template.templateId, 'liso.card');
      final login = await c.call('create_item', {
        'title': 'Git',
        'username': 'me',
        'generate_password': true,
        'urls': [
          {'url': 'https://git.example.com', 'match': 'exact'},
        ],
        'custom_fields': [
          {'label': 'Recovery code', 'value': 'rc-1', 'secret': true},
          {'label': 'Team', 'value': 'core'},
        ],
        'totp': 'otpauth://totp/Git:me?secret=JBSWY3DPEHPK3PXP&issuer=Git',
        'favorite': true,
      });
      expect(login.isError, isFalse, reason: login.text);
      final g = fx.liso.items.find(login.data['id']! as String)!.item;
      expect(g.urls.single.match.wire, 'exact');
      expect(g.favorite, isTrue);
      expect(
        g.fields.where((f) => f.label == 'Recovery code').single.sensitive,
        isTrue,
      );
      expect(g.fields.any((f) => f.type == 'totp'), isTrue);
      expect(jsonEncode(login.data), isNot(contains('rc-1')));
      final upd = await c.call('update_item', {
        'item': g.id,
        'add_tags': ['x', 'y'],
        'remove_tags': ['x'],
        'folder': 'Deploy',
      });
      expect(upd.isError, isFalse, reason: upd.text);
      final g2 = fx.liso.items.find(g.id)!.item;
      expect(g2.tags, ['y']);
      expect(g2.folderId, fx.deployFolder);
      expect(
        (await c.call('create_item', {
          'title': 'x',
          'template': 'liso.passkey',
        })).errorCode,
        anyOf('unsupported', 'error', 'invalid_arguments'),
      );
      // the old names still work
      expect(
        (await c.call('save_secret', {
          'title': 'Old',
          'password': 'o',
        })).isError,
        isFalse,
      );
      await c.close();
    });

    test('trash, restore, delete permanently (needs --delete), move', () async {
      final c = await client(prof(approval: ApprovalMode.none, write: true));
      expect(
        (await c.call('trash_item', {'item': fx.ids['mail']})).data['trashed'],
        true,
      );
      expect(
        (await c.call('get_secret', {'item': fx.ids['mail']})).errorCode,
        'not_found',
      );
      expect(
        (await c.call('restore_item', {
          'item': fx.ids['mail'],
        })).data['restored'],
        true,
      );
      expect(
        (await c.call('delete_item_permanently', {
          'item': fx.ids['mail'],
        })).errorCode,
        'scope_denied',
      );
      final mv = await c.call('move_item', {
        'item': fx.ids['mail'],
        'folder': 'Deploy',
      });
      expect(mv.isError, isFalse, reason: mv.text);
      expect(
        fx.liso.items.find(fx.ids['mail']!)!.item.folderId,
        fx.deployFolder,
      );
      final cross = await c.call('move_item', {
        'item': fx.ids['mail'],
        'vault': 'Family',
      });
      expect(cross.isError, isFalse, reason: cross.text);
      expect(cross.data['vault_id'], fx.otherVault);
      await c.close();
      final d = await client(
        prof(approval: ApprovalMode.none, write: true, delete: true),
      );
      expect(
        (await d.call('delete_item_permanently', {
          'item': fx.ids['trashed'],
        })).data['permanent'],
        true,
      );
      expect(fx.liso.items.find(fx.ids['trashed']!), isNull);
      await d.close();
    });

    test(
      'scope: a folder profile cannot move items out or delete its folder',
      () async {
        final c = await client(
          prof(approval: ApprovalMode.none, write: true, folders: ['Deploy']),
        );
        expect(
          (await c.call('move_item', {
            'item': fx.ids['db'],
            'folder': 'none',
          })).errorCode,
          'scope_denied',
        );
        expect(
          (await c.call('delete_folder', {'folder': 'Deploy'})).errorCode,
          'scope_denied',
        );
        expect(
          (await c.call('create_folder', {'name': 'Other'})).errorCode,
          'scope_denied',
        );
        expect(
          (await c.call('rename_folder', {
            'folder': 'Deploy',
            'name': 'Elsewhere',
          })).errorCode,
          'scope_denied',
        );
        expect(
          (await c.call('restore_item', {'item': fx.ids['trashed']})).errorCode,
          'not_found',
        );
        await c.close();
      },
    );
  });

  group('folders and vaults', () {
    test('list, create, rename, delete folders; list vaults', () async {
      final c = await client(prof(approval: ApprovalMode.none, write: true));
      final f = await c.call('create_folder', {'name': 'Infra'});
      expect(f.isError, isFalse, reason: f.text);
      expect(
        (await c.call('rename_folder', {
          'folder': 'Infra',
          'name': 'Infrastructure',
        })).data['name'],
        'Infrastructure',
      );
      final list = (await c.call('list_folders')).data['folders']! as List;
      expect([
        for (final x in list) (x as Map)['name'],
      ], containsAll(['Deploy', 'Infrastructure']));
      expect(
        (await c.call('delete_folder', {
          'folder': 'Infrastructure',
        })).data['deleted'],
        true,
      );
      final vaults = (await c.call('list_vaults')).data['vaults']! as List;
      expect(vaults, hasLength(2));
      await c.close();
      final v = await client(prof(vaults: ['Family']));
      expect((await v.call('list_vaults')).data['vaults'], hasLength(1));
      expect((await v.call('list_folders')).data['folders'], isEmpty);
      await v.close();
    });
  });

  group('files', () {
    test('need --files; upload, list, get inline, rename, move', () async {
      final none = await client(prof(approval: ApprovalMode.none, write: true));
      expect((await none.call('list_files')).errorCode, 'scope_denied');
      await none.close();
      final c = await client(
        prof(approval: ApprovalMode.none, write: true, files: true),
      );
      final up = await c.call('upload_file', {
        'text': 'hello file',
        'name': 'notes.txt',
        'mime': 'text/plain',
      });
      expect(up.isError, isFalse, reason: up.text);
      final id = up.data['id']! as String;
      expect((await c.call('list_files')).data['count'], 1);
      final got = await c.call('get_file', {'file': id});
      expect(got.data['text'], 'hello file');
      expect(
        (await c.call('rename_file', {
          'file': id,
          'name': 'n2.txt',
        })).data['name'],
        'n2.txt',
      );
      expect(
        (await c.call('move_file', {
          'file': id,
          'folder': 'Deploy',
        })).data['folder'],
        'Deploy',
      );
      expect(
        (await c.call('get_file', {'file': id, 'save_to': '/tmp/x'})).errorCode,
        'scope_denied',
      );
      expect(
        (await c.call('delete_file', {'file': id})).errorCode,
        'scope_denied',
        reason: 'needs --delete',
      );
      await c.close();
      final d = await client(
        prof(
          approval: ApprovalMode.none,
          write: true,
          files: true,
          delete: true,
        ),
      );
      expect((await d.call('delete_file', {'file': id})).data['deleted'], true);
      expect((await d.call('list_files')).data['count'], 0);
      await d.close();
    });

    test('save_to and path stay inside the profile file directory', () async {
      final dir = Directory('${tmp.path}/files')..createSync();
      File('${dir.path}/in.txt').writeAsStringSync('from disk');
      File('${tmp.path}/outside.txt').writeAsStringSync('nope');
      final real = dir.resolveSymbolicLinksSync();
      final c = await client(
        prof(
          approval: ApprovalMode.none,
          write: true,
          files: true,
          fileDir: real,
        ),
      );
      final up = await c.call('upload_file', {'path': 'in.txt'});
      expect(up.isError, isFalse, reason: up.text);
      expect(
        (await c.call('upload_file', {'path': '../outside.txt'})).errorCode,
        'scope_denied',
      );
      final id = up.data['id']! as String;
      final saved = await c.call('get_file', {
        'file': id,
        'save_to': 'out/../copy.txt',
      });
      expect(saved.isError, isFalse, reason: saved.text);
      expect(File('$real/copy.txt').readAsStringSync(), 'from disk');
      if (!Platform.isWindows) {
        expect(File('$real/copy.txt').statSync().mode & 0x1ff, 0x180);
      }
      expect(
        (await c.call('get_file', {
          'file': id,
          'save_to': 'copy.txt',
        })).errorCode,
        'exists',
      );
      expect(
        (await c.call('get_file', {
          'file': id,
          'save_to': '${tmp.path}/escape.txt',
        })).errorCode,
        'scope_denied',
      );
      if (!Platform.isWindows) {
        Link('$real/link').createSync(tmp.path);
        expect(
          (await c.call('get_file', {
            'file': id,
            'save_to': 'link/escape.txt',
          })).errorCode,
          'scope_denied',
        );
      }
      await c.close();
    });

    test('a file holding the recovery phrase is blocked', () async {
      final c = await client(
        prof(approval: ApprovalMode.none, write: true, files: true),
      );
      await fx.liso.files.upload(
        fx.liso.personalVaultId,
        utf8.encode('backup: ${fx.phrase}'),
        name: 'b.txt',
        mime: 'text/plain',
      );
      expect(
        (await c.call('get_file', {'file': 'b.txt'})).errorCode,
        'blocked',
      );
      await c.close();
      expect(c.rawLines.join(), isNot(contains(fx.phrase)));
    });

    test('profiles limited by tags see no files', () async {
      await fx.liso.files.upload(
        fx.liso.personalVaultId,
        utf8.encode('x'),
        name: 'x.txt',
      );
      final c = await client(prof(files: true, tags: ['ci']));
      expect((await c.call('list_files')).data['count'], 0);
      await c.close();
    });
  });

  group('members and devices', () {
    test('member tools need --share and a shared vault; remove also needs --delete', () async {
      final no = await client(prof(approval: ApprovalMode.none));
      expect(
        (await no.call('list_members', {'vault': 'Family'})).errorCode,
        'scope_denied',
      );
      await no.close();
      final c = await client(
        prof(approval: ApprovalMode.none, share: true, write: true),
      );
      expect(
        (await c.call('list_members', {'vault': 'Family'})).errorCode,
        'unsupported',
      );
      expect(
        (await c.call('invite_member', {
          'vault': 'Family',
          'liso_id': 'x',
        })).errorCode,
        'unsupported',
      );
      expect(
        (await c.call('remove_member', {
          'vault': 'Family',
          'account_id': 'a',
        })).errorCode,
        'scope_denied',
      );
      expect(
        (await c.call('invite_member', {
          'vault': 'Family',
          'liso_id': 'x',
          'role': 'owner',
        })).errorCode,
        anyOf('invalid_arguments', 'unsupported'),
      );
      await c.close();
    });

    test('devices: list only, never approve or revoke', () async {
      final c = await client(prof());
      final r = await c.call('list_devices');
      // local-only vault: no server to ask; the call fails cleanly
      expect(r['rpcError'], isNull);
      expect(
        (await c.call('revoke_device', {'id': 'x'}))['rpcError'],
        isNotNull,
      );
      expect(
        (await c.call('approve_device', {'id': 'x'}))['rpcError'],
        isNotNull,
      );
      await c.close();
    });
  });

  group('health and breach', () {
    test(
      'health_report lists weak and reused items in scope without values',
      () async {
        await fx.liso.items.create(
          vaultId: fx.liso.personalVaultId,
          templateId: 'liso.login',
          title: 'Weak one',
          values: {'password': 'abc'},
        );
        await fx.liso.items.create(
          vaultId: fx.liso.personalVaultId,
          templateId: 'liso.login',
          title: 'Reuse A',
          values: {'password': 'same-pw-123456'},
        );
        await fx.liso.items.create(
          vaultId: fx.liso.personalVaultId,
          templateId: 'liso.login',
          title: 'Reuse B',
          values: {'password': 'same-pw-123456'},
        );
        await fx.liso.items.create(
          vaultId: fx.otherVault,
          templateId: 'liso.login',
          title: 'Reuse C',
          values: {'password': 'db-secret-1'},
        );
        final a = FakeApprover();
        final c = await client(
          prof(approval: ApprovalMode.firstUse),
          approvers: [a],
        );
        final r = await c.call('health_report');
        expect(r.isError, isFalse, reason: r.text);
        final counts = r.data['counts']! as Map;
        expect(counts['weak'], greaterThanOrEqualTo(1));
        expect(counts['reused'], greaterThanOrEqualTo(2));
        expect(jsonEncode(r.data), isNot(contains('same-pw-123456')));
        await c.call('health_report');
        expect(
          a.requests,
          hasLength(1),
          reason: 'first-use: the report asks once per session',
        );
        await c.close();
        // a vault-scoped profile does not learn about reuse with items outside its scope
        final p = await client(
          prof(approval: ApprovalMode.none, vaults: ['Family']),
        );
        final pr = await p.call('health_report');
        expect(
          ((pr.data['issues']! as Map)['reused'] as List?) ?? const [],
          isEmpty,
        );
        await p.close();
      },
    );

    test('check_breach uses k-anonymity and asks except in trusted mode', () async {
      final requested = <String>[];
      final mock = MockClient((req) async {
        requested.add(req.url.toString());
        final hash = HibpClient.sha1Hex('db-secret-1');
        return http.Response(
          '${hash.substring(5)}:42\r\n0000000000000000000000000000000000A:0\r\n',
          200,
        );
      });
      final a = FakeApprover();
      final c = await client(
        prof(approval: ApprovalMode.writes),
        approvers: [a],
        httpClient: () => mock,
      );
      final r = await c.call('check_breach', {'item': fx.ids['db']});
      expect(r.isError, isFalse, reason: r.text);
      final res = (r.data['results']! as List).single as Map;
      expect(res['breach_count'], 42);
      expect(a.requests.single.action, ApprovalAction.external);
      expect(
        requested.single,
        endsWith('/range/${HibpClient.sha1Hex('db-secret-1').substring(0, 5)}'),
      );
      expect(jsonEncode(r.data), isNot(contains('db-secret-1')));
      await c.close();
    });
  });

  group('deny and pause', () {
    test('a pause also stops calls the approval mode allows', () async {
      final a = FakeApprover();
      final pauses = MemoryApprovalPauses()
        ..pause(
          'p',
          DateTime.now().add(const Duration(hours: 1)),
          'Evil\u202e\nphone',
        );
      final c = await client(
        prof(approval: ApprovalMode.none),
        approvers: [a],
        pauses: pauses,
      );
      final r = await c.call('get_secret', {'item': fx.ids['db']});
      expect(r.errorCode, 'approval_denied');
      expect(r.text, contains('paused by the user on Evil phone'));
      expect(r.text, isNot(contains('\u202e')));
      expect(a.requests, isEmpty);
      // Tools that need no authorization (listing) still work.
      expect((await c.call('list_items', {})).isError, isFalse);
      await c.close();
      expect(readAudit(auditPath), contains('"approver":"pause"'));
    });
  });

  group('run_with_secrets', () {
    test('needs --exec', () async {
      final c = await client(prof(approval: ApprovalMode.none));
      final r = await c.call('run_with_secrets', {
        'command': ['/bin/echo'],
        'env': {'X': 'liso://Prod DB/password'},
      });
      expect(r.errorCode, 'scope_denied');
      await c.close();
    });

    test('resolves references and redacts values from the output', () async {
      final a = FakeApprover();
      final c = await client(
        prof(approval: ApprovalMode.firstUse, exec: true),
        approvers: [a],
      );
      final r = await c.call('run_with_secrets', {
        'command': [
          '/bin/sh',
          '-c',
          r'echo "pw=$PW user=$U"; printf %s "$PW" | base64; echo "len=${#PW}" >&2; exit 3',
        ],
        'env': {
          'PW': 'liso://Personal vault/Prod DB/password',
          'U': 'liso://Prod DB/username',
        },
        'reason': 'connect',
      });
      if (r.errorCode == 'not_found') {
        // the personal vault has no name in the fixture: use the 2-part form
        final r2 = await c.call('run_with_secrets', {
          'command': [
            '/bin/sh',
            '-c',
            r'echo "pw=$PW user=$U"; printf %s "$PW" | base64; echo "len=${#PW}" >&2; exit 3',
          ],
          'env': {
            'PW': 'liso://${fx.liso.personalVaultId}/Prod DB/password',
            'U': 'liso://Prod DB/username',
          },
        });
        expect(r2.isError, isFalse, reason: r2.text);
        _checkRun(r2);
      } else {
        expect(r.isError, isFalse, reason: r.text);
        _checkRun(r);
      }
      expect(a.requests.first.action, ApprovalAction.exec);
      expect(a.requests.first.detail, contains('/bin/sh'));
      await c.close();
      final audit = readAudit(auditPath);
      expect(audit, isNot(contains('db-secret-1')));
      expect(audit, contains('"command":"sh"'));
    }, testOn: '!windows');

    test('blocked names and Liso secrets never reach a command', () async {
      final c = await client(prof(approval: ApprovalMode.none, exec: true));
      expect(
        (await c.call('run_with_secrets', {
          'command': ['/bin/echo'],
          'env': {'X': 'liso://Prod DB/recovery phrase'},
        })).errorCode,
        'blocked',
      );
      expect(
        (await c.call('run_with_secrets', {
          'command': ['/bin/echo'],
          'env': {'X': 'liso://Backup words/password'},
        })).errorCode,
        'blocked',
      );
      expect(
        (await c.call('run_with_secrets', {
          'command': ['/bin/echo'],
          'env': {'X': 'liso://Old login/password'},
        })).errorCode,
        'blocked',
      );
      expect(
        (await c.call('run_with_secrets', {
          'command': ['/bin/echo'],
          'env': {'X': 'liso://Personal mail/password'},
        })).isError,
        isFalse,
      );
      expect(
        (await c.call('run_with_secrets', {
          'command': ['/bin/echo'],
          'env': {'LISO_SESSION': 'liso://Prod DB/password'},
        })).errorCode,
        'invalid_arguments',
      );
      expect(
        (await c.call('run_with_secrets', {
          'command': ['/bin/echo'],
          'env': {'X': 'https://x'},
        })).errorCode,
        'invalid_arguments',
      );
      await c.close();
      expect(c.rawLines.join(), isNot(contains(fx.phrase)));
      expect(c.rawLines.join(), isNot(contains(fx.password)));
    }, testOn: '!windows');

    test('out-of-scope references are not found', () async {
      final c = await client(
        prof(approval: ApprovalMode.none, exec: true, folders: ['Deploy']),
      );
      final r = await c.call('run_with_secrets', {
        'command': ['/bin/echo'],
        'env': {'X': 'liso://Personal mail/password'},
      });
      expect(r.errorCode, 'not_found');
      await c.close();
    }, testOn: '!windows');
  });

  test('ApprovalPolicy table', () {
    final each = ApprovalPolicy(ApprovalMode.each);
    final first = ApprovalPolicy(ApprovalMode.firstUse);
    final writes = ApprovalPolicy(ApprovalMode.writes);
    final none = ApprovalPolicy(ApprovalMode.none);
    for (final c in ApprovalCategory.values) {
      expect(each.needsPrompt(c, itemIds: ['a']), isTrue);
      expect(none.needsPrompt(c, itemIds: ['a']), isFalse);
    }
    expect(writes.needsPrompt(ApprovalCategory.read), isFalse);
    expect(writes.needsPrompt(ApprovalCategory.report), isFalse);
    expect(writes.needsPrompt(ApprovalCategory.write), isTrue);
    expect(writes.needsPrompt(ApprovalCategory.external), isTrue);
    expect(first.needsPrompt(ApprovalCategory.read, itemIds: ['a']), isTrue);
    first.approved(ApprovalCategory.read, itemIds: ['a']);
    expect(first.needsPrompt(ApprovalCategory.read, itemIds: ['a']), isFalse);
    expect(
      first.needsPrompt(ApprovalCategory.read, itemIds: ['a', 'b']),
      isTrue,
    );
    expect(first.needsPrompt(ApprovalCategory.write, itemIds: ['a']), isTrue);
    first.approved(ApprovalCategory.destructive, itemIds: ['a']);
    expect(
      first.needsPrompt(ApprovalCategory.destructive, itemIds: ['a']),
      isTrue,
    );
  });

  test('desktop-app grants (Approve for 15 min) are capped and only for reads and changes', () async {
    var now = DateTime(2026, 1, 1);
    final a = FakeApprover(grant: const Duration(hours: 2));
    final chain = ApprovalRace([a], now: () => now);
    ApprovalRequest req(ApprovalAction act) =>
        ApprovalRequest(action: act, tool: 't', profile: 'p', itemId: 'i');
    await chain.approve(req(ApprovalAction.read));
    await chain.approve(req(ApprovalAction.read));
    expect(a.requests, hasLength(1));
    now = now.add(const Duration(minutes: 16));
    await chain.approve(req(ApprovalAction.read));
    expect(
      a.requests,
      hasLength(2),
      reason: 'app grants are capped at 15 minutes',
    );
    await chain.approve(req(ApprovalAction.delete));
    await chain.approve(req(ApprovalAction.delete));
    expect(a.requests, hasLength(4));
  });

  test('grants: own choice is only capped; approvers without a choice get --approve-for', () async {
    var now = DateTime(2026, 1, 1);
    ApprovalRequest req() =>
        ApprovalRequest(action: ApprovalAction.read, tool: 't', profile: 'p', itemId: 'i');
    // Desktop app (and remote devices) answering "Approve": no grant, even with --approve-for.
    final app = _IdApprover('desktop-app', grant: Duration.zero);
    final chain = ApprovalRace([app], approveFor: const Duration(hours: 1), now: () => now);
    await chain.approve(req());
    await chain.approve(req());
    expect(app.asked, 2);
    // "Approve for 15 min" from the app: honored, capped at --approve-for.
    final app2 = _IdApprover('desktop-app', grant: const Duration(hours: 8));
    final chain2 = ApprovalRace([app2], approveFor: const Duration(minutes: 30), now: () => now);
    await chain2.approve(req());
    now = now.add(const Duration(minutes: 29));
    await chain2.approve(req());
    expect(app2.asked, 1);
    now = now.add(const Duration(minutes: 2));
    await chain2.approve(req());
    expect(app2.asked, 2);
    // A remote answer with grant 0 and no explicit grant field still counts as "Approve".
    final remote = _IdApprover('remote:dev-1');
    final chain3 = ApprovalRace([remote], approveFor: const Duration(hours: 1), now: () => now);
    await chain3.approve(req());
    await chain3.approve(req());
    expect(remote.asked, 2);
    // Native dialog / elicitation (no grant choice): approval implies --approve-for.
    final native = _IdApprover('native-dialog');
    final chain4 = ApprovalRace([native], approveFor: const Duration(minutes: 5), now: () => now);
    await chain4.approve(req());
    await chain4.approve(req());
    expect(native.asked, 1);
    // ... and nothing without --approve-for.
    final native2 = _IdApprover('native-dialog');
    final chain5 = ApprovalRace([native2], now: () => now);
    await chain5.approve(req());
    await chain5.approve(req());
    expect(native2.asked, 2);
  });

  test('grants isolate different tools on the same item/field and reject item-less tools', () async {
    final now = DateTime(2026, 1, 1);
    final a = FakeApprover(grant: const Duration(minutes: 15));
    final chain = ApprovalRace([a], approveFor: const Duration(minutes: 15), now: () => now);

    // Write tools targeting the same item with null field must never share a grant.
    for (final tool in ['update_item', 'restore_item', 'move_item', 'attach_file', 'detach_file']) {
      await chain.approve(ApprovalRequest(action: ApprovalAction.write, tool: tool, profile: 'p', itemId: 'item-1'));
    }
    expect(a.requests, hasLength(5));

    // File write tools targeting the same fileId must not share a grant.
    await chain.approve(ApprovalRequest(action: ApprovalAction.write, tool: 'rename_file', profile: 'p', itemId: 'file-1'));
    await chain.approve(ApprovalRequest(action: ApprovalAction.write, tool: 'move_file', profile: 'p', itemId: 'file-1'));
    expect(a.requests, hasLength(7));

    // restore_item_version and update_item targeting the same item and field must not share a grant.
    await chain.approve(ApprovalRequest(action: ApprovalAction.write, tool: 'update_item', profile: 'p', itemId: 'item-1', field: 'password'));
    await chain.approve(ApprovalRequest(action: ApprovalAction.write, tool: 'restore_item_version', profile: 'p', itemId: 'item-1', field: 'password'));
    expect(a.requests, hasLength(9));

    // get_item / get_totp must not collide with get_secret even if field labels match.
    await chain.approve(ApprovalRequest(action: ApprovalAction.read, tool: 'get_item', profile: 'p', itemId: 'item-1', field: 'all fields'));
    await chain.approve(ApprovalRequest(action: ApprovalAction.read, tool: 'get_secret', profile: 'p', itemId: 'item-1', field: 'all fields'));
    await chain.approve(ApprovalRequest(action: ApprovalAction.read, tool: 'get_totp', profile: 'p', itemId: 'item-1', field: 'one-time code'));
    await chain.approve(ApprovalRequest(action: ApprovalAction.read, tool: 'get_secret', profile: 'p', itemId: 'item-1', field: 'one-time code'));
    expect(a.requests, hasLength(13));

    // Item-less tools (health_report, decrypt_text) are never grantable and never collide.
    final health = ApprovalRequest(action: ApprovalAction.read, tool: 'health_report', profile: 'p');
    final decrypt = ApprovalRequest(action: ApprovalAction.read, tool: 'decrypt_text', profile: 'p');
    expect(health.grantable, isFalse);
    expect(decrypt.grantable, isFalse);
    expect(health.grantKey, isNot(decrypt.grantKey));
    await chain.approve(health);
    await chain.approve(health);
    await chain.approve(decrypt);
    await chain.approve(decrypt);
    expect(a.requests, hasLength(17));
  });

  test('redactSecrets covers encodings', () {
    const s = 'p@ss w/rd';
    final text =
        'a $s b ${base64.encode(utf8.encode(s))} c ${Uri.encodeComponent(s)} d '
        '${utf8.encode(s).map((x) => x.toRadixString(16).padLeft(2, '0')).join()}';
    final r = redactSecrets(text, [s]);
    expect(r, isNot(contains(s)));
    expect(r, isNot(contains(base64.encode(utf8.encode(s)))));
    expect(r, isNot(contains(Uri.encodeComponent(s))));
    expect('[redacted]'.allMatches(r), hasLength(4));
  });

  test('SecretRef parsing', () {
    final r = SecretRef.parse('liso://Work%20Vault/GitHub%2FCI/token');
    expect(r.vault, 'Work Vault');
    expect(r.item, 'GitHub/CI');
    expect(r.field, 'token');
    final two = SecretRef.parse('liso://GitHub/password');
    expect(two.vault, isNull);
    for (final bad in [
      'liso://',
      'liso://a',
      'liso://a/b/c/d',
      'liso://a//b',
      'op://a/b/c',
    ]) {
      expect(() => SecretRef.parse(bad), throwsFormatException, reason: bad);
    }
  });
}

void _checkRun(Map<String, Object?> r) {
  final d = r.data;
  expect(d['exit_code'], 3);
  expect(d['stdout'], contains('pw=[redacted]'));
  expect(d['stdout'], contains('user=[redacted]'));
  expect(d['stdout'], isNot(contains('db-secret-1')));
  expect(
    d['stdout'],
    isNot(contains(base64.encode(utf8.encode('db-secret-1')))),
  );
  expect(d['stderr'], contains('len=11'));
}

/// An approver that approves as [id] with [grant].
class _IdApprover implements Approver {
  _IdApprover(this.id, {this.grant});

  @override
  final String id;
  final Duration? grant;
  int asked = 0;

  @override
  Future<bool> isAvailable() async => true;

  @override
  Future<ApprovalDecision> request(ApprovalRequest r) async {
    asked++;
    return ApprovalDecision(approved: true, approver: id, grant: grant);
  }
}
