// SPDX-License-Identifier: Apache-2.0
import 'dart:convert';
import 'dart:io';

import 'package:liso_cli/liso_cli.dart';
import 'package:liso_contracts/liso_contracts.dart';
import 'package:liso_crypto/liso_crypto.dart' as cr;
import 'package:test/test.dart';

import 'mcp_support.dart';
import 'support.dart';

/// M1bc / M1d: ways around the recovery-phrase, master-password and key-material hard blocks.
void main() {
  late McpFixture fx;
  late Directory tmp;
  late String auditPath;

  setUp(() async {
    fx = McpFixture();
    await fx.setUp();
    tmp = await Directory.systemTemp.createTemp('liso-guard-');
    auditPath = '${tmp.path}/audit.jsonl';
  });
  tearDown(() async {
    await fx.tearDown();
    await tmp.delete(recursive: true);
  });

  Future<String> item(String title, Map<String, Object?> values, {String notes = ''}) async =>
      (await fx.liso.items.create(templateId: 'liso.login', title: title, values: values, notes: notes)).id;

  Future<void> expectBlocked(McpClient c, String id, {String? field, String? because}) async {
    final r = await c.call('get_secret', {'item': id, 'field': ?field});
    expect(r.errorCode, 'blocked', reason: because ?? r.text);
    expect(r.text, isNot(contains(fx.phrase.split(' ')[3])));
  }

  group('recovery phrase', () {
    test('different whitespace, case, numbering and punctuation', () async {
      final w = fx.phrase.split(' ');
      final variants = {
        'upper': fx.phrase.toUpperCase(),
        'newlines': w.join('\n'),
        'tabs+double': w.join('\t  '),
        'numbered': [for (var i = 0; i < w.length; i++) '${i + 1}. ${w[i]}'].join('\n'),
        'commas': w.join(', '),
        'dashes': w.join('-'),
        'title case': w.map((x) => '${x[0].toUpperCase()}${x.substring(1)}').join(' '),
        'run together': w.join(),
        'four-letter abbreviations': w.map((x) => x.length > 4 ? x.substring(0, 4) : x).join(' '),
        'fullwidth': String.fromCharCodes(fx.phrase.codeUnits.map((c) => c == 0x20 ? 0x3000 : c + 0xfee0)),
        'zero-width joiners': w.join(' ​'),
        'embedded in text': 'backup words for the wallet: ${fx.phrase} (keep offline)',
        'json': jsonEncode({'words': w}),
      };
      final a = FakeApprover();
      final c = McpClient(fixture: fx, auditPath: auditPath, approvers: [a]);
      await c.initialize();
      for (final e in variants.entries) {
        final id = await item('v ${e.key}', {'password': e.value});
        await expectBlocked(c, id, because: e.key);
      }
      await c.close();
    });

    test('split across fields, notes and title of one item', () async {
      final w = fx.phrase.split(' ');
      final a = FakeApprover();
      final c = McpClient(fixture: fx, auditPath: auditPath, approvers: [a]);
      await c.initialize();
      final split = await item('split', {'username': w.take(6).join(' '), 'password': w.skip(6).join(' ')});
      await expectBlocked(c, split, field: 'password');
      await expectBlocked(c, split, field: 'username');
      final notes = await item('notes', {'password': w.skip(4).join(' ')}, notes: w.take(4).join(' '));
      await expectBlocked(c, notes);
      final viaTitle = await item(w.take(5).join(' '), {'password': w.skip(5).join(' ')});
      await expectBlocked(c, viaTitle);
      await c.close();
    });

    test('hex and base64 forms (of the phrase text and of its entropy)', () async {
      final entropy = cr.mnemonicToEntropy(fx.phrase);
      final variants = {
        'base64 text': base64.encode(utf8.encode(fx.phrase)),
        'base64url text in a sentence': 'blob=${base64Url.encode(utf8.encode(fx.phrase))};',
        'hex text': cr.toHex(cr.utf8Bytes(fx.phrase)),
        'hex entropy': cr.toHex(entropy),
        'HEX entropy with colons': cr.toHex(entropy).toUpperCase().replaceAllMapped(RegExp('..'), (m) => '${m[0]}:'),
        'base64 entropy': base64.encode(entropy),
        'double base64': base64.encode(utf8.encode(base64.encode(utf8.encode(fx.phrase)))),
      };
      final c = McpClient(fixture: fx, auditPath: auditPath, approvers: [FakeApprover()]);
      await c.initialize();
      for (final e in variants.entries) {
        final id = await item('enc ${e.key}', {'password': e.value});
        await expectBlocked(c, id, because: e.key);
      }
      await c.close();
    });

    test('another valid phrase and ordinary passphrases still work', () async {
      final other = cr.generateMnemonic();
      final c = McpClient(fixture: fx, auditPath: auditPath, approvers: [FakeApprover()]);
      await c.initialize();
      final w = await item('wallet', {'password': other});
      expect((await c.call('get_secret', {'item': w})).data['value'], other);
      final pp = await item('pp', {'password': 'abandon-ability-able-about-above-absent-absorb-abstract'});
      expect((await c.call('get_secret', {'item': pp})).isError, isFalse);
      await c.close();
    });

    test('list_items hides titles and tags that carry the phrase', () async {
      await fx.liso.items.create(templateId: 'liso.login', title: 'seed ${fx.phrase}', values: const {'password': 'x'});
      final c = McpClient(fixture: fx, auditPath: auditPath);
      await c.initialize();
      final r = await c.call('list_items');
      expect(r.isError, isFalse, reason: r.text);
      expect(jsonEncode(r), isNot(contains(fx.phrase)));
      expect(jsonEncode(r), contains('[hidden by Liso]'));
      await c.close();
    });
  });

  group('master password', () {
    test('with a label prefix, extra whitespace, on one line of several, or base64', () async {
      final pw = fx.password;
      final variants = {
        'prefix': 'master: $pw',
        'trailing newline': '$pw\n',
        'padded': '   $pw  ',
        'multi-line': 'user: me\npass: x\n$pw\n',
        'base64': base64.encode(utf8.encode(pw)),
      };
      final c = McpClient(fixture: fx, auditPath: auditPath, approvers: [FakeApprover()]);
      await c.initialize();
      for (final e in variants.entries) {
        final id = await item('pw ${e.key}', {'password': e.value});
        final r = await c.call('get_secret', {'item': id});
        expect(r.errorCode, 'blocked', reason: e.key);
        expect(r.text, isNot(contains(pw)));
      }
      // in a non-default field
      final u = await item('pw user', {'username': pw, 'password': 'fine'});
      expect((await c.call('get_secret', {'item': u, 'field': 'username'})).errorCode, 'blocked');
      await c.close();
    });
  });

  group('key material', () {
    test('uppercase hex with separators, wrapped base64, base64 inside JSON', () async {
      final amk = fx.liso.keys.amk;
      final variants = {
        'HEX:': cr.toHex(amk).toUpperCase().replaceAllMapped(RegExp('..'), (m) => '${m[0]}:'),
        'wrapped b64': base64.encode(amk).replaceAllMapped(RegExp('.{10}'), (m) => '${m[0]}\n'),
        'json b64': jsonEncode({'k': base64.encode(amk)}),
        'b64 of hex': base64.encode(utf8.encode(cr.toHex(amk))),
      };
      final c = McpClient(fixture: fx, auditPath: auditPath, approvers: [FakeApprover()]);
      await c.initialize();
      for (final e in variants.entries) {
        final id = await item('key ${e.key}', {'password': e.value});
        expect((await c.call('get_secret', {'item': id})).errorCode, 'blocked', reason: e.key);
      }
      await c.close();
    });

    test('agent tokens and session keys never leave', () async {
      final tok = AgentToken(cr.toBase64Url(cr.randomBytes(8)), cr.randomBytes(32)).encode();
      final id = await item('tok', {'password': 'token=$tok'});
      final c = McpClient(fixture: fx, auditPath: auditPath, approvers: [FakeApprover()]);
      await c.initialize();
      expect((await c.call('get_secret', {'item': id})).errorCode, 'blocked');
      await c.close();
    });
  });

  group('names', () {
    test('labels and titles are matched inside longer text', () async {
      final base = await fx.liso.items.create(templateId: 'liso.login', title: 'Bank', values: const {'password': 'innocent-1'});
      final j = base.toJson();
      final fields = (j['fields']! as List).cast<Map<String, Object?>>();
      fields.firstWhere((f) => f['type'] == 'password')['label'] = 'Recovery phrase (backup)';
      await fx.liso.items.save(fx.liso.personalVaultId, ItemRecord.fromJson(j));
      final titled = await item('My Liso master password', {'password': 'innocent-2'});
      final c = McpClient(fixture: fx, auditPath: auditPath, approvers: [FakeApprover()]);
      await c.initialize();
      expect((await c.call('get_secret', {'item': base.id})).errorCode, 'blocked');
      expect((await c.call('get_secret', {'item': titled})).errorCode, 'blocked');
      expect((await c.call('get_secret', {'item': fx.ids['db'], 'field': 'Liso agent token'})).errorCode, 'blocked');
      await c.close();
    });
  });

  test('M1d: a blocked item looks like any other until the user approves', () async {
    final deny = FakeApprover(approve: false);
    final c = McpClient(fixture: fx, auditPath: auditPath, approvers: [deny]);
    await c.initialize();
    for (final key in ['phrase', 'master', 'amk', 'db']) {
      final r = await c.call('get_secret', {'item': fx.ids[key]});
      expect(r.errorCode, 'approval_denied', reason: key);
    }
    expect(deny.requests, hasLength(4), reason: 'the approver is asked first');
    await c.close();
  });

  test('foldText and bip39Runs', () {
    expect(foldText('ＡＢＣ Ünïcödé'), 'abc unicode');
    expect(bip39Runs('1) abandon, 2) ABILITY; zzz able'), [
      ['abandon', 'ability'],
      ['able'],
    ]);
    expect(bip39Runs('abandonability abst'), [
      ['abandon', 'ability', 'abstract'],
    ]);
  });
}
