// SPDX-License-Identifier: AGPL-3.0-only
import 'package:liso_sdk/liso_sdk.dart';

import 'store_factory_native.dart'
    if (dart.library.js_interop) 'store_factory_web.dart'
    as impl;

/// The store of record: the SDK's [SqliteLocalStore] (ciphertext and sync columns only). The
/// app keeps no second database; UI preferences live in shared_preferences.
///
/// Native platforms use the sqlite3 library through FFI in the app support folder. The web uses
/// the sqlite3 WASM build (`web/sqlite3.wasm`) on an IndexedDB virtual file system.
Future<LocalStore> openPlatformStore() => impl.openPlatformStore();
