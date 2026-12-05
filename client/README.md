# Liso (Flutter app)

Liso: an end-to-end encrypted, local-first password manager and file vault for iOS, Android
and macOS. Windows, Linux and web builds are also generated (see [Web](#web)).

## Setup

```sh
cp dart_defines/liso.debug.example.json dart_defines/liso.debug.json
cp dart_defines/liso.release.example.json dart_defines/liso.release.json
flutter pub get
```

Both `dart_defines/*.json` files are gitignored, and only the `*.example.json` files are tracked.
Pass exactly one defines file per run.

## Run

Debug:

```sh
flutter run --dart-define-from-file=dart_defines/liso.debug.json
```

Release:

```sh
flutter run --release --dart-define-from-file=dart_defines/liso.release.json
```

Android has two store flavors. `play` is the default: a run or build without `--flavor` builds
`play` (`android/app/build.gradle.kts`). Pass `--flavor foss` for the open source build.

- `foss` (F-Droid / open source build): no proprietary Google code. Agent-approval
  pushes through UnifiedPush, QR codes through ZXing, passkeys through the system Credential
  Manager (Android 14+), Liso Cloud plans through the web checkout. `android/app/build.gradle.kts`
  drops `mobile_scanner`, `passkeys_android` and `purchases_flutter` from this flavor and
  `android/app/src/foss` supplies Google-free replacements; check a build with
  `tool/check_foss_apk.sh build/app/outputs/flutter-apk/app-foss-release.apk`.
- `play` (default, Google Play): pushes through FCM. Copy `android/firebase.properties.example` to
  `android/firebase.properties` (gitignored); without it the build uses MOCK values and push
  reports unsupported.

```sh
flutter run --flavor foss --dart-define-from-file=dart_defines/liso.debug.json
flutter run --flavor play --dart-define-from-file=dart_defines/liso.debug.json
flutter build appbundle --release --flavor play --dart-define-from-file=dart_defines/liso.release.json
flutter build apk --release --flavor foss --dart-define-from-file=dart_defines/liso.release.json
```

iOS, macOS, Windows, Linux and web take no `--flavor`. Web Push needs `LISO_VAPID_PUBLIC_KEY`
(base64url VAPID public key) in the defines file; when empty, the web app reports push as
unsupported.

## Test

```sh
flutter analyze
flutter test
bash tool/web_test.sh   # web smoke test in headless Chrome
```

`test/integration/` starts the open sync server (`../server/sync`) with `wrangler dev` and runs two
clients against it. The test is skipped when wrangler or `server/sync/.dev.vars` is missing, or
when `LISO_SKIP_INTEGRATION=1` is set.

## Web

The web app is the same Flutter client compiled with dart2wasm (WasmGC browsers: current Chrome,
Edge, Firefox, Safari 18.2+) and an automatic dart2js fallback. Build and serve it locally:

```sh
bash tool/build_web.sh debug    # or no argument for dart_defines/liso.release.json
python3 tool/serve_web.py       # http://localhost:8686
```

`tool/build_web.sh` runs `flutter build web --release --wasm --strip-wasm --no-web-resources-cdn
--enable-wasm-deferred-loading --no-source-maps --tree-shake-icons` with one defines file. It
stubs out the unused RevenueCat web SDK (`purchases_js_hybrid_mappings.js`, ~1 MiB) and injects
the real startup file sizes into `flutter_bootstrap.js` so `web/boot.js` can show a branded
loading screen with logo, real byte-by-byte progress, app version (`version.json`), and
offline/retry handling until Flutter draws its first frame. `web/flutter_bootstrap.js` enables
WasmGC/Skwasm across `blink`, `gecko`, and `webkit` (`wasmAllowList`), falling back to `dart2js`
and CanvasKit automatically on older browsers. The debug defines point
at a local sync server: start it from `../server/sync` with `npx wrangler dev`, and allow the
web origin there with `CORS_ORIGINS=http://localhost:8686,http://127.0.0.1:8686` (in `.dev.vars`,
see `.dev.vars.example`). If `LISO_API_URL` is empty, pick a self-hosted server in the app.

How the web build differs:

- **Crypto:** libsodium.js Sumo (`web/sodium-sumo-*.js`, loaded by `index.html`) gives the same
  libsodium constructions as the native builds; the shared vectors run in the browser test.
  There are no isolates on the web, so Argon2id and BIP-39 run on the page thread after one
  frame (the progress indicator is shown, then freezes for about a second).
- **Storage:** the same `SqliteLocalStore` (ciphertext and sync columns only) on the sqlite3
  WASM build (`web/sqlite3-*.wasm`) with an IndexedDB virtual file system (database `liso2`).
- **Device key:** no OS keystore and no biometrics. The device key seed is stored in IndexedDB
  (`liso-keys`), encrypted with AES-GCM under a non-extractable WebCrypto key kept in the same
  database (`lib/core/web/web_key_vault.dart`).
- **Not on the web:** biometric unlock, printing the Emergency Kit (save the PDF and print it
  from the browser), in-place migration of an installed Liso 1.x (import a v1 file instead),
  store billing (Liso Cloud uses the Dodo web checkout), Android secure screen, native
  clipboard expiry (the clipboard is cleared only while the tab runs). QR scanning uses the
  camera only in browsers with the native `BarcodeDetector` (Chrome, Edge, Safari); elsewhere,
  paste the QR text.
- **Bundle:** rarely used screens (Cipher Tool, import, export, v1 migration, packs, Liso
  Cloud, paywall), the Emergency Kit PDF and the zxcvbn dictionaries are deferred libraries
  that download on first use.

Web threat model (PLAN §9.4): a web vault trusts the JavaScript the server sends on every load,
so whoever controls the host (or its CDN, or a compromised deploy) can ship code that reads the
vault after unlock. Self-hosters should serve their own build. The non-extractable key keeps
the device seed from being copied out of the browser profile as raw bytes, but any script in
the origin (XSS, a malicious extension with page access) can still use it while the tab is
open; clearing site data deletes the device, which then signs in again with the recovery
phrase or a pairing. The strict CSP in `web/_headers` allows no third-party scripts;
`connect-src` stays open to any https/wss origin so the app can reach a self-hosted server.

Hosting: `web/_headers` (Cloudflare Workers static assets; `wrangler.jsonc` deploys
`build/web`) sets the CSP, COOP/COEP and caching. Build outputs keep stable names (deferred
imports rule out `--web-content-hash`), so they revalidate on each load; the versioned
third-party files are cached as immutable. `tool/serve_web.py` applies the same file locally and
also allows `http://localhost:*` for a local sync server.

Nothing loads from a Google CDN at runtime: CanvasKit/skwasm are bundled
(`--no-web-resources-cdn`), the app font is an asset, and `web/flutter_bootstrap.js` points the
engine's fallback fonts (Roboto and Noto for CJK, Thai, emoji and other scripts the bundled font
lacks) at `fallback-fonts/`, which `tool/fallback_fonts.py` fills during `tool/build_web.sh`
(downloaded once into `build/fallback_fonts_cache`, about 35 MiB, immutable by path). The CSP
`font-src` is `'self' data:` only.

Web tests: `bash tool/web_test.sh` runs `test/web` in headless Chrome (libsodium.js against the
shared vectors, the store on WASM sqlite3 and IndexedDB, and the web key vault); add `--wasm`
to run it compiled with dart2wasm (also much faster than the default debug compiler). After bumping
the sodium or sqlite3 packages, run `bash tool/fetch_web_assets.sh` (pinned, hash-checked
downloads) and update the versions it names.

## Packs

The first-party packs from `../packs` are bundled as `assets/packs/*.json`. After you change a
pack, run:

```sh
dart run tool/bundle_packs.dart
```

`test/packs_bundle_test.dart` fails when the bundle is out of date.

## Translations

`assets/translations/en.json` is the source locale. Translations are added by the translation
step. A locale is never filled with English, and `test/l10n_keys_test.dart` checks key and
placeholder parity.

## Icons and splash

```sh
dart run flutter_launcher_icons
dart run flutter_native_splash:create
```

Both read from `assets/brand/`.
