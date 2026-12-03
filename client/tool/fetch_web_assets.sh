#!/usr/bin/env bash
# Downloads the two third-party runtime files the web app loads, pinned and hash-checked:
#   web/sodium-sumo-<v>.js  libsodium.js Sumo browser build (ISC). Fetched by the sodium
#                           package's own `update_web` tool, which checks a pinned SHA-512.
#   web/sqlite3-<v>.wasm    sqlite3 WASM build (public domain) from the sqlite3.dart GitHub
#                           release that matches the sqlite3 version in pubspec.lock.
# Versioned names let hosting cache them as immutable. After bumping sodium or sqlite3, update
# the versions and the hash below, `kSodiumJs` / `kSqliteWasm` in lib/core/web/web_assets.dart,
# and web/index.html; test/web_assets_test.dart checks they agree.
set -euo pipefail
cd "$(dirname "$0")/.."

SODIUM_JS_VERSION=0.8.4
SQLITE3_VERSION=3.9.2
SQLITE3_WASM_SHA256=e7451780e78c56ff864fe9317a0fbcd6aeb2e8de3beba7f5efd963202f7ec3d9

locked=$(awk '/^  sqlite3:/{f=1} f && /version:/{gsub(/"/,"",$2); print $2; exit}' pubspec.lock)
if [[ "$locked" != "$SQLITE3_VERSION" ]]; then
  echo "pubspec.lock has sqlite3 $locked, this script pins $SQLITE3_VERSION: update it" >&2
  exit 1
fi

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

dart run sodium:update_web --sumo --no-edit-index --target-directory "$tmp"
mv "$tmp/sodium.js" "web/sodium-sumo-$SODIUM_JS_VERSION.js"

curl -fsSL -o "$tmp/sqlite3.wasm" \
  "https://github.com/simolus3/sqlite3.dart/releases/download/sqlite3-$SQLITE3_VERSION/sqlite3.wasm"
echo "$SQLITE3_WASM_SHA256  $tmp/sqlite3.wasm" | shasum -a 256 -c -
mv "$tmp/sqlite3.wasm" "web/sqlite3-$SQLITE3_VERSION.wasm"
echo "web assets updated"
