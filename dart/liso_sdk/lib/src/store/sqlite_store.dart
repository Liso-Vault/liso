// SPDX-License-Identifier: Apache-2.0
import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:sqlite3/common.dart';

import 'local_store.dart';
import 'sqlite_open_stub.dart' if (dart.library.ffi) 'sqlite_open_native.dart';

/// Opens the database for a [SqliteLocalStore.withOpener] store.
typedef SqliteOpener = FutureOr<CommonDatabase> Function();

/// [LocalStore] in one SQLite database (the CLI's and the app's store). Holds ciphertext and
/// non-sensitive sync columns only.
///
/// The default constructor opens a file with the native sqlite3 library (FFI). On the web, use
/// [SqliteLocalStore.withOpener] with a database from `package:sqlite3/wasm.dart`.
class SqliteLocalStore extends LocalStore {
  /// [path] is a file path, or `:memory:` (native only).
  SqliteLocalStore(this.path) : _opener = null, _onClose = null;

  /// A store on a database opened by [opener] (for example a WASM sqlite3 on a persistent
  /// virtual file system). [onClose] runs after the database is closed (for example to flush
  /// the file system).
  SqliteLocalStore.withOpener(
    this.path,
    SqliteOpener opener, {
    Future<void> Function()? onClose,
  }) : _opener = opener,
       // ignore: prefer_initializing_formals, keeps the public parameter name
       _onClose = onClose;

  final String path;
  final SqliteOpener? _opener;
  final Future<void> Function()? _onClose;
  CommonDatabase? _db;
  int _txDepth = 0;

  static const int schemaVersion = 1;

  CommonDatabase get _d =>
      _db ?? (throw StateError('SqliteLocalStore is not open'));

  @override
  Future<void> open() async {
    if (_db != null) return;
    final opener = _opener;
    final db = opener != null ? await opener() : openNativeDatabase(path);
    // WAL needs shared memory; VFSes without it (the web) keep their journal mode.
    db.execute('PRAGMA journal_mode = WAL');
    db.execute('PRAGMA foreign_keys = ON');
    db.execute('''
      CREATE TABLE IF NOT EXISTS meta (key TEXT PRIMARY KEY, value TEXT NOT NULL);
      CREATE TABLE IF NOT EXISTS vaults (vault_id TEXT PRIMARY KEY, json TEXT NOT NULL);
      CREATE TABLE IF NOT EXISTS records (
        vault_id TEXT NOT NULL,
        record_id TEXT NOT NULL,
        record_type TEXT NOT NULL,
        ciphertext BLOB,
        rev INTEGER NOT NULL,
        key_epoch INTEGER NOT NULL,
        server_rev INTEGER NOT NULL DEFAULT 0,
        seq INTEGER NOT NULL DEFAULT 0,
        deleted_at INTEGER,
        updated_at INTEGER NOT NULL DEFAULT 0,
        updated_by_device TEXT,
        dirty INTEGER NOT NULL DEFAULT 0,
        base_ciphertext BLOB,
        base_epoch INTEGER NOT NULL DEFAULT 0,
        file_ids TEXT NOT NULL DEFAULT '[]',
        PRIMARY KEY (vault_id, record_id)
      );
      CREATE INDEX IF NOT EXISTS records_dirty ON records (vault_id, dirty);
      CREATE TABLE IF NOT EXISTS pending_mutations (
        vault_id TEXT NOT NULL,
        record_id TEXT NOT NULL,
        mutation_id TEXT NOT NULL,
        record_type TEXT NOT NULL,
        expected_rev INTEGER NOT NULL,
        key_epoch INTEGER NOT NULL,
        ciphertext BLOB,
        file_ids TEXT NOT NULL DEFAULT '[]',
        attempts INTEGER NOT NULL DEFAULT 0,
        created_at INTEGER NOT NULL DEFAULT 0,
        PRIMARY KEY (vault_id, record_id)
      );
      CREATE TABLE IF NOT EXISTS file_blobs (
        vault_id TEXT NOT NULL,
        file_id TEXT NOT NULL,
        bytes BLOB NOT NULL,
        PRIMARY KEY (vault_id, file_id)
      );
    ''');
    db.execute('PRAGMA user_version = $schemaVersion');
    _db = db;
  }

  @override
  Future<void> close() async {
    final db = _db;
    _db = null;
    if (db == null) return;
    db.close();
    await _onClose?.call();
  }

  @override
  Future<T> transaction<T>(Future<T> Function() body) async {
    if (_txDepth > 0) return body();
    _d.execute('BEGIN IMMEDIATE');
    _txDepth++;
    try {
      final r = await body();
      _d.execute('COMMIT');
      return r;
    } catch (_) {
      _d.execute('ROLLBACK');
      rethrow;
    } finally {
      _txDepth--;
    }
  }

  @override
  Future<String?> getMeta(String key) async {
    final rs = _d.select('SELECT value FROM meta WHERE key = ?', [key]);
    return rs.isEmpty ? null : rs.first['value'] as String;
  }

  @override
  Future<void> putMeta(String key, String? value) async {
    if (value == null) {
      _d.execute('DELETE FROM meta WHERE key = ?', [key]);
    } else {
      _d.execute(
        'INSERT INTO meta (key, value) VALUES (?, ?) '
        'ON CONFLICT(key) DO UPDATE SET value = excluded.value',
        [key, value],
      );
    }
  }

  @override
  Future<List<StoredVault>> vaults() async => [
    for (final r in _d.select('SELECT json FROM vaults ORDER BY vault_id'))
      StoredVault.fromJson(
        jsonDecode(r['json'] as String) as Map<String, Object?>,
      ),
  ];

  @override
  Future<StoredVault?> vault(String vaultId) async {
    final rs = _d.select('SELECT json FROM vaults WHERE vault_id = ?', [
      vaultId,
    ]);
    return rs.isEmpty
        ? null
        : StoredVault.fromJson(
            jsonDecode(rs.first['json'] as String) as Map<String, Object?>,
          );
  }

  @override
  Future<void> putVault(StoredVault vault) async => _d.execute(
    'INSERT INTO vaults (vault_id, json) VALUES (?, ?) '
    'ON CONFLICT(vault_id) DO UPDATE SET json = excluded.json',
    [vault.vaultId, jsonEncode(vault.toJson())],
  );

  @override
  Future<void> deleteVault(String vaultId) => transaction(() async {
    for (final t in ['vaults', 'records', 'pending_mutations', 'file_blobs']) {
      _d.execute('DELETE FROM $t WHERE vault_id = ?', [vaultId]);
    }
  });

  static List<String> _ids(Object? v) => [
    for (final e in jsonDecode(v as String? ?? '[]') as List<Object?>)
      e! as String,
  ];

  static Uint8List? _blob(Object? v) =>
      v == null ? null : Uint8List.fromList(v as List<int>);

  StoredRecord _row(Row r) => StoredRecord(
    vaultId: r['vault_id'] as String,
    recordId: r['record_id'] as String,
    recordType: r['record_type'] as String,
    ciphertext: _blob(r['ciphertext']),
    rev: r['rev'] as int,
    keyEpoch: r['key_epoch'] as int,
    serverRev: r['server_rev'] as int,
    seq: r['seq'] as int,
    deletedAt: r['deleted_at'] as int?,
    updatedAt: r['updated_at'] as int,
    updatedByDevice: r['updated_by_device'] as String?,
    dirty: (r['dirty'] as int) != 0,
    baseCiphertext: _blob(r['base_ciphertext']),
    baseEpoch: r['base_epoch'] as int,
    fileIds: _ids(r['file_ids']),
  );

  @override
  Future<List<StoredRecord>> records(String vaultId) async => [
    for (final r in _d.select(
      'SELECT * FROM records WHERE vault_id = ? ORDER BY record_id',
      [vaultId],
    ))
      _row(r),
  ];

  @override
  Future<StoredRecord?> record(String vaultId, String recordId) async {
    final rs = _d.select(
      'SELECT * FROM records WHERE vault_id = ? AND record_id = ?',
      [vaultId, recordId],
    );
    return rs.isEmpty ? null : _row(rs.first);
  }

  @override
  Future<void> putRecords(List<StoredRecord> records) => transaction(() async {
    final st = _d.prepare('''
      INSERT INTO records (vault_id, record_id, record_type, ciphertext, rev, key_epoch,
        server_rev, seq, deleted_at, updated_at, updated_by_device, dirty, base_ciphertext,
        base_epoch, file_ids)
      VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
      ON CONFLICT(vault_id, record_id) DO UPDATE SET record_type = excluded.record_type,
        ciphertext = excluded.ciphertext, rev = excluded.rev, key_epoch = excluded.key_epoch,
        server_rev = excluded.server_rev, seq = excluded.seq, deleted_at = excluded.deleted_at,
        updated_at = excluded.updated_at, updated_by_device = excluded.updated_by_device,
        dirty = excluded.dirty, base_ciphertext = excluded.base_ciphertext,
        base_epoch = excluded.base_epoch, file_ids = excluded.file_ids
    ''');
    try {
      for (final r in records) {
        st.execute([
          r.vaultId,
          r.recordId,
          r.recordType,
          r.ciphertext,
          r.rev,
          r.keyEpoch,
          r.serverRev,
          r.seq,
          r.deletedAt,
          r.updatedAt,
          r.updatedByDevice,
          r.dirty ? 1 : 0,
          r.baseCiphertext,
          r.baseEpoch,
          jsonEncode(r.fileIds),
        ]);
      }
    } finally {
      st.close();
    }
  });

  @override
  Future<void> deleteRecord(String vaultId, String recordId) async =>
      _d.execute('DELETE FROM records WHERE vault_id = ? AND record_id = ?', [
        vaultId,
        recordId,
      ]);

  @override
  Future<List<StoredRecord>> dirtyRecords(String vaultId) async => [
    for (final r in _d.select(
      'SELECT * FROM records WHERE vault_id = ? AND dirty = 1 ORDER BY updated_at',
      [vaultId],
    ))
      _row(r),
  ];

  PendingMutation _pm(Row r) => PendingMutation(
    vaultId: r['vault_id'] as String,
    recordId: r['record_id'] as String,
    mutationId: r['mutation_id'] as String,
    recordType: r['record_type'] as String,
    expectedRev: r['expected_rev'] as int,
    keyEpoch: r['key_epoch'] as int,
    ciphertext: _blob(r['ciphertext']),
    fileIds: _ids(r['file_ids']),
    attempts: r['attempts'] as int,
    createdAt: r['created_at'] as int,
  );

  @override
  Future<List<PendingMutation>> pendingMutations(String vaultId) async => [
    for (final r in _d.select(
      'SELECT * FROM pending_mutations WHERE vault_id = ? ORDER BY created_at',
      [vaultId],
    ))
      _pm(r),
  ];

  @override
  Future<PendingMutation?> pendingMutation(
    String vaultId,
    String recordId,
  ) async {
    final rs = _d.select(
      'SELECT * FROM pending_mutations WHERE vault_id = ? AND record_id = ?',
      [vaultId, recordId],
    );
    return rs.isEmpty ? null : _pm(rs.first);
  }

  @override
  Future<void> putPendingMutation(PendingMutation m) async => _d.execute(
    '''INSERT INTO pending_mutations (vault_id, record_id, mutation_id, record_type, expected_rev,
         key_epoch, ciphertext, file_ids, attempts, created_at)
       VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
       ON CONFLICT(vault_id, record_id) DO UPDATE SET mutation_id = excluded.mutation_id,
         record_type = excluded.record_type, expected_rev = excluded.expected_rev,
         key_epoch = excluded.key_epoch, ciphertext = excluded.ciphertext,
         file_ids = excluded.file_ids, attempts = excluded.attempts,
         created_at = excluded.created_at''',
    [
      m.vaultId,
      m.recordId,
      m.mutationId,
      m.recordType,
      m.expectedRev,
      m.keyEpoch,
      m.ciphertext,
      jsonEncode(m.fileIds),
      m.attempts,
      m.createdAt,
    ],
  );

  @override
  Future<void> deletePendingMutation(String vaultId, String recordId) async =>
      _d.execute(
        'DELETE FROM pending_mutations WHERE vault_id = ? AND record_id = ?',
        [vaultId, recordId],
      );

  @override
  Future<void> putFileBlob(
    String vaultId,
    String fileId,
    Uint8List bytes,
  ) async => _d.execute(
    'INSERT INTO file_blobs (vault_id, file_id, bytes) VALUES (?, ?, ?) '
    'ON CONFLICT(vault_id, file_id) DO UPDATE SET bytes = excluded.bytes',
    [vaultId, fileId, bytes],
  );

  @override
  Future<Uint8List?> fileBlob(String vaultId, String fileId) async {
    final rs = _d.select(
      'SELECT bytes FROM file_blobs WHERE vault_id = ? AND file_id = ?',
      [vaultId, fileId],
    );
    return rs.isEmpty ? null : _blob(rs.first['bytes']);
  }

  @override
  Future<void> deleteFileBlob(String vaultId, String fileId) async =>
      _d.execute('DELETE FROM file_blobs WHERE vault_id = ? AND file_id = ?', [
        vaultId,
        fileId,
      ]);

  @override
  Future<void> wipe() => transaction(() async {
    for (final t in [
      'meta',
      'vaults',
      'records',
      'pending_mutations',
      'file_blobs',
    ]) {
      _d.execute('DELETE FROM $t');
    }
  });
}
