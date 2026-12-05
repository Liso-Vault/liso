#!/usr/bin/env bash
# Release web build: dart2wasm (WasmGC browsers) with the dart2js fallback, deferred libraries
# split into their own wasm modules and JS parts, stripped wasm symbols, icon tree-shaking,
# engine files bundled locally (no CDN), the engine's fallback fonts self-hosted
# (tool/fallback_fonts.py), no source maps, unused RevenueCat web SDK stubbed out, and real
# file sizes injected for web/boot.js's progress bar. Nothing is fetched from a Google CDN.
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
  --strip-wasm \
  --no-web-resources-cdn \
  --enable-wasm-deferred-loading \
  --no-source-maps \
  --tree-shake-icons \
  --dart-define-from-file="$defines"

boot=build/web/flutter_bootstrap.js

# Verify the Wasm output and JS fallback are both present and wired in flutter_bootstrap.js.
if [[ ! -s build/web/main.dart.wasm || ! -s build/web/main.dart.mjs ]]; then
  echo "Release web build did not produce the Wasm output." >&2
  exit 1
fi
if ! grep -q 'dart2wasm' "$boot" || ! grep -q 'main.dart.wasm' "$boot"; then
  echo "build/web/flutter_bootstrap.js does not offer the Wasm build." >&2
  exit 1
fi
for f in main.dart.js canvaskit/canvaskit.js canvaskit/canvaskit.wasm canvaskit/chromium/canvaskit.js canvaskit/chromium/canvaskit.wasm; do
  if [[ ! -s "build/web/$f" ]]; then
    echo "Release web build is missing $f, the fallback for browsers without WasmGC." >&2
    exit 1
  fi
done
if ! grep -q '"compileTarget":"dart2js"' "$boot" || ! grep -q '"mainJsPath":"main.dart.js"' "$boot"; then
  echo "build/web/flutter_bootstrap.js does not offer the JavaScript fallback build." >&2
  exit 1
fi

# The engine ships flutter.js.map and CanvasKit/skwasm *.symbols (debug only) regardless.
find build/web \( -name '*.map' -o -name '*.symbols' \) -delete

# RevenueCat isn't used on the web (billing.dart uses WebCheckoutBilling on web), but
# purchases_flutter loads its ~1 MB web SDK eagerly on plugin registration before the first
# frame. Replace it with an empty stub so registration still succeeds with zero overhead.
rc=build/web/assets/packages/purchases_flutter/assets/web/purchases_js_hybrid_mappings.js
if [[ -f "$rc" ]]; then
  echo '/* RevenueCat is not used on the web (tool/build_web.sh). */' > "$rc"
fi

# Material Symbols: the app draws only the Rounded style (Symbols.*_rounded), but the package
# declares all three fonts, and the web engine downloads every FontManifest.json font before
# the first frame. Icon tree-shaking subsets Rounded (~0.7 MB) yet leaves the unused Outlined
# (10.6 MB) and Sharp (8.8 MB) at full size, so phones fetched ~19 MB of fonts nobody sees.
# Drop both from the manifest and the build, and refuse to build if code starts using them.
other_symbols=$(grep -rhoIE --include='*.dart' --exclude-dir=.dart_tool --exclude-dir=build \
  'Symbols\.[A-Za-z0-9_]+' lib packages ../dart 2>/dev/null |
  grep -vE '_rounded$' | sort -u || true)
if [[ -n "$other_symbols" ]]; then
  echo "Non-Rounded Material Symbols in use: $other_symbols" >&2
  echo "The web build drops the Outlined and Sharp fonts (tool/build_web.sh); keep" >&2
  echo "its font in tool/build_web.sh or switch the icon to the _rounded variant." >&2
  exit 1
fi
python3 - build/web <<'PY'
import json, os, sys
web = sys.argv[1]
drop = {"packages/material_symbols_icons/MaterialSymbolsOutlined",
        "packages/material_symbols_icons/MaterialSymbolsSharp"}
path = os.path.join(web, "assets", "FontManifest.json")
with open(path, encoding="utf-8") as f:
    manifest = json.load(f)
kept = []
for family in manifest:
    if family.get("family") in drop:
        for font in family.get("fonts", []):
            asset = os.path.join(web, "assets", font["asset"])
            if os.path.exists(asset):
                os.remove(asset)
    else:
        kept.append(family)
if len(kept) != len(manifest) - len(drop):
    sys.exit(f"FontManifest.json: expected to drop {sorted(drop)}; families are "
             f"{[f.get('family') for f in manifest]}")
with open(path, "w", encoding="utf-8") as f:
    json.dump(kept, f, separators=(",", ":"))
PY

# Inject real file sizes into flutter_bootstrap.js so web/boot.js can show accurate byte-by-byte
# download progress. Uses Dart (always available wherever Flutter builds).
sizes_dir=$(mktemp -d)
sizes_tool="$sizes_dir/boot_files.dart"
cat > "$sizes_tool" <<'DART'
import 'dart:convert';
import 'dart:io';

void main(List<String> args) {
  final web = args.single;
  const candidates = [
    'main.dart.mjs',
    'main.dart.wasm',
    'main.dart.js',
    'canvaskit/skwasm.js',
    'canvaskit/skwasm.wasm',
    'canvaskit/skwasm_heavy.js',
    'canvaskit/skwasm_heavy.wasm',
    'canvaskit/wimp.js',
    'canvaskit/wimp.wasm',
    'canvaskit/webparagraph/canvaskit.js',
    'canvaskit/webparagraph/canvaskit.wasm',
    'canvaskit/chromium/canvaskit.js',
    'canvaskit/chromium/canvaskit.wasm',
    'canvaskit/canvaskit.js',
    'canvaskit/canvaskit.wasm',
  ];
  final always = <String>['assets/FontManifest.json'];
  final dir = Directory(web);
  for (final entity in dir.listSync()) {
    if (entity is File) {
      final name = entity.uri.pathSegments.last;
      if (name.startsWith('sodium-sumo-') && name.endsWith('.js')) {
        always.add(name);
      }
    }
  }
  final manifestFile = File('$web/assets/FontManifest.json');
  if (manifestFile.existsSync()) {
    final manifest = jsonDecode(manifestFile.readAsStringSync()) as List;
    for (final family in manifest) {
      for (final font in (family as Map)['fonts'] as List) {
        always.add('assets/${(font as Map)['asset']}');
      }
    }
  }
  final sizes = <String, int>{};
  for (final path in [...candidates, ...always]) {
    final file = File('$web/$path');
    if (file.existsSync()) sizes[path] = file.lengthSync();
  }
  stdout.write(jsonEncode({'sizes': sizes, 'always': always}));
}
DART
boot_files=$(dart "$sizes_tool" build/web)
rm -rf "$sizes_dir"

marker='/* liso-boot-files */'
if ! grep -qF "$marker" "$boot"; then
  echo "build/web/flutter_bootstrap.js lost its '$marker' line; the loading screen needs it." >&2
  exit 1
fi
BOOT_FILES="window.lisoBoot && lisoBoot.files($boot_files);" MARKER="$marker" \
  perl -0pi -e 's/\Q$ENV{MARKER}\E/$ENV{BOOT_FILES}/' "$boot"
grep -q 'lisoBoot.files({"sizes"' "$boot" || {
  echo "Failed to inject lisoBoot.files into build/web/flutter_bootstrap.js" >&2
  exit 1
}

grep -q 'fontFallbackBaseUrl: "fallback-fonts/"' "$boot" || {
  echo "build/web/flutter_bootstrap.js does not set fontFallbackBaseUrl (see web/flutter_bootstrap.js)" >&2
  exit 1
}
grep -q 'wasmAllowList:' "$boot" || {
  echo "build/web/flutter_bootstrap.js does not set wasmAllowList (see web/flutter_bootstrap.js)" >&2
  exit 1
}

python3 tool/fallback_fonts.py --web build/web
echo "build/web ready ($mode defines): python3 tool/serve_web.py"
