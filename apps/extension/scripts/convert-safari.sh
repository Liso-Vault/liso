#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-only
# Wraps Apple's `xcrun safari-web-extension-converter` to generate the Xcode Safari Web Extension
# host app project from WXT's `.output/safari-mv3` build.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
EXT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
SRC_DIR="$EXT_DIR/.output/safari-mv3"
OUT_DIR="${LISO_SAFARI_OUT:-$EXT_DIR/.output/safari-xcode}"
APP_NAME="${LISO_SAFARI_APP_NAME:-Liso for Safari}"
BUNDLE_ID="${LISO_SAFARI_BUNDLE_ID:-com.lisovault.liso.safari}"

if ! command -v xcrun >/dev/null 2>&1; then
  echo "error: xcrun not found. Converting a Safari Web Extension requires macOS with Xcode installed." >&2
  exit 1
fi

if ! xcrun --find safari-web-extension-converter >/dev/null 2>&1; then
  echo "error: safari-web-extension-converter not found. Install Xcode (with Safari Web Extension tools) and select it with xcode-select." >&2
  exit 1
fi

if [[ "${1:-}" == "--build" ]]; then
  shift
  (cd "$EXT_DIR" && pnpm build:safari)
fi

if [[ ! -f "$SRC_DIR/manifest.json" ]]; then
  echo "error: $SRC_DIR/manifest.json not found. Run 'pnpm build:safari' first (or pass --build)." >&2
  exit 1
fi

mkdir -p "$OUT_DIR"

echo "Converting $SRC_DIR -> $OUT_DIR ($APP_NAME, $BUNDLE_ID)"
xcrun safari-web-extension-converter "$SRC_DIR" \
  --project-location "$OUT_DIR" \
  --app-name "$APP_NAME" \
  --bundle-identifier "$BUNDLE_ID" \
  --swift \
  --no-open \
  --force \
  "$@"

echo "Done. Open the generated Xcode project in: $OUT_DIR"
