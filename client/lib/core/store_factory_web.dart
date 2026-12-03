// SPDX-License-Identifier: AGPL-3.0-only
import 'package:liso_sdk/liso_sdk.dart';
import 'package:sqlite3/wasm.dart';

import 'web/web_assets.dart';

/// IndexedDB database that holds the virtual sqlite file system (ciphertext only).
const String webDatabaseName = 'liso2';

WasmSqlite3? _sqlite;
IndexedDbFileSystem? _fs;

/// sqlite3 WASM ([kSqliteWasm]) on an IndexedDB VFS. The page's main thread cannot use OPFS sync access
/// handles, and IndexedDB needs no cross-origin isolation. The VFS writes through to IndexedDB
/// in the background; closing the store waits for pending writes.
Future<LocalStore> openPlatformStore() async {
  return SqliteLocalStore.withOpener('/liso2.db', () async {
    final sqlite = _sqlite ??= await WasmSqlite3.loadFromUrl(
      Uri.base.resolve(kSqliteWasm),
    );
    if (_fs == null) {
      final fs = await IndexedDbFileSystem.open(dbName: webDatabaseName);
      sqlite.registerVirtualFileSystem(fs, makeDefault: true);
      _fs = fs;
    }
    return sqlite.open('/liso2.db');
  }, onClose: () async => _fs?.flush());
}
