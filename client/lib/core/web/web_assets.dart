// SPDX-License-Identifier: AGPL-3.0-only

/// Third-party runtime files in `web/` (fetched by `tool/fetch_web_assets.sh`). Versioned
/// names so hosting can cache them as immutable; `test/web_assets_test.dart` checks they exist
/// and match pubspec.lock and `web/index.html`.
const String kSodiumJs = 'sodium-sumo-0.8.4.js';
const String kSqliteWasm = 'sqlite3-3.9.2.wasm';
