/// Quarantined, read-only decoder for Liso v1 (1.3.5) data.
///
/// v2 code must use this package only through [LegacyImporter] (plus the
/// model, key and error types it returns). See README.md for the rules.
library;

export 'src/attachments.dart'
    show
        LegacyAttachmentIndex,
        LegacyAttachmentPayload,
        LegacyStoredObject,
        hasKnownFileSignature,
        legacyEncryptedSuffix;
export 'src/crypto/legacy_aes.dart' show LegacyAes;
export 'src/crypto/legacy_bip39.dart' show legacyMnemonicToSeed;
export 'src/crypto/legacy_keystore.dart' show decryptKeystoreV3;
export 'src/errors.dart';
export 'src/hive/hive_reader.dart'
    show HiveBoxSnapshot, HiveReader, HiveRecord, HiveUnreadableEntry;
export 'src/legacy_importer.dart'
    show
        LegacyCipherKeySource,
        LegacyFileKind,
        LegacyImporter,
        LegacyPersistenceUnlock;
export 'src/legacy_keys.dart';
export 'src/model/legacy_models.dart';
