// SPDX-License-Identifier: Apache-2.0
/// The shared Liso engine for the Flutter app and the `liso` CLI: account flows (create,
/// recovery login, unlock, biometrics, password change, recovery rotation, deletion, QR
/// pairing), the local-first vault engine with sync, and feature services.
///
/// Pure Dart; runs on the VM and the web. [SqliteLocalStore] opens native sqlite3 by default and
/// takes a WASM sqlite3 database on the web. `package:liso_sdk/io.dart` adds the file key store.
library;

export 'src/account/identity_directory.dart';
export 'src/account/pairing.dart';
export 'src/account/passkey_unlock.dart';
export 'src/account/quick_unlock.dart';
export 'src/account/stored_account.dart';
export 'src/core/errors.dart';
export 'src/core/ids.dart'
    show Clock, SystemClock, FakeClock, newUuidV7, isUuid;
export 'src/core/wire_formats.dart'
    show
        displayLisoId,
        wireLisoId,
        PairingGrantPayload,
        personalVaultKeyEntry,
        openPersonalVaultKeyEntry;
export 'src/features/account_move.dart';
export 'src/features/aliases.dart';
export 'src/features/approvals.dart';
export 'src/features/cipher_tool.dart';
export 'src/features/contacts.dart';
export 'src/features/devices.dart';
export 'src/features/emergency.dart';
export 'src/features/exchange.dart';
export 'src/features/exports.dart';
export 'src/features/files.dart';
export 'src/features/folders.dart';
export 'src/features/generator.dart';
export 'src/features/health.dart';
export 'src/features/import_files.dart';
export 'src/features/importers.dart';
export 'src/features/items.dart';
export 'src/features/legacy_migration.dart';
export 'src/features/otp.dart';
export 'src/features/sends.dart';
export 'src/features/sharing.dart';
export 'src/features/signing.dart';
export 'src/features/ssh_keys.dart';
export 'src/features/travel_mode.dart';
export 'src/features/web3.dart';
export 'src/keystore/secure_key_store.dart';
export 'src/liso.dart';
export 'src/store/local_store.dart';
export 'src/store/memory_store.dart';
export 'src/store/sqlite_store.dart';
export 'src/sync/sync_engine.dart';
export 'src/transport/account_socket.dart';
export 'src/transport/api_client.dart';
export 'src/transport/session.dart';
export 'src/vault/keyring.dart';
export 'src/vault/vault_engine.dart';
