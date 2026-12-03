// SPDX-License-Identifier: Apache-2.0
import 'dart:convert';
import 'dart:typed_data';

import 'package:liso_contracts/liso_contracts.dart';
import 'package:liso_crypto/liso_crypto.dart' as cr;
import 'package:liso_sdk/liso_sdk.dart';
import 'package:liso_sdk/src/core/wire_formats.dart';
import 'package:test/test.dart';

import 'support.dart';

void main() {
  late Liso liso;
  late MemoryLocalStore store;
  late InMemorySecureKeyStore keyStore;
  late FakeClock clock;
  late String phrase;

  setUp(() async {
    store = MemoryLocalStore();
    keyStore = InMemorySecureKeyStore();
    clock = FakeClock();
    liso = await openLiso(store: store, keyStore: keyStore, clock: clock);
    phrase = await liso.createAccount(password: 'correct horse');
  });

  tearDown(() => liso.close());

  test('create account (local-only) and personal vault', () {
    expect(liso.state, LisoState.unlocked);
    expect(liso.isLocalOnly, isTrue);
    expect(Liso.validateRecoveryPhrase(phrase), isTrue);
    expect(phrase.split(' '), hasLength(12));
    expect(liso.lisoId, matches(RegExp(r'^[A-Z2-7]{4}(-[A-Z2-7]{4}){3}$')));
    expect(liso.engine.vaults, hasLength(1));
    expect(liso.engine.vault(liso.personalVaultId).localOnly, isTrue);
    expect(liso.sharing.vaultName(liso.personalVaultId), 'Personal');
    expect(
      () => liso.createAccount(password: 'x'),
      throwsA(isA<LisoStateException>()),
    );
  });

  test('store holds no plaintext', () async {
    await liso.items.create(
      templateId: 'liso.login',
      title: 'Bank',
      values: {'username': 'alice', 'password': 'pw-plain-123456'},
    );
    final rows = await store.records(liso.personalVaultId);
    for (final r in rows) {
      final s = latin1.decode(r.ciphertext ?? Uint8List(0), allowInvalid: true);
      expect(s.contains('pw-plain'), isFalse);
      expect(s.contains('Bank'), isFalse);
    }
    final meta = await store.getMeta(StoredAccount.metaKey);
    expect(meta!.contains('correct horse'), isFalse);
  });

  test(
    'items: template, edit, history, favorite, tags, search, trash, purge',
    () async {
      final v = liso.personalVaultId;
      final item = await liso.items.create(
        templateId: 'liso.login',
        title: 'Example',
        values: {
          'username': 'bob',
          'password': 'first-password',
          'website': 'https://ex.com',
        },
        tags: ['work'],
      );
      expect(item.template.packId, 'dev.liso.core-vault');
      expect(
        item.fields.map((f) => f.id),
        containsAll(['username', 'password', 'totp']),
      );
      final section = item.fields.firstWhere((f) => f.type == 'section');
      expect(
        item.fields.firstWhere((f) => f.id == 'email').section,
        section.id,
      );

      clock.advance(const Duration(minutes: 1));
      final edited = await liso.items.setField(
        v,
        item.id,
        'password',
        'second-password',
      );
      expect(
        fieldValue(edited.fields.firstWhere((f) => f.id == 'password')),
        'second-password',
      );
      expect(edited.passwordHistory.single.value, 'first-password');
      expect(edited.passwordHistory.single.fieldId, 'password');
      expect(edited.updatedAt, greaterThan(item.updatedAt));

      await liso.items.setFavorite(v, item.id, true);
      await liso.items.setProtected(v, item.id, true);
      await liso.items.setTags(v, item.id, ['work', 'bank', 'work']);
      final got = liso.items.get(v, item.id)!;
      expect(got.favorite, isTrue);
      expect(got.protected, isTrue);
      expect(got.tags.toSet(), {'work', 'bank'});
      expect(liso.items.tags(), ['bank', 'work']);
      expect(liso.items.search('example').single.id, item.id);
      expect(liso.items.list(favorite: true), hasLength(1));

      final custom = await liso.items.addField(
        v,
        item.id,
        type: 'pin',
        label: 'Door',
        value: '1234',
      );
      expect(custom.fields.last.sensitive, isTrue);

      await liso.items.trash(v, item.id);
      expect(liso.items.list(), isEmpty);
      expect(liso.items.list(trashed: true), hasLength(1));
      expect(await liso.items.purgeTrash(), 0);
      clock.advance(const Duration(days: 31));
      expect(await liso.items.purgeTrash(), 1);
      expect(liso.items.get(v, item.id), isNull);

      final b = await liso.items.create(
        templateId: 'liso.secure-note',
        title: 'n',
      );
      await liso.items.trash(v, b.id);
      await liso.items.restore(v, b.id);
      expect(liso.items.list(), hasLength(1));
    },
  );

  test('folders: nest, delete moves children up', () async {
    final v = liso.personalVaultId;
    final parent = await liso.folders.create(v, 'Work');
    final child = await liso.folders.create(v, 'Projects', parentId: parent.id);
    final item = await liso.items.create(
      templateId: 'liso.login',
      title: 'x',
      folderId: child.id,
    );
    expect(liso.folders.list(v).map((f) => f.nameValue), ['Projects', 'Work']);
    await liso.folders.update(v, child.id, name: 'Proj');
    await liso.folders.delete(v, child.id);
    expect(liso.items.get(v, item.id)!.folderId, parent.id);
    expect(liso.folders.list(v).single.id, parent.id);
  });

  test('lock zeroizes and password unlock reopens', () async {
    final v = liso.personalVaultId;
    await liso.items.create(templateId: 'liso.login', title: 'Kept');
    final amk = liso.keys.amk;
    await liso.lock();
    expect(liso.state, LisoState.locked);
    expect(amk.every((b) => b == 0), isTrue);
    expect(() => liso.engine, throwsA(isA<LisoLockedException>()));
    await expectLater(
      liso.unlockWithPassword('wrong'),
      throwsA(isA<LisoAuthException>()),
    );
    await liso.unlockWithPassword('correct horse');
    expect(liso.items.list(vaultId: v).single.item.title, 'Kept');
  });

  test('reopen from store after close', () async {
    await liso.items.create(templateId: 'liso.login', title: 'Persisted');
    await liso.lock();
    final again = await openLiso(
      store: store,
      keyStore: keyStore,
      clock: clock,
    );
    expect(again.state, LisoState.locked);
    await again.unlockWithPassword('correct horse');
    expect(again.items.list().single.item.title, 'Persisted');
  });

  test('biometric enable, cancel, unlock, disable', () async {
    await liso.enableBiometric();
    expect(liso.biometricEnabled, isTrue);
    await liso.lock();
    keyStore.biometricApproves = false;
    expect(await liso.unlockWithBiometric(), isFalse);
    keyStore.biometricApproves = true;
    expect(await liso.unlockWithBiometric(reason: 'Unlock'), isTrue);
    expect(liso.isUnlocked, isTrue);
    await liso.disableBiometric();
    expect(liso.biometricEnabled, isFalse);
  });

  test('change password and rotate recovery phrase', () async {
    await liso.changePassword('new password');
    expect(await liso.verifyPassword('correct horse'), isFalse);
    expect(await liso.verifyPassword('new password'), isTrue);
    final newPhrase = await liso.rotateRecoveryPhrase();
    expect(newPhrase, isNot(phrase));
    // the new recovery slot opens the AMK
    final seed = cr.mnemonicToSeed(newPhrase);
    final info = liso.account!.info;
    final slot = info.bundle.slots.firstWhere(
      (s) => s.type == SlotType.recovery,
    );
    final amk = cr.openRecoverySlot(
      recoveryKek: cr.deriveRecoveryKek(seed),
      slot: recoverySlotFromWire(slot),
      accountId: cr.uuidToBytes(info.accountId),
    );
    expect(amk, liso.keys.amk);
    expect(
      info.recoveryAuthPubkey,
      b64Of(cr.deriveRecoveryAuthKeyPair(seed).publicKey),
    );
    await liso.lock();
    await liso.unlockWithPassword('new password');
  });

  test('generator: policies, entropy, history', () async {
    final pw = liso.generator.generateWithPolicy('liso.policy.password');
    expect(pw.value, hasLength(20));
    expect(pw.entropyBits, greaterThan(100));
    final pp = liso.generator.generateWithPolicy('liso.policy.passphrase');
    expect(pp.value.split('-'), hasLength(6));
    expect(pp.entropyBits, closeTo(77.5, 0.5));
    final pin = liso.generator.generateWithPolicy('liso.policy.pin');
    expect(pin.value, matches(RegExp(r'^\d{6}$')));
    await liso.generator.addToHistory(pw, usedFor: 'x');
    await liso.generator.addToHistory(pp);
    expect(liso.generator.history().map((e) => e.value), [pp.value, pw.value]);
    await liso.generator.clearHistory();
    expect(liso.generator.history(), isEmpty);
  });

  test('health report finds reuse, weak, old, http, missing 2FA', () async {
    await liso.items.create(
      templateId: 'liso.login',
      title: 'A',
      values: {
        'password': 'Same-Strong-Password-123!',
        'website': 'http://a.example',
      },
    );
    await liso.items.create(
      templateId: 'liso.login',
      title: 'B',
      values: {'password': 'Same-Strong-Password-123!'},
    );
    await liso.items.create(
      templateId: 'liso.login',
      title: 'C',
      values: {'password': 'abc'},
    );
    clock.advance(const Duration(days: 400));
    final r = liso.health.report();
    expect(r.of(HealthIssueKind.reused).map((i) => i.title).toSet(), {
      'A',
      'B',
    });
    expect(r.of(HealthIssueKind.weak).single.title, 'C');
    expect(r.of(HealthIssueKind.insecureUrl).single.title, 'A');
    expect(r.of(HealthIssueKind.old), hasLength(3));
    expect(r.reuseGroups.single, hasLength(2));
    expect(r.score, lessThan(100));
    expect(
      r.issues.every((i) => !(i.detail ?? '').contains('Same-Strong')),
      isTrue,
    );
    final custom = liso.health.report(estimator: (_) => 4);
    expect(custom.of(HealthIssueKind.weak), isEmpty);
  });

  test('cipher tool: account key and passphrase', () {
    final t = liso.cipherTool.encryptText('secret text');
    expect(t, startsWith('LISO2T:'));
    expect(liso.cipherTool.decryptText(t).value, 'secret text');
    final p = liso.cipherTool.encryptText('shared', passphrase: 'pass');
    expect(liso.cipherTool.decryptText(p, passphrase: 'pass').value, 'shared');
    expect(
      () => liso.cipherTool.decryptText(p, passphrase: 'nope'),
      throwsA(isA<LisoAuthException>()),
    );
    final f = liso.cipherTool.encryptFile(Uint8List.fromList([1, 2, 3]));
    expect(liso.cipherTool.decryptFile(f).value, [1, 2, 3]);
    expect(
      () => liso.cipherTool.decryptText('aGVsbG8='),
      throwsA(isA<LisoUnsupportedException>()),
    );
  });

  test('exports: .liso roundtrip, plaintext needs acknowledgement', () async {
    final v = liso.personalVaultId;
    final folder = await liso.folders.create(v, 'F');
    await liso.items.create(
      templateId: 'liso.login',
      title: 'Exported',
      folderId: folder.id,
      values: {'username': 'u', 'password': 'p, "quoted"'},
    );
    final enc = liso.exports.exportEncrypted('export pass');
    expect(
      utf8.decode(enc, allowMalformed: true).contains('Exported'),
      isFalse,
    );
    final b = ExportService.readEncrypted(enc, 'export pass');
    expect(b.recordCount, greaterThanOrEqualTo(3));
    expect(
      () => ExportService.readEncrypted(enc, 'wrong'),
      throwsA(isA<LisoAuthException>()),
    );
    expect(await liso.exports.restore(b), 2);
    final restored = liso.items.list().where((i) => i.item.title == 'Exported');
    expect(restored, hasLength(2));
    expect(restored.map((i) => i.item.folderId).toSet(), hasLength(2));

    expect(
      () => liso.exports.exportCsv(acknowledgePlaintext: false),
      throwsA(isA<LisoPlaintextExportException>()),
    );
    final csv = liso.exports.exportCsv(acknowledgePlaintext: true);
    expect(csv.split('\r\n').first, startsWith('vault,folder,title'));
    expect(csv, contains('"p, ""quoted"""'));
    final json = liso.exports.exportPlainJson(acknowledgePlaintext: true);
    expect(jsonDecode(json), isA<Map<String, Object?>>());
  });

  test('files in local-only mode: blob store, range, delete', () async {
    final v = liso.personalVaultId;
    final data = Uint8List.fromList(List.generate(200000, (i) => i % 251));
    final m = await liso.files.upload(v, data, name: 'a.bin', chunkSize: 65536);
    expect(m.size, data.length);
    expect(await liso.files.download(v, m.fileId), data);
    expect(
      await liso.files.downloadRange(v, m.fileId, 65530, 20),
      data.sublist(65530, 65550),
    );
    expect(
      await liso.files.downloadRange(v, m.fileId, 199990, 10),
      data.sublist(199990),
    );
    final item = await liso.items.create(
      templateId: 'liso.login',
      title: 'with file',
    );
    await liso.files.attach(v, item.id, m.fileId);
    expect(liso.items.get(v, item.id)!.attachments, [m.fileId]);
    await liso.files.delete(v, m.fileId);
    expect(liso.files.list(v), isEmpty);
  });

  test('importer via packs maps to items', () async {
    const csv =
        'name,url,username,password,note\n'
        'Site,https://site.example/login,me,pw1,hello\n';
    final id = liso.importers.detect(csv) ?? 'chrome-csv';
    final plan = liso.importers.plan(id, csv);
    expect(plan.items, hasLength(1));
    final i = plan.items.single;
    expect(i.title, 'Site');
    expect(i.fields.where((f) => fieldValue(f) == 'pw1'), isNotEmpty);
    expect(await liso.importers.commit(plan), 1);
  });

  test('sign out wipes everything', () async {
    await liso.signOut();
    expect(liso.state, LisoState.noAccount);
    expect(await store.vaults(), isEmpty);
    expect(await store.getMeta(StoredAccount.metaKey), isNull);
  });
}

String b64Of(List<int> b) => base64Url.encode(b).replaceAll('=', '');
