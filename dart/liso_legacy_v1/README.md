# liso_legacy_v1

Read-only decoder for **Liso v1 (1.3.5)** data, used only to migrate users to v2
(`docs/PLAN.md` §8). Apache-2.0.

It re-implements, in pure Dart on `pointycastle` and `crypto`, exactly what v1 did with
`bip39 1.0.6`, `bip32 2.0.0`, `eth_sig_util 0.0.9`, `encrypt 5.0.1` / `pointycastle 4.0.0`,
`web3dart 3.0.2` and `hive_ce 2.19.3`. Known-answer tests generated with those original packages
prove it byte for byte.

## Quarantine rules

1. **One door.** v2 code uses this package only through `LegacyImporter` and the types it returns
   (`LegacyVault`, `LegacyV1Keys`, `LegacyPersistenceUnlock`, the `Legacy*` errors). Nothing else in
   v2 may import `src/` or reuse these primitives.
2. **Never for new data.** The v1 constructions are weak: AES-SIC with a zero IV and no MAC, a
   120-bit key made of ASCII hex, Ethereum keys as vault keys. They exist here for reading old data
   and signing legacy bridge challenges only. New formats live in `packages/crypto-spec/SPEC.md`.
3. **Copy first, read only.** `LegacyImporter` copies every `.hive` file to a private temp
   directory before reading it and deletes the copies afterwards. The Hive parser works on bytes:
   it never opens, locks, compacts or truncates a file. (hive_ce itself truncates a box at the first
   bad frame, so opening an original with a wrong key could destroy data.)
4. **Discard secrets you do not need.** The vault JSON `persistence` map (plaintext wallet
   password, S3 keys, Supabase session, settings) is dropped on import; only its key count is
   reported. From the app-core `Persistence` box only the cipher key, the address and the wallet
   keys are returned.
5. **No logging of secrets.** `toString()` on keys, fields, seeds and OTP configs is redacted.
   Errors never include key material or plaintext. Call `dispose()` on `LegacyV1Keys` and
   `LegacyPersistenceUnlock` when done.
6. **Unknown data is reported, not fatal.** Unknown Hive type IDs (including pre-2022-05-28 IDs
   1/2/3/4/12), non-generated layouts, bad frames and malformed JSON entries go to
   `LegacyVault.report`; the rest of the vault still imports.
7. **Tests use public data only.** Fixtures use public BIP-39 test mnemonics and fake values. The
   Persistence fixture box is encrypted with a fake key
   (`sha256("liso-legacy-v1 FAKE fixture static key")`), never the production `HIVE_SECRET_KEY`.

## API

```dart
const importer = LegacyImporter();

// (a) Hive vault boxes (<AppSupport>/hive) with a known cipher key
final vault = await importer.importHiveDirectory(hiveDir, cipherKey: key);

// (b) app-core Persistence box (<AppDocuments>/<HIVE_BOX_NAME>.hive) + static key -> cipher key
final unlock = await importer.unlockPersistenceBox(boxFile, staticKey: staticKey);
// (a)+(b) in one call (migration path 1)
final r = await importer.importInstalledApp(
    hiveDirectory: hiveDir, persistenceBoxFile: boxFile, staticKey: staticKey);

// (c) vault.liso / .liso export / cloud backup
importer.importLisoWithMnemonic(bytes, mnemonic);
importer.importLisoWithKeystore(bytes, keystoreJson: json, password: pw);
importer.importLisoBytes(bytes, cipherKey: key);

// (d) plaintext .json export
importer.importPlainJson(bytes);

// Keys, bridge signing, attachments, Cipher Tool
final keys = LegacyV1Keys.fromMnemonic(mnemonic); // or fromKeystore / fromPrivateKeyHex
keys.address; keys.cipherKey; keys.signPersonalMessage(challenge);
importer.decryptAttachment(encBytes, key);       // handles pre-0.8.0 plaintext uploads
importer.decryptCipherToolText(base64Text, key);
LegacyAttachmentIndex(listing).resolveAll(vault.attachmentRefs); // ETag -> object key
```

Crypto calls (scrypt, PBKDF2, secp256k1) are synchronous and slow in pure Dart: run them in an
isolate from UI code.

## v1 facts encoded here

- Seed: `bip39.mnemonicToSeed` with no NFKD; bytes from `Uint8List.fromList(mnemonic.codeUnits)`.
  Input is trimmed (as v1's restore screen did), nothing else.
- Key: BIP-32 `m/44'/60'/0'/0/0` → EIP-191 `personal_sign("liso")` (RFC 6979, low-s) →
  signature `0x‖r‖s‖v` → cipher key = ASCII of its first 32 characters.
- Cipher: AES-256 SIC (CTR, 128-bit big-endian counter), PKCS7, 16 zero-byte IV. v1 could not
  encrypt an empty input; neither can `LegacyAes.encrypt`.
- Supabase: `<EIP55>-0@liso.dev`, password = first 20 chars of `personal_sign("auth")`.
- Keystore V3: scrypt N=8192 r=8 p=1, aes-128-ctr, keccak MAC, no `address` field.
- Hive: frames `u32 len ‖ key ‖ value ‖ crc32`, CRC seeded with `crc32(sha256(key))`, value =
  `IV(16) ‖ AES-256-CBC(PKCS7)`. User type IDs are stored +32. Vault boxes hold only custom
  groups and categories.

## Regenerating the vectors

`tool/kat_generator` is a throwaway project pinned to the v1 packages (its own pubspec, not a
workspace member, excluded from analysis). It copies the v1 Hive models
(`lib/v1_models.dart`, AGPL-3.0 origin, same copyright holder) to write byte-exact boxes.

```sh
cd dart/liso_legacy_v1/tool/kat_generator
dart pub get
dart run bin/generate.dart
```

It rewrites `test/fixtures/` (Hive frames use random IVs, so hashes change on every run) and
`packages/crypto-spec/vectors/legacy-v1.json`. Commit both together.

## Fixtures (`test/fixtures/`)

| File | What |
|---|---|
| `vectors.json` | All KATs plus a sha256 index of every fixture |
| `vault.liso` | Encrypted vault JSON: 24 field types, custom groups/categories, trashed and deleted items, reserved seed item, Quill Delta, address extra map, OTP item, persistence map with fake secrets |
| `<EIP55>-Jul-01-2024_08-00_AM.liso` / `.json` | Encrypted and plaintext exports |
| `vault.plain.json` | The plaintext the generator encrypted (fidelity oracle) |
| `<EIP55>.wallet.json` | Keystore V3, password `test-password` |
| `attachments/photo.png(.liso.enc)` | Attachment and its v1 encryption |
| `attachments/legacy-plain.pdf` | Unencrypted pre-0.8.0 style upload |
| `cipher_tool.txt` | Cipher Tool base64 output |
| `hive/app_support/hive/*.hive` | `items`, `groups`, `categories` boxes (cipher key), with superseded and deletion frames, an Aug-2022 item with `List<HiveDomain>` (typeId 31), and an empty `secret_persistence` |
| `hive/app_documents*/fixture_persistence.hive` | Persistence boxes (fake static key): with signature, private key only, keystore + password only |
| `hive/unknown_types/items.hive` | Items around a generated-layout typeId 99 frame and an opaque typeId 98 frame |
