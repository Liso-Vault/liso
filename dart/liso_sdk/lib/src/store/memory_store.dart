// SPDX-License-Identifier: Apache-2.0
import 'dart:typed_data';

import 'local_store.dart';

/// [LocalStore] in memory (tests, web previews, ephemeral sessions).
class MemoryLocalStore extends LocalStore {
  final Map<String, String> _meta = {};
  final Map<String, StoredVault> _vaults = {};
  final Map<String, Map<String, StoredRecord>> _records = {};
  final Map<String, Map<String, PendingMutation>> _pending = {};
  final Map<String, Uint8List> _blobs = {};

  @override
  Future<void> open() async {}

  @override
  Future<void> close() async {}

  @override
  Future<T> transaction<T>(Future<T> Function() body) => body();

  @override
  Future<String?> getMeta(String key) async => _meta[key];

  @override
  Future<void> putMeta(String key, String? value) async {
    if (value == null) {
      _meta.remove(key);
    } else {
      _meta[key] = value;
    }
  }

  @override
  Future<List<StoredVault>> vaults() async => [
    for (final v in _vaults.values) v.copy(),
  ];

  @override
  Future<StoredVault?> vault(String vaultId) async => _vaults[vaultId]?.copy();

  @override
  Future<void> putVault(StoredVault vault) async =>
      _vaults[vault.vaultId] = vault.copy();

  @override
  Future<void> deleteVault(String vaultId) async {
    _vaults.remove(vaultId);
    _records.remove(vaultId);
    _pending.remove(vaultId);
    _blobs.removeWhere((k, _) => k.startsWith('$vaultId/'));
  }

  @override
  Future<List<StoredRecord>> records(String vaultId) async => [
    for (final r in (_records[vaultId] ?? const {}).values) r.copy(),
  ];

  @override
  Future<StoredRecord?> record(String vaultId, String recordId) async =>
      _records[vaultId]?[recordId]?.copy();

  @override
  Future<void> putRecords(List<StoredRecord> records) async {
    for (final r in records) {
      (_records[r.vaultId] ??= {})[r.recordId] = r.copy();
    }
  }

  @override
  Future<void> deleteRecord(String vaultId, String recordId) async =>
      _records[vaultId]?.remove(recordId);

  @override
  Future<List<StoredRecord>> dirtyRecords(String vaultId) async => [
    for (final r in (_records[vaultId] ?? const {}).values)
      if (r.dirty) r.copy(),
  ];

  @override
  Future<List<PendingMutation>> pendingMutations(String vaultId) async =>
      (_pending[vaultId]?.values.toList() ?? [])
        ..sort((a, b) => a.createdAt.compareTo(b.createdAt));

  @override
  Future<PendingMutation?> pendingMutation(
    String vaultId,
    String recordId,
  ) async => _pending[vaultId]?[recordId];

  @override
  Future<void> putPendingMutation(PendingMutation m) async =>
      (_pending[m.vaultId] ??= {})[m.recordId] = m;

  @override
  Future<void> deletePendingMutation(String vaultId, String recordId) async =>
      _pending[vaultId]?.remove(recordId);

  @override
  Future<void> putFileBlob(
    String vaultId,
    String fileId,
    Uint8List bytes,
  ) async => _blobs['$vaultId/$fileId'] = Uint8List.fromList(bytes);

  @override
  Future<Uint8List?> fileBlob(String vaultId, String fileId) async =>
      _blobs['$vaultId/$fileId'];

  @override
  Future<void> deleteFileBlob(String vaultId, String fileId) async =>
      _blobs.remove('$vaultId/$fileId');

  @override
  Future<void> wipe() async {
    _meta.clear();
    _vaults.clear();
    _records.clear();
    _pending.clear();
    _blobs.clear();
  }
}
