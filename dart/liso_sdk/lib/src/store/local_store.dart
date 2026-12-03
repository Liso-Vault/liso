// SPDX-License-Identifier: Apache-2.0
import 'dart:convert';
import 'dart:typed_data';

/// A vault this device knows, with its key material in sealed form only.
class StoredVault {
  StoredVault({
    required this.vaultId,
    required this.kind,
    required this.role,
    required this.ownerAccountId,
    required this.currentEpoch,
    required this.sealedKeys,
    this.lastSeq = 0,
    this.maxSeqSeen = 0,
    this.createdAt = 0,
    this.localOnly = false,
    Map<String, String>? localKeys,
  }) : localKeys = localKeys ?? {};

  factory StoredVault.fromJson(Map<String, Object?> j) => StoredVault(
    vaultId: j['vault_id']! as String,
    kind: j['kind']! as String,
    role: j['role']! as String,
    ownerAccountId: j['owner_account_id']! as String,
    currentEpoch: (j['current_epoch']! as num).toInt(),
    sealedKeys: {
      for (final e in (j['sealed_keys']! as Map<String, Object?>).entries)
        e.key: e.value! as String,
    },
    lastSeq: (j['last_seq'] as num?)?.toInt() ?? 0,
    maxSeqSeen: (j['max_seq_seen'] as num?)?.toInt() ?? 0,
    createdAt: (j['created_at'] as num?)?.toInt() ?? 0,
    localOnly: j['local_only'] == true,
    localKeys: {
      for (final e
          in ((j['local_keys'] as Map<String, Object?>?) ?? const {}).entries)
        e.key: e.value! as String,
    },
  );

  final String vaultId;

  /// `personal` or `shared`.
  final String kind;

  /// `owner`, `admin`, `editor` or `viewer`.
  String role;
  String ownerAccountId;
  int currentEpoch;

  /// Key epoch (decimal string) → sealed entry (see wire_formats.dart conventions 5 and 6).
  Map<String, String> sealedKeys;

  /// Highest server `seq` applied locally (the `since` for catch-up).
  int lastSeq;

  /// Highest `seq` the server ever reported (rollback detection).
  int maxSeqSeen;
  int createdAt;

  /// Created in local-only mode: never synced.
  bool localOnly;

  /// Epoch → vault key re-wrapped under the AMK (convention 5) after its grant was verified, so
  /// unlocking works offline without re-checking grant signatures.
  Map<String, String> localKeys;

  Map<String, Object?> toJson() => {
    'vault_id': vaultId,
    'kind': kind,
    'role': role,
    'owner_account_id': ownerAccountId,
    'current_epoch': currentEpoch,
    'sealed_keys': sealedKeys,
    'last_seq': lastSeq,
    'max_seq_seen': maxSeqSeen,
    'created_at': createdAt,
    'local_only': localOnly,
    'local_keys': localKeys,
  };

  StoredVault copy() => StoredVault.fromJson(
    jsonDecode(jsonEncode(toJson())) as Map<String, Object?>,
  );
}

/// One record as stored: ciphertext only, plus sync columns (PLAN §6.4).
///
/// [ciphertext] is a spec §6 RecordBlob whose AAD uses ([keyEpoch], [rev]). For a clean row
/// `rev == serverRev`; for a dirty row `rev == serverRev + 1` (the rev the server will assign).
/// [baseCiphertext] is the last cleanly synced version (AAD `baseEpoch`, `serverRev`), kept
/// while the row is dirty so a conflict can be merged three ways.
class StoredRecord {
  StoredRecord({
    required this.vaultId,
    required this.recordId,
    required this.recordType,
    required this.ciphertext,
    required this.rev,
    required this.keyEpoch,
    this.serverRev = 0,
    this.seq = 0,
    this.deletedAt,
    this.updatedAt = 0,
    this.updatedByDevice,
    this.dirty = false,
    this.baseCiphertext,
    this.baseEpoch = 0,
    this.fileIds = const [],
  });

  final String vaultId;
  final String recordId;
  final String recordType;

  /// Null for tombstones.
  Uint8List? ciphertext;
  int rev;
  int keyEpoch;

  /// Last rev the server confirmed (0: never on the server). Also the highest rev seen, used
  /// for rollback detection.
  int serverRev;

  /// Server seq of [serverRev].
  int seq;
  int? deletedAt;
  int updatedAt;
  String? updatedByDevice;
  bool dirty;
  Uint8List? baseCiphertext;
  int baseEpoch;

  /// Pending uploads this (file manifest) record commits when flushed.
  List<String> fileIds;

  bool get isDeleted => ciphertext == null;

  StoredRecord copy() => StoredRecord(
    vaultId: vaultId,
    recordId: recordId,
    recordType: recordType,
    ciphertext: ciphertext == null ? null : Uint8List.fromList(ciphertext!),
    rev: rev,
    keyEpoch: keyEpoch,
    serverRev: serverRev,
    seq: seq,
    deletedAt: deletedAt,
    updatedAt: updatedAt,
    updatedByDevice: updatedByDevice,
    dirty: dirty,
    baseCiphertext: baseCiphertext == null
        ? null
        : Uint8List.fromList(baseCiphertext!),
    baseEpoch: baseEpoch,
    fileIds: List.of(fileIds),
  );
}

/// A mutation persisted before it is sent, so a retry reuses its `mutation_id` (idempotency).
class PendingMutation {
  PendingMutation({
    required this.vaultId,
    required this.recordId,
    required this.mutationId,
    required this.recordType,
    required this.expectedRev,
    required this.keyEpoch,
    required this.ciphertext,
    this.fileIds = const [],
    this.attempts = 0,
    this.createdAt = 0,
  });

  final String vaultId;
  final String recordId;
  final String mutationId;
  final String recordType;
  final int expectedRev;
  final int keyEpoch;

  /// Null means delete.
  final Uint8List? ciphertext;
  final List<String> fileIds;
  int attempts;
  final int createdAt;

  bool get isDelete => ciphertext == null;
}

/// Persistence for one device and one account: ciphertext rows, sync state, pending mutations,
/// base snapshots, last seq and a small key-value table. Never holds plaintext or keys.
abstract class LocalStore {
  Future<void> open();
  Future<void> close();

  /// Runs [body] atomically where the backend supports it.
  Future<T> transaction<T>(Future<T> Function() body);

  // key-value
  Future<String?> getMeta(String key);

  /// A null [value] deletes the key.
  Future<void> putMeta(String key, String? value);

  // vaults
  Future<List<StoredVault>> vaults();
  Future<StoredVault?> vault(String vaultId);
  Future<void> putVault(StoredVault vault);

  /// Deletes the vault with its records, pending mutations and file blobs.
  Future<void> deleteVault(String vaultId);

  // records
  Future<List<StoredRecord>> records(String vaultId);
  Future<StoredRecord?> record(String vaultId, String recordId);
  Future<void> putRecords(List<StoredRecord> records);
  Future<void> deleteRecord(String vaultId, String recordId);
  Future<List<StoredRecord>> dirtyRecords(String vaultId);

  // pending mutations (at most one per record)
  Future<List<PendingMutation>> pendingMutations(String vaultId);
  Future<PendingMutation?> pendingMutation(String vaultId, String recordId);
  Future<void> putPendingMutation(PendingMutation m);
  Future<void> deletePendingMutation(String vaultId, String recordId);

  // encrypted file blobs (local-only files and download cache), LISO2F bytes
  Future<void> putFileBlob(String vaultId, String fileId, Uint8List bytes);
  Future<Uint8List?> fileBlob(String vaultId, String fileId);
  Future<void> deleteFileBlob(String vaultId, String fileId);

  /// Deletes everything (device revoked, account deleted, sign out).
  Future<void> wipe();
}
