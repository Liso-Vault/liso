// SPDX-License-Identifier: Apache-2.0
import 'dart:convert';
import 'dart:io';

import 'package:liso_contracts/liso_contracts.dart';
import 'package:liso_legacy_v1/liso_legacy_v1.dart';
import 'package:liso_sdk/liso_sdk.dart';
import 'package:test/test.dart';

import 'support.dart';

void main() {
  final fixtures = '$repoRoot/dart/liso_legacy_v1/test/fixtures';
  late String v1Mnemonic;
  late String v1CipherText;
  late String v1CipherPlain;

  setUpAll(() {
    final vec = jsonDecode(
      File('$fixtures/vectors.json').readAsStringSync(),
    ) as Map<String, Object?>;
    v1Mnemonic = ((vec['wallets']! as List).first as Map)['mnemonic'] as String;
    final ct = vec['cipher_tool_text']! as Map;
    v1CipherText = ct['base64'] as String;
    v1CipherPlain = ct['plaintext'] as String;
  });

  group('quillDeltaToMarkdown', () {
    test('inline and block attributes', () {
      final md = quillDeltaToMarkdown([
        {'insert': 'Title'},
        {
          'insert': '\n',
          'attributes': {'header': 1},
        },
        {
          'insert': 'bold',
          'attributes': {'bold': true},
        },
        {'insert': ' and '},
        {
          'insert': 'link',
          'attributes': {'link': 'https://x.dev'},
        },
        {'insert': '\none'},
        {
          'insert': '\n',
          'attributes': {'list': 'ordered'},
        },
        {'insert': 'two'},
        {
          'insert': '\n',
          'attributes': {'list': 'ordered'},
        },
        {'insert': 'item'},
        {
          'insert': '\n',
          'attributes': {'list': 'bullet'},
        },
        {'insert': 'done'},
        {
          'insert': '\n',
          'attributes': {'list': 'checked'},
        },
        {
          'insert': {'image': 'x.png'},
        },
        {'insert': 'quote'},
        {
          'insert': '\n',
          'attributes': {'blockquote': true},
        },
      ]);
      expect(md.split('\n'), [
        '# Title',
        '**bold** and [link](https://x.dev)',
        '1. one',
        '2. two',
        '- item',
        '- [x] done',
        '> quote',
      ]);
    });
  });

  group('legacy v1 migration', () {
    late Liso liso;

    setUp(() async {
      liso = await openLiso();
      await liso.createAccount(password: 'pw');
    });

    tearDown(() => liso.close());

    test('maps the v1 fixture vault per PLAN §8.4', () async {
      final bytes = File('$fixtures/vault.liso').readAsBytesSync();
      expect(
        LegacyMigrationService.detect(bytes),
        isNot(LegacyFileKind.plainVaultJson),
      );
      final vault = liso.legacy.readLisoFile(bytes, v1Mnemonic);
      final plan = liso.legacy.plan(
        vault,
        attachmentFileIds: {'9b2cf535f27731c974343645a3985328': 'file-1'},
      );
      expect(plan.preview.items, vault.items.length);
      expect(plan.preview.hasSeedItem, isTrue);
      expect(plan.preview.trashed, 2); // trashed + soft-deleted
      expect(plan.folders.map((f) => f.nameValue), containsAll(['Travel']));
      expect(plan.templates, hasLength(2));
      final gymTpl = plan.templates.firstWhere(
        (t) => t.definition.title == 'Gym Membership',
      );
      expect(gymTpl.definition.id, 'user.${gymTpl.id}');

      ItemRecord byV1(String id) =>
          plan.items.firstWhere((i) => i.legacy?.v1Identifier == id);

      // seed item → protected legacy wallet, never reused as the v2 phrase
      final wallet = byV1('seed');
      expect(wallet.title, legacyWalletTitle);
      expect(wallet.protected, isTrue);
      expect(wallet.template.templateId, 'liso.v1.cryptoWallet');
      expect(wallet.notes, contains('move'));
      expect(wallet.fields.any((f) => f.type == 'mnemonicSeed'), isTrue);

      // built-in category → liso.v1.<category>, template keys as field ids
      final login = byV1('item-login-0001');
      expect(login.template.templateId, 'liso.v1.login');
      expect(login.template.packId, 'dev.liso.core-vault');
      expect(login.legacy!.v1GroupId, 'personal');
      expect(login.folderId, isNull); // built-in group → smart view
      expect(login.attachments, ['file-1']);
      expect(login.legacy!.attachmentRefs, [
        '"d41d8cd98f00b204e9800998ecf8427e-2"',
      ]);
      final totp = login.fields.firstWhere((f) => f.type == 'totp');
      expect(fieldValue(totp), anyOf(isNull, isA<Map<String, Object?>>()));

      // custom group → folder, custom category → user template, every field type kept
      final all = byV1('item-alltypes-0001');
      expect(
        all.folderId,
        plan.folders.firstWhere((f) => f.nameValue == 'Travel').id,
      );
      final types = all.fields.map((f) => f.type).toSet();
      expect(
        types,
        containsAll(<String>[
          'section',
          'mnemonicSeed',
          'textField',
          'textArea',
          'richText',
          'address',
          'date', //
          'time',
          'datetime',
          'phone',
          'email',
          'url',
          'password',
          'totp',
          'pin',
          'choices',
          'coordinates',
          'divider',
          'spacer',
          'tags',
          'number',
          'passport',
          'toggle',
          'slider',
        ]),
      );
      final rich = all.fields.firstWhere((f) => f.type == 'richText');
      expect(all.legacy!.richTextDelta![rich.id], isNotEmpty);
      expect(fieldValue(rich), isNot(startsWith('[{')));
      final date = fieldValue(all.fields.firstWhere((f) => f.type == 'date'));
      expect(date, anyOf('', matches(RegExp(r'^\d{4}-\d{2}-\d{2}$'))));
      expect(
        fieldValue(all.fields.firstWhere((f) => f.type == 'toggle')),
        isA<bool>(),
      );
      expect(
        fieldValue(all.fields.firstWhere((f) => f.type == 'tags')),
        isA<List<Object?>>(),
      );

      final gym = byV1('item-gym-0001');
      expect(gym.template.packId, 'user');
      expect(gym.template.templateId, gymTpl.definition.id);

      final otp = byV1('item-otp-0001');
      expect(otp.fields.where((f) => f.type == 'totp'), isNotEmpty);

      expect(byV1('item-deleted-0001').trashedAt, isNotNull);
      expect(byV1('item-trashed-0001').trashedAt, isNotNull);

      // every item survives the record codec
      for (final i in plan.items) {
        expect(
          decodeRecordPlaintext(encodeRecordPlaintext(i), 'item'),
          isA<ItemRecord>(),
        );
      }

      final preview = await liso.legacy.commit(plan);
      expect(preview.items, plan.items.length);
      expect(
        liso.items.list().length + liso.items.list(trashed: true).length,
        plan.items.length,
      );
      expect(liso.folders.list(liso.personalVaultId), isNotEmpty);
      expect(
        LegacyMigrationService.describe(plan),
        isNot(contains(v1Mnemonic)),
      );
    });

    test('plain JSON export and a typed v1 phrase without seed item', () {
      final bytes = File('$fixtures/vault.plain.json').readAsBytesSync();
      final vault = liso.legacy.readPlainJson(bytes);
      final plan = liso.legacy.plan(vault, v1Mnemonic: v1Mnemonic);
      final wallets = plan.items.where((i) => i.title == legacyWalletTitle);
      expect(wallets, hasLength(1));
    });

    test('Cipher Tool falls back to v1 with the v1 phrase', () {
      final r = liso.cipherTool.decryptText(
        v1CipherText,
        v1Mnemonic: v1Mnemonic,
      );
      expect(r.wasV1, isTrue);
      expect(r.value, v1CipherPlain);
      expect(
        liso.legacy.decryptV1CipherText(v1CipherText, v1Mnemonic),
        v1CipherPlain,
      );
    });
  });
}
