# Third-Party Notices

This product includes or depends on open-source software licensed under their respective terms.
public copy of this file.

## Native & WASM cryptography

| Library                                                                        | Used by                                                                         | License |
| ------------------------------------------------------------------------------ | ------------------------------------------------------------------------------- | ------- |
| libsodium (1.0.22+, includes X-Wing `crypto_kem_xwing`)                       | `liso_crypto` (via `sodium`), `@liso/crypto-ts` (via `libsodium-wrappers-sumo`) | ISC     |
| libsodium.js Sumo browser build (`client/web/sodium-sumo-*.js`)               | `client/` web build (via `sodium`)                                              | ISC     |
| SQLite WASM build from sqlite3.dart (`client/web/sqlite3-*.wasm`)              | `client/` web build (via `sqlite3`)                                             | Public domain (SQLite), MIT (build) |
| PDFium (native binaries and `pdfium.wasm`, via `pdfrx`)                        | `client/` PDF preview                                                           | BSD-3-Clause, Apache-2.0 |
| Public Suffix List (data, `packages/pack-formats/data/public_suffix_list.dat`; copy in `client/apple/AutoFillShared/public_suffix_list.txt`) | `@liso/pack-formats`, `liso_packs`, `@liso/sync-ts`, `pack-check`, extension, iOS/macOS AutoFill extensions | MPL-2.0 |

## Node.js packages

| Package                         | Used by                                                     | License    |
| ------------------------------- | ----------------------------------------------------------- | ---------- |
| `libsodium-wrappers-sumo`       | `@liso/crypto-ts`                                           | ISC        |
| `@scure/bip39`, `@noble/hashes` | `@liso/crypto-ts`                                           | MIT        |
| `@noble/post-quantum` 0.5.4 (ML-DSA-65; © 2024 Paul Miller) | `@liso/crypto-ts`, `@liso/sync-server` (fallback when WebCrypto lacks ML-DSA-65) | MIT |
| `hono`                          | `@liso/sync-server`                                         | MIT        |
| `zod`                           | `@liso/contracts`, `@liso/pack-formats`, `@liso/pack-check` | MIT        |

## Dart packages

| Package                                                                  | Used by                                | License            |
| ------------------------------------------------------------------------ | -------------------------------------- | ------------------ |
| `sodium`                                                                 | `liso_crypto`                          | BSD-3-Clause       |
| `crypto`                                                                 | `liso_crypto` (HMAC-SHA512 for BIP-39) | BSD-3-Clause       |
| `pqcrypto` 0.4.5 (ML-DSA-65, FIPS 204; © 2025 Turkana Nation)            | `liso_crypto`                          | MIT                |
| `flutter_riverpod`, `drift`, `sqlite3`, `go_router`, `easy_localization` | `client/`                              | MIT / BSD-3-Clause |
| `material_symbols_icons` (Material Symbols Rounded)                      | `client/`                              | Apache-2.0         |
| `path_parsing` (draws the import-source logos)                           | `client/`                              | MIT                |
| `pdfrx`, `pdfrx_engine`, `pdfium_flutter`, `pdfium_dart` (PDF preview)   | `client/`                              | MIT                |
| `video_player` (audio/video preview)                                     | `client/`                              | BSD-3-Clause       |
| `re_highlight` (code highlighting in previews)                           | `client/`                              | MIT                |
| `archive` (archive listing, office files)                                | `client/`                              | MIT                |
| `xml` (office file parsing)                                              | `client/`                              | MIT                |
| `flutter_svg`, `vector_graphics*` (SVG preview)                          | `client/`                              | MIT / BSD-3-Clause |
| `markdown` (Markdown preview)                                            | `client/`                              | BSD-3-Clause       |
| `lottie` (Lottie preview)                                                | `client/`                              | MIT                |
| `typed_data` (in-memory SQLite preview)                                  | `client/`                              | BSD-3-Clause       |
| `passkeys_platform_interface`, `passkeys_android`, `passkeys_windows` (passkey unlock on Android and Windows; Corbado GmbH) | `client/` | BSD-3-Clause |
| `nativeapi`, `cnativeapi` with the bundled libnativeapi C++ core (desktop tray / menu bar quick panel: tray icon, window, global shortcut, launch at login; LiJianying) | `client/` (macOS, Windows, Linux) | MIT |
| `hooks`, `code_assets`, `native_toolchain_c`, `ffi`, `logging` (build and FFI support for `cnativeapi`) | `client/` | BSD-3-Clause |
| `dbus` 0.8.1 (Canonical; freedesktop Notifications D-Bus API for agent-approval notifications, also used by `file_picker`), used unmodified | `client/` (Linux) | MPL-2.0 |

## Android libraries (per store flavor)

| Library                                                                            | Used by                                      | License |
| ---------------------------------------------------------------------------------- | -------------------------------------------- | ------- |
| UnifiedPush Android connector `org.unifiedpush.android:connector` 3.3.6 (S1m)      | `client/` Android `foss` flavor (agent-approval push) | Apache-2.0 |
| Tink `com.google.crypto.tink:tink-android` 1.24.0 (RFC 8291 decryption for the UnifiedPush connector; also used by `flutter_secure_storage` in both flavors) | `client/` Android | Apache-2.0 |
| Firebase Cloud Messaging `com.google.firebase:firebase-messaging` (Firebase BoM 35.2.0) | `client/` Android `play` flavor only (agent-approval push) | Apache-2.0; its Google Play services dependencies are under the Android Software Development Kit License |
| ZXing Android Embedded `com.journeyapps:zxing-android-embedded` 4.3.0 (JourneyApps) and ZXing core `com.google.zxing:core` 3.5.3 | `client/` Android `foss` flavor (QR scanning) | Apache-2.0 |
| `passkeys_android` 2.15.0 Android code (Corbado GmbH), copied into `client/android/app/src/foss/java/com/corbado/passkeys_android` with the Google Play services FIDO check removed | `client/` Android `foss` flavor (passkeys) | BSD-3-Clause |
| `mobile_scanner` Android code with Google ML Kit, `passkeys_android` with Google Play services auth/FIDO, `purchases_flutter` with Google Play Billing | `client/` Android `play` flavor only | BSD-3-Clause / BSD-3-Clause / MIT; their Google dependencies are under the Android Software Development Kit License or Google's ML Kit terms |

The default `foss` flavor contains no proprietary Google code: no Google Play services, Firebase,
ML Kit or Play Billing (checked by `client/tool/check_foss_apk.sh`).

## Fonts & Wordlists

| Asset                             | Used by                          | License                   |
| --------------------------------- | -------------------------------- | ------------------------- |
| JetBrains Mono, Inter             | `client/`, `apps/extension`      | SIL Open Font License 1.1 |
| Google Sans (subset static cuts)  | `client/`                        | SIL Open Font License 1.1 |
| Noto Sans/Serif family, Roboto (Flutter web fallback fonts, self-hosted in the web build by `client/tool/fallback_fonts.py`) | `client/` (web build output) | SIL Open Font License 1.1 |
| BIP-39 English wordlist           | `liso_crypto`, `@liso/crypto-ts` | MIT                       |
| EFF Long/Short Diceware wordlists | `packs/core-wordlists`           | CC-BY-3.0                 |

## Brand logos

`client/assets/brands/*.svg` are unmodified icons from [Simple Icons](https://simpleicons.org)
16.36.0 (1Password, Apple, Bitwarden, Dashlane, Firefox Browser, Google Chrome, KeePassXC,
LastPass), released under CC0-1.0. The logos are trademarks of their respective owners. Liso uses
them only to identify the import sources on the Import screen; it does not imply endorsement by
or affiliation with those owners.
