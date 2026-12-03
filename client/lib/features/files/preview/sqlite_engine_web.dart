// SPDX-License-Identifier: AGPL-3.0-only
import 'package:sqlite3/wasm.dart';

import '../../../core/web/web_assets.dart';

WasmSqlite3? _sqlite;

Future<CommonSqlite3> loadSqlite() async =>
    _sqlite ??= await WasmSqlite3.loadFromUrl(Uri.base.resolve(kSqliteWasm));
