// SPDX-License-Identifier: Apache-2.0
import 'package:sqlite3/common.dart';

/// Platforms without FFI (the web) have no native sqlite3: pass an opener to
/// `SqliteLocalStore.withOpener` (for example a `package:sqlite3/wasm.dart` database).
CommonDatabase openNativeDatabase(String path) => throw UnsupportedError(
  'SqliteLocalStore(path) needs the native sqlite3 library; use SqliteLocalStore.withOpener',
);
