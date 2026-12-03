# liso_sdk

The Liso 2 vault engine, shared by the Flutter app (`client/`) and the `liso` CLI (`dart/cli`).
Pure Dart with no Flutter imports; it runs on the Dart VM and on the web.

- **Account flows:** create an account, recovery-phrase login, unlock, biometric, PIN and passkey
  quick unlock, password change, recovery-phrase rotation, QR device pairing, account deletion.
- **Local-first store and sync:** an encrypted SQLite store (`SqliteLocalStore`; native sqlite3,
  or a WASM sqlite3 database on the web) that holds only ciphertext and sync state, the sync
  engine and the API client for `server/sync`.
- **Features:** items, folders, 2FA codes, password generator, password health, sharing with
  Safety Numbers, encrypted files, devices, exports (`.liso`, CSV, JSON), importers, the Cipher
  Tool and Liso v1 migration.

All cryptography goes through [`liso_crypto`](../liso_crypto/README.md), which implements
[packages/crypto-spec/SPEC.md](../../packages/crypto-spec/SPEC.md); wire types come from
`liso_contracts`, packs and importers from `liso_packs`, and v1 decoding from
[`liso_legacy_v1`](../liso_legacy_v1/README.md).

```dart
import 'package:liso_sdk/liso_sdk.dart';
import 'package:liso_sdk/io.dart'; // file-based key store for the VM (CLI, tests)
```

The API is not stable yet and the package is not published to pub.dev; depend on it by path from
this repository.

## Commands

```sh
cd dart
dart pub get
dart analyze --fatal-infos liso_sdk
(cd liso_sdk && dart test)
```

The first run builds libsodium and SQLite through Dart build hooks, so a C toolchain is needed.

License: Apache-2.0.
