// SPDX-License-Identifier: Apache-2.0
import 'package:liso_contracts/liso_contracts.dart';

import '../core/errors.dart';
import '../core/ids.dart';
import '../liso.dart';
import 'items.dart';

/// Folders (nested by `parent_id`) inside a vault.
class FolderService {
  FolderService(this.liso);

  final Liso liso;

  List<FolderRecord> list(String vaultId) =>
      liso.engine.payloads<FolderRecord>(vaultId).toList()..sort(
        (a, b) =>
            a.nameValue.toLowerCase().compareTo(b.nameValue.toLowerCase()),
      );

  FolderRecord? get(String vaultId, String folderId) {
    final p = liso.engine.get(vaultId, folderId)?.payload;
    return p is FolderRecord ? p : null;
  }

  Future<FolderRecord> create(
    String vaultId,
    String name, {
    String? parentId,
    String? icon,
    String? color,
  }) async {
    final now = liso.clock.nowMs();
    final f = FolderRecord(
      schema: LisoRecordSchemas.folder,
      id: newUuidV7(clock: liso.clock),
      nameValue: name,
      parentId: parentId,
      icon: icon,
      color: color,
      createdAt: now,
      updatedAt: now,
    );
    await liso.engine.put(vaultId, f);
    return f;
  }

  Future<FolderRecord> update(
    String vaultId,
    String folderId, {
    String? name,
    String? icon,
    String? color,
    String? parentId,
    bool clearParent = false,
  }) async {
    final f =
        get(vaultId, folderId) ??
        (throw LisoNotFoundException('no folder $folderId'));
    if (parentId == folderId) {
      throw const LisoStateException('a folder cannot contain itself');
    }
    final next = FolderRecord.fromJson({
      ...f.toJson(),
      'name': ?name,
      'icon': ?icon,
      'color': ?color,
      if (parentId != null || clearParent)
        'parent_id': clearParent ? null : parentId,
      'updated_at': liso.clock.nowMs(),
    });
    await liso.engine.put(vaultId, next);
    return next;
  }

  /// Deletes the folder; its items, files and sub-folders move to its parent.
  Future<void> delete(String vaultId, String folderId) async {
    final f =
        get(vaultId, folderId) ??
        (throw LisoNotFoundException('no folder $folderId'));
    for (final c in list(vaultId).where((c) => c.parentId == folderId)) {
      await update(
        vaultId,
        c.id,
        parentId: f.parentId,
        clearParent: f.parentId == null,
      );
    }
    for (final i in liso.items.list(vaultId: vaultId, folderId: folderId)) {
      await liso.items.moveToFolder(vaultId, i.item.id, f.parentId);
    }
    for (final i in liso.items.list(
      vaultId: vaultId,
      folderId: folderId,
      trashed: true,
    )) {
      await liso.items.save(
        vaultId,
        patchItem(i.item, {'folder_id': f.parentId}),
      );
    }
    for (final m
        in liso.files.list(vaultId).where((m) => m.folderId == folderId)) {
      await liso.files.move(vaultId, m.fileId, f.parentId);
    }
    await liso.engine.delete(vaultId, folderId);
  }
}
