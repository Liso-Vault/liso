#!/usr/bin/env bash
# Release web build: dart2wasm (WasmGC browsers) with the dart2js fallback, deferred libraries
# split into their own wasm modules and JS parts, icon tree-shaking, engine files bundled
# locally (no CDN), the engine's fallback fonts self-hosted (tool/fallback_fonts.py), no source
# maps. Nothing is fetched from a Google CDN at runtime.
#
#   bash tool/build_web.sh            # dart_defines/liso.release.json (store/production build)
#   bash tool/build_web.sh release    # same as no argument
#   bash tool/build_web.sh debug      # dart_defines/liso.debug.json (local sync server)
#
# Production hosting of the release build (app.lisovault.com) is configured outside the open
# client; self-hosters can deploy build/web with ./wrangler.jsonc.
set -euo pipefail
cd "$(dirname "$0")/.."
mode=${1:-release}
defines="dart_defines/liso.$mode.json"
[[ -f "$defines" ]] || { echo "missing $defines (copy it from the .example.json)" >&2; exit 1; }
rm -rf build/web
flutter build web --release --wasm \
  --no-web-resources-cdn \
  --enable-wasm-deferred-loading \
  --no-source-maps \
  --tree-shake-icons \
  --dart-define-from-file="$defines"
# The engine ships flutter.js.map and CanvasKit/skwasm *.symbols (debug only) regardless.
find build/web \( -name '*.map' -o -name '*.symbols' \) -delete
grep -q 'fontFallbackBaseUrl: "fallback-fonts/"' build/web/flutter_bootstrap.js || {
  echo "build/web/flutter_bootstrap.js does not set fontFallbackBaseUrl (see web/flutter_bootstrap.js)" >&2
  exit 1
}
python3 tool/fallback_fonts.py --web build/web
echo "build/web ready ($mode defines): python3 tool/serve_web.py"
