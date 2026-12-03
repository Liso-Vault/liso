// SPDX-License-Identifier: Apache-2.0
import 'dart:typed_data';

import 'package:liso_contracts/liso_contracts.dart';
import 'package:liso_sdk/liso_sdk.dart';
import 'package:test/test.dart';

import 'support.dart';

void main() {
  late Liso liso;
  late FakeClock clock;
  late String v;

  setUp(() async {
    clock = FakeClock();
    liso = await openLiso(
      store: MemoryLocalStore(),
      keyStore: InMemorySecureKeyStore(),
      clock: clock,
    );
    await liso.createAccount(password: 'correct horse');
    v = liso.personalVaultId;
  });

  tearDown(() => liso.close());

  Uint8List bytes(int n) =>
      Uint8List.fromList(List.generate(n, (i) => i % 251));

  test('upload into a folder, list by folder, rename, move', () async {
    final work = await liso.folders.create(v, 'Work');
    final root = await liso.files.upload(v, bytes(10), name: 'root.txt');
    clock.advance(const Duration(seconds: 1));
    final inWork = await liso.files.upload(
      v,
      bytes(20),
      name: 'w.txt',
      folderId: work.id,
    );
    expect(root.schema, LisoRecordSchemas.fileManifest);
    expect(LisoRecordSchemas.fileManifest, 2);
    expect(root.folderId, isNull);
    expect(root.toJson().containsKey('folder_id'), isFalse);
    expect(inWork.folderId, work.id);

    // Default list keeps returning every file.
    expect(liso.files.list(v).map((f) => f.fileId), [
      inWork.fileId,
      root.fileId,
    ]);
    expect(liso.files.list(v, allFolders: false).map((f) => f.fileId), [
      root.fileId,
    ]);
    expect(
      liso.files
          .list(v, folderId: work.id, allFolders: false)
          .map((f) => f.fileId),
      [inWork.fileId],
    );

    final renamed = await liso.files.rename(v, inWork.fileId, 'notes.txt');
    expect(renamed.nameValue, 'notes.txt');
    expect(renamed.fileId, inWork.fileId);
    expect(renamed.folderId, work.id);
    expect(renamed.sealedDek, inWork.sealedDek);
    expect(liso.files.manifest(v, inWork.fileId)!.nameValue, 'notes.txt');
    expect(await liso.files.download(v, inWork.fileId), bytes(20));

    final moved = await liso.files.move(v, inWork.fileId, null);
    expect(moved.folderId, isNull);
    expect(moved.nameValue, 'notes.txt');
    expect(liso.files.list(v, folderId: work.id, allFolders: false), isEmpty);
    await liso.files.move(v, root.fileId, work.id);
    expect(liso.files.manifest(v, root.fileId)!.folderId, work.id);
  });

  test('rejects unknown folders, unknown files and bad names', () async {
    final m = await liso.files.upload(v, bytes(5), name: 'a.bin');
    const missing = '0193a5c1-0000-7abc-8def-0000000000ff';
    expect(
      () => liso.files.upload(v, bytes(5), name: 'b.bin', folderId: missing),
      throwsA(isA<LisoNotFoundException>()),
    );
    expect(
      () => liso.files.move(v, m.fileId, missing),
      throwsA(isA<LisoNotFoundException>()),
    );
    expect(
      () => liso.files.rename(v, missing, 'x'),
      throwsA(isA<LisoNotFoundException>()),
    );
    expect(() => liso.files.rename(v, m.fileId, ''), throwsArgumentError);
    expect(
      () => liso.files.rename(v, m.fileId, 'x' * 256),
      throwsArgumentError,
    );
    expect(liso.files.manifest(v, m.fileId)!.nameValue, 'a.bin');
  });

  test('deleting a folder moves its files to the parent', () async {
    final parent = await liso.folders.create(v, 'Parent');
    final child = await liso.folders.create(v, 'Child', parentId: parent.id);
    final a = await liso.files.upload(
      v,
      bytes(5),
      name: 'a',
      folderId: child.id,
    );
    final b = await liso.files.upload(
      v,
      bytes(5),
      name: 'b',
      folderId: parent.id,
    );

    await liso.folders.delete(v, child.id);
    expect(liso.files.manifest(v, a.fileId)!.folderId, parent.id);
    expect(liso.files.manifest(v, b.fileId)!.folderId, parent.id);

    await liso.folders.delete(v, parent.id);
    expect(liso.files.manifest(v, a.fileId)!.folderId, isNull);
    expect(liso.files.manifest(v, b.fileId)!.folderId, isNull);
    expect(liso.files.list(v, allFolders: false), hasLength(2));
  });

  test('schema 1 manifests read at the root and upgrade on rewrite', () async {
    final m = await liso.files.upload(v, bytes(5), name: 'old.bin');
    final v1 = FileManifestRecord.fromJson({...m.toJson(), 'schema': 1});
    await liso.engine.put(v, v1);
    expect(liso.files.manifest(v, m.fileId)!.schema, 1);
    expect(liso.files.list(v, allFolders: false).single.fileId, m.fileId);

    final r = await liso.files.rename(v, m.fileId, 'new.bin');
    expect(r.schema, 2);
    expect(r.toJson().containsKey('folder_id'), isFalse);
  });

  test('a file in a folder that no longer exists lists at the root', () async {
    final f = await liso.folders.create(v, 'Gone');
    final m = await liso.files.upload(v, bytes(5), name: 'x', folderId: f.id);
    // Simulate another device deleting the folder without moving the file.
    await liso.engine.delete(v, f.id);
    expect(liso.files.folderOf(v, liso.files.manifest(v, m.fileId)!), isNull);
    expect(liso.files.list(v, allFolders: false).single.fileId, m.fileId);
  });
}
