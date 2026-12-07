// SPDX-License-Identifier: Apache-2.0
import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:liso_contracts/liso_contracts.dart';
import 'package:liso_crypto/liso_crypto.dart' as cr;

import '../core/errors.dart';
import '../core/ids.dart';
import '../core/mutex.dart';
import '../store/local_store.dart';
import 'keyring.dart';

/// Encrypts a payload as a spec §6 RecordBlob (canonical JSON from `liso_contracts`).
Uint8List sealRecord(
  EpochKeys keys, {
  required String vaultId,
  required String recordId,
  required String recordType,
  required int rev,
  required RecordPayload payload,
}) {
  if (payload.type != recordType) {
    throw LisoStateException('payload type ${payload.type} != $recordType');
  }
  final pt = encodeRecordPlaintext(payload);
  try {
    return cr.encryptRecord(
      recordKey: keys.recordKey,
      context: cr.RecordContext(
        vaultId: uuidBytes(vaultId),
        recordId: uuidBytes(recordId),
        recordType: recordType,
        keyEpoch: keys.epoch,
        rev: rev,
      ),
      plaintext: pt,
    );
  } finally {
    cr.wipe(pt);
  }
}

/// Decrypts and decodes a RecordBlob. Throws `LisoCryptoException` (auth_failed: wrong key or
/// tampered AAD) or [RecordCodecException] (bad JSON, type mismatch, schema too new).
RecordPayload openRecord(
  EpochKeys keys, {
  required String vaultId,
  required String recordId,
  required String recordType,
  required int rev,
  required Uint8List blob,
}) {
  final pt = cr.decryptRecord(
    recordKey: keys.recordKey,
    context: cr.RecordContext(
      vaultId: uuidBytes(vaultId),
      recordId: uuidBytes(recordId),
      recordType: recordType,
      keyEpoch: keys.epoch,
      rev: rev,
    ),
    blob: blob,
  );
  try {
    return decodeRecordPlaintext(pt, recordType);
  } finally {
    cr.wipe(pt);
  }
}

/// The record id a payload is stored under (RECORDS.md §2).
String? recordIdOf(RecordPayload p) => switch (p) {
  ItemRecord(:final id) => id,
  FolderRecord(:final id) => id,
  TemplateRecord(:final id) => id,
  FileManifestRecord(:final fileId) => fileId,
  VaultMetaRecord() => LisoSingletonRecordIds.vaultMeta,
  SettingsRecord() => LisoSingletonRecordIds.settings,
  GeneratorHistoryRecord() => LisoSingletonRecordIds.generatorHistory,
  InstalledPackRecord() => null,
};

/// A decrypted record in the in-RAM index.
class DecryptedRecord {
  DecryptedRecord({
    required this.vaultId,
    required this.recordId,
    required this.recordType,
    required this.payload,
    required this.rev,
    required this.serverRev,
    required this.dirty,
    required this.updatedAt,
    this.updatedByDevice,
    this.readOnlyJson,
  });

  final String vaultId;
  final String recordId;
  final String recordType;

  /// Null for tombstones and for records whose schema is too new ([readOnlyJson]).
  final RecordPayload? payload;
  final int rev;
  final int serverRev;
  final bool dirty;
  final int updatedAt;
  final String? updatedByDevice;

  /// For `schema_too_new` records: the raw JSON, to show read-only (never re-encrypt it).
  final Map<String, Object?>? readOnlyJson;

  bool get isDeleted => payload == null && readOnlyJson == null;
}

enum VaultChangeKind { upsert, delete, vaultAdded, vaultRemoved, reloaded }

class VaultChange {
  const VaultChange(
    this.kind,
    this.vaultId, {
    this.recordId,
    this.remote = false,
  });

  final VaultChangeKind kind;
  final String vaultId;
  final String? recordId;

  /// True when the change came from the server (another device or member).
  final bool remote;

  @override
  String toString() =>
      'VaultChange(${kind.name} $vaultId $recordId remote=$remote)';
}

/// Outcome of applying one server record.
enum RemoteApplyOutcome {
  applied,
  merged,
  keptLocal,
  unchanged,
  rollback,
  undecryptable,
}

/// A problem the engine reports without throwing (rollback, undecryptable record).
class VaultWarning {
  const VaultWarning(this.kind, this.vaultId, this.recordId, this.message);

  final String kind;
  final String vaultId;
  final String? recordId;
  final String message;

  @override
  String toString() => 'VaultWarning($kind $vaultId $recordId: $message)';
}

/// Local-first vault engine: ciphertext in the [LocalStore], plaintext only in the in-RAM
/// index, writes marked dirty for the sync engine, three-way merge of concurrent edits.
class VaultEngine {
  VaultEngine({
    required this.store,
    required this.keys,
    required this.deviceId,
    this.clock = const SystemClock(),
  });

  final LocalStore store;
  final KeyRing keys;
  final String deviceId;
  final Clock clock;

  final Mutex _lock = Mutex();
  final Map<String, StoredVault> _vaults = {};
  final Map<String, Map<String, DecryptedRecord>> _index = {};
  final _changes = StreamController<VaultChange>.broadcast();
  final _warnings = StreamController<VaultWarning>.broadcast();
  bool _closed = false;

  /// Called after every local write (the sync engine schedules a flush).
  void Function(String vaultId)? onLocalWrite;

  /// Opens a shared grant whose signer is someone else (set by the sharing layer).
  SharedGrantOpener? sharedGrantOpener;

  Stream<VaultChange> get changes => _changes.stream;
  Stream<VaultWarning> get warnings => _warnings.stream;

  /// Runs [body] while holding the engine lock (all `*Locked` methods require it).
  Future<T> exclusive<T>(Future<T> Function() body) => _lock.run(body);

  void _emit(VaultChange c) {
    if (!_closed) _changes.add(c);
  }

  void _warn(VaultWarning w) {
    if (!_closed) _warnings.add(w);
  }

  // ------------------------------------------------------------------ vaults

  List<StoredVault> get vaults => [for (final v in _vaults.values) v.copy()];

  StoredVault vault(String vaultId) =>
      _vaults[vaultId]?.copy() ??
      (throw LisoNotFoundException('unknown vault $vaultId'));

  StoredVault? vaultOrNull(String vaultId) => _vaults[vaultId]?.copy();

  /// Loads every stored vault, unlocks its keys and decrypts its records into RAM.
  Future<void> loadAll() => exclusive(() async {
    for (final v in await store.vaults()) {
      await _loadVaultLocked(v);
    }
  });

  Future<void> _loadVaultLocked(StoredVault v) async {
    if (await keys.unlockVault(v, openShared: sharedGrantOpener)) {
      await store.putVault(v);
    }
    _vaults[v.vaultId] = v;
    final idx = _index[v.vaultId] = {};
    for (final r in await store.records(v.vaultId)) {
      final d = _decryptRow(r);
      if (d != null) idx[r.recordId] = d;
    }
    _emit(VaultChange(VaultChangeKind.reloaded, v.vaultId));
  }

  /// Adds or updates a vault (keys, epoch, role) and loads its records. Caller holds the lock.
  Future<void> upsertVaultLocked(StoredVault v) async {
    final isNew = !_vaults.containsKey(v.vaultId);
    final existing = await store.vault(v.vaultId);
    if (existing != null) {
      v.lastSeq = existing.lastSeq;
      v.maxSeqSeen = existing.maxSeqSeen;
      v.localKeys = {...existing.localKeys, ...v.localKeys};
    }
    await keys.unlockVault(v, openShared: sharedGrantOpener);
    await store.putVault(v);
    if (isNew) {
      await _loadVaultLocked(v);
      _emit(VaultChange(VaultChangeKind.vaultAdded, v.vaultId));
    } else {
      _vaults[v.vaultId] = v;
      // records written under a new epoch may now decrypt
      final idx = _index[v.vaultId] ??= {};
      for (final r in await store.records(v.vaultId)) {
        if (idx.containsKey(r.recordId)) continue;
        final d = _decryptRow(r);
        if (d != null) idx[r.recordId] = d;
      }
    }
  }

  Future<void> upsertVault(StoredVault v) =>
      exclusive(() => upsertVaultLocked(v));

  /// Saves sync bookkeeping (seq) for a vault. Caller holds the lock.
  Future<void> saveVaultStateLocked(StoredVault v) async {
    _vaults[v.vaultId] = v;
    await store.putVault(v);
  }

  Future<void> removeVaultLocked(String vaultId) async {
    await store.deleteVault(vaultId);
    _vaults.remove(vaultId);
    _index.remove(vaultId);
    keys.removeVault(vaultId);
    _emit(VaultChange(VaultChangeKind.vaultRemoved, vaultId));
  }

  Future<void> removeVault(String vaultId) =>
      exclusive(() => removeVaultLocked(vaultId));

  // ------------------------------------------------------------------ reads

  DecryptedRecord? get(String vaultId, String recordId) {
    final d = _index[vaultId]?[recordId];
    return d == null || d.isDeleted ? null : d;
  }

  /// Live (non-deleted) records of [vaultId], optionally of one [type].
  Iterable<DecryptedRecord> records(String vaultId, {String? type}) =>
      (_index[vaultId]?.values ?? const <DecryptedRecord>[]).where(
        (d) => !d.isDeleted && (type == null || d.recordType == type),
      );

  Iterable<T> payloads<T extends RecordPayload>(String vaultId) =>
      records(vaultId).map((d) => d.payload).whereType<T>();

  DecryptedRecord? _decryptRow(StoredRecord r) {
    final ct = r.ciphertext;
    if (ct == null) {
      return DecryptedRecord(
        vaultId: r.vaultId,
        recordId: r.recordId,
        recordType: r.recordType,
        payload: null,
        rev: r.rev,
        serverRev: r.serverRev,
        dirty: r.dirty,
        updatedAt: r.updatedAt,
        updatedByDevice: r.updatedByDevice,
      );
    }
    if (!keys.has(r.vaultId, r.keyEpoch)) return null;
    try {
      final p = openRecord(
        keys.epoch(r.vaultId, r.keyEpoch),
        vaultId: r.vaultId,
        recordId: r.recordId,
        recordType: r.recordType,
        rev: r.rev,
        blob: ct,
      );
      return DecryptedRecord(
        vaultId: r.vaultId,
        recordId: r.recordId,
        recordType: r.recordType,
        payload: p,
        rev: r.rev,
        serverRev: r.serverRev,
        dirty: r.dirty,
        updatedAt: r.updatedAt,
        updatedByDevice: r.updatedByDevice,
      );
    } on RecordCodecException catch (e) {
      if (e.code == RecordCodecErrorCode.schemaTooNew && e.raw is Map) {
        return DecryptedRecord(
          vaultId: r.vaultId,
          recordId: r.recordId,
          recordType: r.recordType,
          payload: null,
          rev: r.rev,
          serverRev: r.serverRev,
          dirty: r.dirty,
          updatedAt: r.updatedAt,
          readOnlyJson: e.raw! as Map<String, Object?>,
        );
      }
      _warn(VaultWarning('undecodable', r.vaultId, r.recordId, e.code.name));
      return null;
    } on cr.LisoCryptoException catch (e) {
      _warn(VaultWarning('undecryptable', r.vaultId, r.recordId, e.code.wire));
      return null;
    }
  }

  RecordPayload? _payloadOf(StoredRecord r, {bool base = false}) {
    final ct = base ? r.baseCiphertext : r.ciphertext;
    if (ct == null) return null;
    final epoch = base ? r.baseEpoch : r.keyEpoch;
    return openRecord(
      keys.epoch(r.vaultId, epoch),
      vaultId: r.vaultId,
      recordId: r.recordId,
      recordType: r.recordType,
      rev: base ? r.serverRev : r.rev,
      blob: ct,
    );
  }

  void _index1(StoredRecord r, RecordPayload? payload) {
    (_index[r.vaultId] ??= {})[r.recordId] = DecryptedRecord(
      vaultId: r.vaultId,
      recordId: r.recordId,
      recordType: r.recordType,
      payload: payload,
      rev: r.rev,
      serverRev: r.serverRev,
      dirty: r.dirty,
      updatedAt: r.updatedAt,
      updatedByDevice: r.updatedByDevice,
    );
  }

  // ------------------------------------------------------------------ local writes

  /// Writes [payload] locally (encrypted, marked dirty) and asks the sync engine to flush.
  Future<DecryptedRecord> put(
    String vaultId,
    RecordPayload payload, {
    String? recordId,
    List<String> fileIds = const [],
  }) => exclusive(
    () => putLocked(vaultId, payload, recordId: recordId, fileIds: fileIds),
  );

  /// Writes a prepared batch while holding the engine lock. The builder can check current
  /// record snapshots before producing writes. Publish the index changes only after commit.
  Future<T> writeBatch<T>(
    T Function(
      List<(String, RecordPayload)> writes,
      List<(String, String)> deletes,
    )
    prepare,
  ) => exclusive(() async {
    if (_closed) throw const LisoStateException('vault engine is closed');
    final writes = <(String, RecordPayload)>[];
    final deletes = <(String, String)>[];
    final publish = <void Function()>[];
    final result = prepare(writes, deletes);
    if (writes.isEmpty && deletes.isEmpty) return result;
    await store.transaction(() async {
      for (final (vaultId, payload) in writes) {
        await _putLocked(vaultId, payload, publish: publish);
      }
      for (final (vaultId, recordId) in deletes) {
        await _deleteLocked(vaultId, recordId, publish: publish);
      }
    });
    for (final change in publish) {
      change();
    }
    return result;
  });

  Future<DecryptedRecord> putLocked(
    String vaultId,
    RecordPayload payload, {
    String? recordId,
    List<String> fileIds = const [],
  }) async {
    await _putLocked(vaultId, payload, recordId: recordId, fileIds: fileIds);
    return _index[vaultId]![recordId ?? recordIdOf(payload)]!;
  }

  Future<void> _putLocked(
    String vaultId,
    RecordPayload payload, {
    String? recordId,
    List<String> fileIds = const [],
    List<void Function()>? publish,
  }) async {
    final v =
        _vaults[vaultId] ??
        (throw LisoNotFoundException('unknown vault $vaultId'));
    if (v.role == VaultRole.viewer.wire) {
      throw const LisoStateException('this vault is read-only for you');
    }
    final id =
        recordId ??
        recordIdOf(payload) ??
        (throw const LisoStateException(
          'recordId is required for this record type',
        ));
    final row = await store.record(vaultId, id);
    final epochKeys = keys.epoch(vaultId, v.currentEpoch);
    final now = clock.nowMs();
    final StoredRecord next;
    if (row == null) {
      next = StoredRecord(
        vaultId: vaultId,
        recordId: id,
        recordType: payload.type,
        ciphertext: null,
        rev: 1,
        keyEpoch: v.currentEpoch,
      );
    } else {
      if (row.recordType != payload.type) {
        throw LisoStateException(
          'record $id is a ${row.recordType}, not a ${payload.type}',
        );
      }
      next = row;
      if (!row.dirty) {
        next.baseCiphertext = row.ciphertext;
        next.baseEpoch = row.keyEpoch;
      }
    }
    next.rev = next.serverRev + 1;
    next.keyEpoch = v.currentEpoch;
    next.ciphertext = sealRecord(
      epochKeys,
      vaultId: vaultId,
      recordId: id,
      recordType: payload.type,
      rev: next.rev,
      payload: payload,
    );
    next.dirty = !v.localOnly;
    if (v.localOnly) {
      next.serverRev = next.rev;
      next.baseCiphertext = null;
    }
    next.deletedAt = null;
    next.updatedAt = now;
    next.updatedByDevice = deviceId;
    next.fileIds = {...next.fileIds, ...fileIds}.toList();
    await _dropUnsentMutation(vaultId, id);
    await store.putRecords([next]);
    void updateIndex() {
      _index1(next, payload);
      _emit(VaultChange(VaultChangeKind.upsert, vaultId, recordId: id));
      if (!v.localOnly) onLocalWrite?.call(vaultId);
    }

    if (publish == null) {
      updateIndex();
    } else {
      publish.add(updateIndex);
    }
  }

  Future<void> _dropUnsentMutation(String vaultId, String recordId) async {
    final pm = await store.pendingMutation(vaultId, recordId);
    if (pm != null && pm.attempts == 0) {
      await store.deletePendingMutation(vaultId, recordId);
    }
  }

  /// Deletes a record locally (tombstone) and asks the sync engine to flush.
  Future<void> delete(String vaultId, String recordId) =>
      exclusive(() => deleteLocked(vaultId, recordId));

  Future<void> deleteLocked(String vaultId, String recordId) =>
      _deleteLocked(vaultId, recordId);

  Future<void> _deleteLocked(
    String vaultId,
    String recordId, {
    List<void Function()>? publish,
  }) async {
    void deliver(void Function() change) {
      if (publish == null) {
        change();
      } else {
        publish.add(change);
      }
    }

    final v =
        _vaults[vaultId] ??
        (throw LisoNotFoundException('unknown vault $vaultId'));
    if (v.role == VaultRole.viewer.wire) {
      throw const LisoStateException('this vault is read-only for you');
    }
    final row = await store.record(vaultId, recordId);
    if (row == null || (row.isDeleted && !row.dirty)) return;
    final pm = await store.pendingMutation(vaultId, recordId);
    if (v.localOnly ||
        (row.serverRev == 0 && (pm == null || pm.attempts == 0))) {
      await store.deletePendingMutation(vaultId, recordId);
      await store.deleteRecord(vaultId, recordId);
      deliver(() {
        _index[vaultId]?.remove(recordId);
        _emit(VaultChange(VaultChangeKind.delete, vaultId, recordId: recordId));
      });
      return;
    }
    if (!row.dirty) {
      row.baseCiphertext = row.ciphertext;
      row.baseEpoch = row.keyEpoch;
    }
    row.ciphertext = null;
    row.rev = row.serverRev + 1;
    row.dirty = true;
    row.deletedAt = clock.nowMs();
    row.updatedAt = row.deletedAt!;
    row.updatedByDevice = deviceId;
    await _dropUnsentMutation(vaultId, recordId);
    await store.putRecords([row]);
    deliver(() {
      _index1(row, null);
      _emit(VaultChange(VaultChangeKind.delete, vaultId, recordId: recordId));
      onLocalWrite?.call(vaultId);
    });
  }

  /// Re-encrypts the local version of a dirty record under the vault's current epoch (after a
  /// `stale_key_epoch` rejection). Caller holds the lock.
  Future<void> reencryptLocked(String vaultId, String recordId) async {
    final v = _vaults[vaultId]!;
    final row = await store.record(vaultId, recordId);
    if (row == null ||
        row.ciphertext == null ||
        row.keyEpoch == v.currentEpoch) {
      return;
    }
    final p = _payloadOf(row)!;
    row.keyEpoch = v.currentEpoch;
    row.ciphertext = sealRecord(
      keys.epoch(vaultId, v.currentEpoch),
      vaultId: vaultId,
      recordId: recordId,
      recordType: row.recordType,
      rev: row.rev,
      payload: p,
    );
    await store.putRecords([row]);
  }

  /// Rewrites every record still encrypted under an older epoch (after a key rotation; PLAN §5.4
  /// "background re-encryption"). Returns how many records were queued.
  Future<int> reencryptOldEpochs(String vaultId) => exclusive(() async {
    final v = _vaults[vaultId]!;
    var n = 0;
    for (final row in await store.records(vaultId)) {
      if (row.ciphertext == null || row.keyEpoch >= v.currentEpoch) continue;
      final RecordPayload? p;
      try {
        p = _payloadOf(row);
      } on Object {
        continue;
      }
      if (p == null) continue;
      await putLocked(vaultId, p, recordId: row.recordId, fileIds: row.fileIds);
      n++;
    }
    return n;
  });

  // ------------------------------------------------------------------ remote apply (sync)

  /// Applies one server record (from a change feed, socket event or conflict answer).
  /// Merges with a dirty local version three ways (RECORDS.md §4). Caller holds the lock.
  Future<RemoteApplyOutcome> applyRemoteLocked(
    String vaultId,
    VaultRecord r,
  ) async {
    final row = await store.record(vaultId, r.recordId);
    if (row != null && r.rev < row.serverRev) {
      _warn(
        VaultWarning(
          'rollback',
          vaultId,
          r.recordId,
          'server sent rev ${r.rev} after rev ${row.serverRev}',
        ),
      );
      return RemoteApplyOutcome.rollback;
    }
    if (row != null && r.rev == row.serverRev) {
      if (row.seq != r.seq && !row.dirty) {
        row.seq = r.seq;
        await store.putRecords([row]);
      }
      return RemoteApplyOutcome.unchanged;
    }
    final remoteCt = r.ciphertext == null ? null : unb64(r.ciphertext!);
    RecordPayload? remote;
    if (remoteCt != null) {
      try {
        remote = openRecord(
          keys.epoch(vaultId, r.keyEpoch),
          vaultId: vaultId,
          recordId: r.recordId,
          recordType: r.recordType,
          rev: r.rev,
          blob: remoteCt,
        );
      } on RecordCodecException catch (e) {
        if (e.code != RecordCodecErrorCode.schemaTooNew) {
          _warn(VaultWarning('undecodable', vaultId, r.recordId, e.code.name));
          return RemoteApplyOutcome.undecryptable;
        }
        remote = null; // stored as-is, shown read-only
      } on cr.LisoCryptoException catch (e) {
        _warn(VaultWarning('undecryptable', vaultId, r.recordId, e.code.wire));
        return RemoteApplyOutcome.undecryptable;
      }
    }
    final cleanRow = StoredRecord(
      vaultId: vaultId,
      recordId: r.recordId,
      recordType: r.recordType,
      ciphertext: remoteCt,
      rev: r.rev,
      keyEpoch: r.keyEpoch,
      serverRev: r.rev,
      seq: r.seq,
      deletedAt: r.deletedAt,
      updatedAt: r.updatedAt,
      updatedByDevice: r.updatedByDevice,
    );

    Future<RemoteApplyOutcome> applyClean() async {
      await _storeClean(cleanRow);
      return RemoteApplyOutcome.applied;
    }

    if (row == null || !row.dirty) return applyClean();

    // Dirty local version: three-way merge.
    final local = row.ciphertext == null ? null : _payloadOf(row);
    if (local == null) {
      // local delete vs remote edit: the edit wins; both deleted: nothing to do
      return applyClean();
    }
    final v = _vaults[vaultId]!;
    final RecordPayload merged;
    if (remote == null) {
      if (remoteCt != null) {
        return applyClean(); // schema too new remotely: theirs wins
      }
      merged = local; // remote delete vs local edit: keep the edit (resurrect)
    } else {
      RecordPayload? base;
      try {
        base = row.baseCiphertext == null ? null : _payloadOf(row, base: true);
      } on Object {
        base = null;
      }
      try {
        merged = _bumpUpdatedAt(
          mergeRecord(base, local, remote).record,
          clock.nowMs(),
        );
      } on MergeException {
        return applyClean();
      }
      if (_sameContent(merged, remote)) return applyClean();
    }
    final next = StoredRecord(
      vaultId: vaultId,
      recordId: r.recordId,
      recordType: r.recordType,
      ciphertext: null,
      rev: r.rev + 1,
      keyEpoch: v.currentEpoch,
      serverRev: r.rev,
      seq: r.seq,
      updatedAt: clock.nowMs(),
      updatedByDevice: deviceId,
      dirty: true,
      baseCiphertext: remoteCt,
      baseEpoch: r.keyEpoch,
      fileIds: row.fileIds,
    );
    next.ciphertext = sealRecord(
      keys.epoch(vaultId, v.currentEpoch),
      vaultId: vaultId,
      recordId: r.recordId,
      recordType: r.recordType,
      rev: next.rev,
      payload: merged,
    );
    await _dropUnsentMutation(vaultId, r.recordId);
    await store.putRecords([next]);
    _index1(next, merged);
    _emit(
      VaultChange(
        VaultChangeKind.upsert,
        vaultId,
        recordId: r.recordId,
        remote: true,
      ),
    );
    onLocalWrite?.call(vaultId);
    return remote == null
        ? RemoteApplyOutcome.keptLocal
        : RemoteApplyOutcome.merged;
  }

  Future<void> _storeClean(StoredRecord cleanRow) async {
    final vaultId = cleanRow.vaultId;
    await store.deletePendingMutation(vaultId, cleanRow.recordId);
    await store.putRecords([cleanRow]);
    final d = _decryptRow(cleanRow);
    if (d != null) (_index[vaultId] ??= {})[cleanRow.recordId] = d;
    _emit(
      VaultChange(
        cleanRow.ciphertext == null
            ? VaultChangeKind.delete
            : VaultChangeKind.upsert,
        vaultId,
        recordId: cleanRow.recordId,
        remote: true,
      ),
    );
  }

  /// Replaces the local row with the server's version, discarding local changes (used when the
  /// server already holds the same tombstone). Caller holds the lock.
  Future<void> forceApplyLocked(String vaultId, VaultRecord r) => _storeClean(
    StoredRecord(
      vaultId: vaultId,
      recordId: r.recordId,
      recordType: r.recordType,
      ciphertext: r.ciphertext == null ? null : unb64(r.ciphertext!),
      rev: r.rev,
      keyEpoch: r.keyEpoch,
      serverRev: r.rev,
      seq: r.seq,
      deletedAt: r.deletedAt,
      updatedAt: r.updatedAt,
      updatedByDevice: r.updatedByDevice,
    ),
  );

  /// The server no longer has a record this device synced before: write it again as new.
  /// Caller holds the lock.
  Future<void> resetToCreateLocked(String vaultId, String recordId) async {
    await store.deletePendingMutation(vaultId, recordId);
    final row = await store.record(vaultId, recordId);
    if (row == null) return;
    if (row.ciphertext == null) {
      await store.deleteRecord(vaultId, recordId);
      _index[vaultId]?.remove(recordId);
      return;
    }
    final p = _payloadOf(row)!;
    final v = _vaults[vaultId]!;
    row
      ..serverRev = 0
      ..rev = 1
      ..keyEpoch = v.currentEpoch
      ..baseCiphertext = null
      ..dirty = true;
    row.ciphertext = sealRecord(
      keys.epoch(vaultId, v.currentEpoch),
      vaultId: vaultId,
      recordId: recordId,
      recordType: row.recordType,
      rev: 1,
      payload: p,
    );
    await store.putRecords([row]);
  }

  static bool _sameContent(RecordPayload a, RecordPayload b) {
    Map<String, Object?> strip(RecordPayload p) =>
        Map.of(p.toJson())..remove('updated_at');
    return canonicalRecordJson(strip(a)) == canonicalRecordJson(strip(b));
  }

  static RecordPayload _bumpUpdatedAt(RecordPayload p, int now) {
    final j = p.toJson();
    if (j.containsKey('updated_at')) {
      final cur = (j['updated_at']! as num).toInt();
      j['updated_at'] = cur > now ? cur : now;
      return RecordPayload.fromJson(j);
    }
    return p;
  }

  /// Marks a sent mutation as applied by the server. Caller holds the lock.
  Future<void> markAppliedLocked(PendingMutation m, VaultRecord applied) async {
    await store.deletePendingMutation(m.vaultId, m.recordId);
    final row = await store.record(m.vaultId, m.recordId);
    if (row == null) return;
    final sameContent =
        (row.ciphertext == null && m.ciphertext == null) ||
        (row.ciphertext != null &&
            m.ciphertext != null &&
            cr.bytesEqual(row.ciphertext!, m.ciphertext!));
    if (sameContent && row.rev == applied.rev) {
      row
        ..serverRev = applied.rev
        ..seq = applied.seq
        ..dirty = false
        ..baseCiphertext = null
        ..baseEpoch = 0
        ..fileIds = const []
        ..deletedAt = applied.deletedAt
        ..updatedAt = applied.updatedAt;
      if (row.ciphertext == null) {
        // tombstone confirmed: keep the row so a late older rev is recognised as stale
        row.rev = applied.rev;
      }
      await store.putRecords([row]);
      _index1(row, _index[m.vaultId]?[m.recordId]?.payload);
      return;
    }
    // Edited again while the mutation was in flight: the sent version is the new base and the
    // current local version is re-encrypted for the next rev.
    final local = row.ciphertext == null ? null : _payloadOf(row);
    row
      ..serverRev = applied.rev
      ..seq = applied.seq
      ..baseCiphertext = m.ciphertext
      ..baseEpoch = m.keyEpoch
      ..rev = applied.rev + 1
      ..dirty = true;
    if (local != null) {
      final v = _vaults[m.vaultId]!;
      row.keyEpoch = v.currentEpoch;
      row.ciphertext = sealRecord(
        keys.epoch(m.vaultId, v.currentEpoch),
        vaultId: m.vaultId,
        recordId: m.recordId,
        recordType: row.recordType,
        rev: row.rev,
        payload: local,
      );
    }
    await store.putRecords([row]);
    _index1(row, local);
  }

  /// Reverts a rejected local change to the last synced version. Caller holds the lock.
  Future<void> revertLocked(String vaultId, String recordId) async {
    await store.deletePendingMutation(vaultId, recordId);
    final row = await store.record(vaultId, recordId);
    if (row == null) return;
    if (row.serverRev == 0) {
      await store.deleteRecord(vaultId, recordId);
      _index[vaultId]?.remove(recordId);
    } else {
      row
        ..ciphertext = row.baseCiphertext
        ..keyEpoch = row.baseEpoch == 0 ? row.keyEpoch : row.baseEpoch
        ..rev = row.serverRev
        ..dirty = false
        ..baseCiphertext = null
        ..fileIds = const [];
      await store.putRecords([row]);
      final d = _decryptRow(row);
      if (d != null) _index[vaultId]![recordId] = d;
    }
    _emit(
      VaultChange(
        VaultChangeKind.upsert,
        vaultId,
        recordId: recordId,
        remote: true,
      ),
    );
  }

  /// Search over live items (titles, tags, URLs, notes, non-sensitive field values).
  List<ItemRecord> searchItems(
    String query, {
    String? vaultId,
    bool includeTrashed = false,
  }) {
    final q = query.trim().toLowerCase();
    final out = <ItemRecord>[];
    for (final vid in vaultId == null ? _index.keys : [vaultId]) {
      for (final item in payloads<ItemRecord>(vid)) {
        if (!includeTrashed && item.trashedAt != null) continue;
        if (q.isEmpty || _matches(item, q)) out.add(item);
      }
    }
    return out;
  }

  static bool _matches(ItemRecord i, String q) {
    if (i.title.toLowerCase().contains(q)) return true;
    if (i.notes.toLowerCase().contains(q)) return true;
    if (i.tags.any((t) => t.toLowerCase().contains(q))) return true;
    if (i.urls.any((u) => u.url.toLowerCase().contains(q))) return true;
    for (final f in i.fields) {
      if (f.sensitive) continue;
      final v = f.toJson()['value'];
      if (v is String && v.toLowerCase().contains(q)) return true;
      if (v is List && v.any((e) => '$e'.toLowerCase().contains(q))) {
        return true;
      }
    }
    return false;
  }

  /// Clears the in-RAM plaintext index (keys are disposed by the owner of [keys]).
  void clear() {
    _index.clear();
    _vaults.clear();
  }

  Future<void> close() async {
    _closed = true;
    await exclusive(() async => clear());
    await _changes.close();
    await _warnings.close();
  }

  /// Debug helper: canonical JSON of a payload.
  static String canonical(RecordPayload p) => jsonEncode(p.toJson());
}
