// SPDX-License-Identifier: AGPL-3.0-only
import 'package:sqlite3/common.dart';

import 'sqlite_engine_native.dart'
    if (dart.library.js_interop) 'sqlite_engine_web.dart'
    as impl;

/// The sqlite3 library: FFI on native platforms, the bundled WASM build on the web (the same
/// local file the vault store uses; nothing is downloaded from elsewhere).
Future<CommonSqlite3> loadSqlite() => impl.loadSqlite();
