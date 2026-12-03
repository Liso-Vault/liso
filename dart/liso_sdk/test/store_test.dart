// SPDX-License-Identifier: Apache-2.0
import 'dart:io';
import 'dart:typed_data';

import 'package:liso_sdk/io.dart';
import 'package:liso_sdk/liso_sdk.dart';
import 'package:test/test.dart';

import 'support.dart';

StoredVault _vault(String id) => StoredVault(
  vaultId: id,
  kind: 'personal',
  role: 'owner',
  ownerAccountId: 'acc',
  currentEpoch: 1,
  sealedKeys: {'1': 'entry'},
  lastSeq: 3,
  maxSeqSeen: 4,
  localKeys: {'1': 'local'},
);

StoredRecord _rec(String v, String id, {bool dirty = false, Uint8List? ct}) =>
    StoredRecord(
      vaultId: v,
      recordId: id,
      recordType: 'item',
      ciphertext: ct ?? Uint8List.fromList([1, 2, 3]),
      rev: dirty ? 2 : 1,
      keyEpoch: 1,
      serverRev: 1,
      seq: 7,
      dirty: dirty,
      baseCiphertext: dirty ? Uint8List.fromList([9]) : null,
      baseEpoch: 1,
      fileIds: dirty ? ['f1'] : const [],
    );

void conformance(String name, Future<LocalStore> Function() make) {
  group(name, () {
    late LocalStore s;
    setUp(() async {
      s = await make();
      await s.open();
    });
    tearDown(() => s.close());

    test('meta', () async {
      expect(await s.getMeta('k'), isNull);
      await s.putMeta('k', 'v');
      expect(await s.getMeta('k'), 'v');
      await s.putMeta('k', null);
      expect(await s.getMeta('k'), isNull);
    });

    test('vaults, records, pending mutations, blobs', () async {
      await s.putVault(_vault('v1'));
      await s.putVault(_vault('v2'));
      final v = (await s.vault('v1'))!;
      expect(v.lastSeq, 3);
      expect(v.maxSeqSeen, 4);
      expect(v.localKeys, {'1': 'local'});
      expect(await s.vaults(), hasLength(2));

      await s.putRecords([
        _rec('v1', 'a'),
        _rec('v1', 'b', dirty: true),
        _rec('v2', 'c'),
      ]);
      expect(await s.records('v1'), hasLength(2));
      final b = (await s.record('v1', 'b'))!;
      expect(b.dirty, isTrue);
      expect(b.baseCiphertext, [9]);
      expect(b.fileIds, ['f1']);
      expect((await s.dirtyRecords('v1')).single.recordId, 'b');
      final tomb = _rec('v1', 'a')
        ..ciphertext = null
        ..deletedAt = 5;
      await s.putRecords([tomb]);
      expect((await s.record('v1', 'a'))!.isDeleted, isTrue);
      expect((await s.record('v1', 'a'))!.deletedAt, 5);

      await s.putPendingMutation(
        PendingMutation(
          vaultId: 'v1',
          recordId: 'b',
          mutationId: 'm1',
          recordType: 'item',
          expectedRev: 1,
          keyEpoch: 1,
          ciphertext: null,
          fileIds: ['f1'],
          attempts: 2,
          createdAt: 9,
        ),
      );
      final m = (await s.pendingMutation('v1', 'b'))!;
      expect(m.isDelete, isTrue);
      expect(m.attempts, 2);
      expect(m.fileIds, ['f1']);
      expect(await s.pendingMutations('v1'), hasLength(1));
      await s.deletePendingMutation('v1', 'b');
      expect(await s.pendingMutations('v1'), isEmpty);

      await s.putFileBlob('v1', 'f', Uint8List.fromList([4, 5]));
      expect(await s.fileBlob('v1', 'f'), [4, 5]);
      await s.deleteFileBlob('v1', 'f');
      expect(await s.fileBlob('v1', 'f'), isNull);

      await s.deleteRecord('v1', 'b');
      expect(await s.record('v1', 'b'), isNull);

      await s.putFileBlob('v2', 'g', Uint8List(1));
      await s.deleteVault('v2');
      expect(await s.vault('v2'), isNull);
      expect(await s.records('v2'), isEmpty);
      expect(await s.fileBlob('v2', 'g'), isNull);

      await s.transaction(() async => s.putMeta('t', '1'));
      expect(await s.getMeta('t'), '1');
      await s.wipe();
      expect(await s.vaults(), isEmpty);
      expect(await s.getMeta('t'), isNull);
    });
  });
}

void main() {
  conformance('MemoryLocalStore', () async => MemoryLocalStore());
  conformance(
    'SqliteLocalStore (memory)',
    () async => SqliteLocalStore(':memory:'),
  );

  test(
    'SqliteLocalStore persists to a file and rolls back failed transactions',
    () async {
      final dir = await Directory.systemTemp.createTemp('liso-sqlite-');
      final path = '${dir.path}/liso.db';
      var s = SqliteLocalStore(path);
      await s.open();
      await s.putVault(_vault('v1'));
      await expectLater(
        s.transaction(() async {
          await s.putMeta('x', '1');
          throw StateError('boom');
        }),
        throwsStateError,
      );
      expect(await s.getMeta('x'), isNull);
      await s.close();
      s = SqliteLocalStore(path);
      await s.open();
      expect((await s.vault('v1'))!.sealedKeys, {'1': 'entry'});
      await s.close();
      await dir.delete(recursive: true);
    },
  );

  test('a full account on SqliteLocalStore survives reopen', () async {
    final dir = await Directory.systemTemp.createTemp('liso-sqlite-');
    final keys = InMemorySecureKeyStore();
    var l = await openLiso(
      store: SqliteLocalStore('${dir.path}/a.db'),
      keyStore: keys,
    );
    await l.createAccount(password: 'pw');
    await l.items.create(templateId: 'liso.login', title: 'on disk');
    await l.close();
    l = await openLiso(
      store: SqliteLocalStore('${dir.path}/a.db'),
      keyStore: keys,
    );
    await l.unlockWithPassword('pw');
    expect(l.items.list().single.item.title, 'on disk');
    await l.close();
    await dir.delete(recursive: true);
  });

  test('FileSecureKeyStore', () async {
    final dir = await Directory.systemTemp.createTemp('liso-ks-');
    final ks = FileSecureKeyStore('${dir.path}/sub/keys.json');
    expect(await ks.read('a'), isNull);
    await ks.write('a', Uint8List.fromList([1, 2]));
    expect(await FileSecureKeyStore('${dir.path}/sub/keys.json').read('a'), [
      1,
      2,
    ]);
    if (!Platform.isWindows) {
      final mode =
          (await File('${dir.path}/sub/keys.json').stat()).mode & 0x1ff;
      expect(mode, 0x180); // 0600
    }
    await ks.delete('a');
    expect(await ks.read('a'), isNull);
    expect(await ks.supportsBiometric, isFalse);
    await dir.delete(recursive: true);
  });
}
