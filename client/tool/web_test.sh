#!/usr/bin/env bash
# Runs the web smoke test (test/web) in headless Chrome. It needs the page assets the app ships
# (web/sodium-sumo-*.js, web/sqlite3-*.wasm) and a few shared crypto vectors, copied into the gitignored
# test/web/_assets folder that the Flutter web test server serves.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p test/web/_assets
cp web/sodium-sumo-*.js test/web/_assets/sodium.js
cp web/sqlite3-*.wasm test/web/_assets/sqlite3.wasm
for v in argon2id bip39; do cp "../packages/crypto-spec/vectors/$v.json" test/web/_assets/; done
flutter test --platform chrome test/web "$@"
