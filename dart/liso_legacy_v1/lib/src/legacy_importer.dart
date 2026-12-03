import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'attachments.dart';
import 'crypto/legacy_aes.dart';
import 'errors.dart';
import 'hive/hive_reader.dart';
import 'legacy_keys.dart';
import 'mapping.dart';
import 'model/legacy_models.dart';

/// How the cipher key was obtained from the app-core Persistence box.
enum LegacyCipherKeySource {
  /// `wallet-signature` (its first 32 chars are the cipher key).
  storedSignature,

  /// Re-derived from `wallet-private-key-hex`.
  privateKey,

  /// Decrypted the `wallet` keystore with `wallet-password` (scrypt).
  keystore,
}

/// Result of reading the v1 app-core `Persistence` box. Everything else in
/// that box (S3 credentials, Supabase session, plaintext password, settings)
/// is discarded and never returned.
class LegacyPersistenceUnlock {
  LegacyPersistenceUnlock._({
    required Uint8List cipherKey,
    required this.source,
    required this.address,
    required this.keys,
  }) : _cipherKey = Uint8List.fromList(cipherKey);

  final Uint8List _cipherKey;

  /// Copy of the 32-byte v1 vault key.
  Uint8List get cipherKey => Uint8List.fromList(_cipherKey);
  final LegacyCipherKeySource source;

  /// EIP-55 address from `wallet-address` or derived from the key; may be
  /// null if only a signature was stored and no address.
  final String? address;

  /// The wallet keys, when a private key or keystore was available (needed
  /// to sign legacy bridge challenges). Null for signature-only boxes.
  final LegacyV1Keys? keys;

  void dispose() {
    _cipherKey.fillRange(0, _cipherKey.length, 0);
    keys?.dispose();
  }

  @override
  String toString() => 'LegacyPersistenceUnlock(source: ${source.name})';
}

/// What a user-supplied file looks like.
enum LegacyFileKind {
  /// Plaintext vault JSON export (`.json`).
  plainVaultJson,

  /// Keystore V3 (`.wallet.json`).
  keystore,

  /// Padded base64 text: probably v1 Cipher Tool output.
  cipherToolText,

  /// Probably an encrypted `vault.liso` / `.liso` export / `.liso.enc`
  /// (length is a positive multiple of 16).
  encrypted,
  unknown,
}

/// The single entry point v2 uses to read Liso v1 data. Read-only: it never
/// writes, locks or opens a user's original v1 file for writing, and copies
/// `.hive` files to a private temp directory before reading them.
class LegacyImporter {
  const LegacyImporter({this.tempRoot});

  /// Parent for temporary copies. Defaults to [Directory.systemTemp].
  final Directory? tempRoot;

  /// v1 vault box names inside `<AppSupport>/hive/`.
  static const vaultBoxNames = ['items', 'groups', 'categories'];

  // ------------------------------------------------------------- (a) Hive

  /// Imports the v1 vault boxes from [hiveDirectory] (`<AppSupport>/hive`)
  /// with the v1 [cipherKey]. Missing boxes count as empty.
  ///
  /// Throws [LegacyWrongKeyException] if [cipherKey] does not match; the
  /// original files are untouched either way.
  Future<LegacyVault> importHiveDirectory(
    String hiveDirectory, {
    required Uint8List cipherKey,
  }) async {
    return _withCopies(
      [for (final n in vaultBoxNames) File('$hiveDirectory/$n.hive')],
      (copies) async {
        final snapshots = <String, HiveBoxSnapshot>{};
        for (var i = 0; i < vaultBoxNames.length; i++) {
          final name = vaultBoxNames[i];
          final copy = copies[i];
          final bytes = copy == null ? Uint8List(0) : await copy.readAsBytes();
          snapshots[name] =
              HiveReader.parse(bytes, boxName: name, key: cipherKey);
        }
        return vaultFromHiveSnapshots(
          items: snapshots['items']!,
          groups: snapshots['groups']!,
          categories: snapshots['categories']!,
        );
      },
    );
  }

  // ------------------------------------------------------------- (b) Persistence

  /// Reads the app-core `Persistence` box file ([boxFile], named after the
  /// build's `HIVE_BOX_NAME`, in `<AppDocuments>/`) with the build's static
  /// [staticKey] and returns the v1 cipher key. Copies the file first.
  ///
  /// Order: `wallet-signature`, then `wallet-private-key-hex`, then the
  /// `wallet` keystore with `wallet-password`. Throws
  /// [LegacyFormatException] if none is present (ask the user for the seed).
  Future<LegacyPersistenceUnlock> unlockPersistenceBox(
    String boxFile, {
    required Uint8List staticKey,
  }) async {
    return _withCopies([File(boxFile)], (copies) async {
      final copy = copies.single;
      if (copy == null) {
        throw const LegacyFormatException('Persistence box file not found');
      }
      final snap = HiveReader.parse(await copy.readAsBytes(),
          boxName: 'persistence', key: staticKey);
      return unlockFromPersistenceEntries(snap.entries);
    });
  }

  /// Same as [unlockPersistenceBox] for already-parsed entries.
  static LegacyPersistenceUnlock unlockFromPersistenceEntries(
      Map<Object, Object?> entries) {
    String? s(String k) {
      final v = entries[k];
      return v is String && v.isNotEmpty ? v : null;
    }

    final storedAddress = s('wallet-address');
    final signature = s('wallet-signature');
    final pkHex = s('wallet-private-key-hex');
    LegacyV1Keys? keys;
    if (pkHex != null) {
      try {
        keys = LegacyV1Keys.fromPrivateKeyHex(pkHex);
      } on LegacyFormatException {
        keys = null;
      }
    }
    if (signature != null && signature.length >= 32) {
      return LegacyPersistenceUnlock._(
        cipherKey: LegacyV1Keys.cipherKeyFromSignature(signature),
        source: LegacyCipherKeySource.storedSignature,
        address: storedAddress ?? keys?.address,
        keys: keys,
      );
    }
    if (keys != null) {
      return LegacyPersistenceUnlock._(
        cipherKey: keys.cipherKey,
        source: LegacyCipherKeySource.privateKey,
        address: storedAddress ?? keys.address,
        keys: keys,
      );
    }
    final keystore = s('wallet');
    final password = s('wallet-password');
    if (keystore != null && password != null) {
      final k = LegacyV1Keys.fromKeystore(keystore, password);
      return LegacyPersistenceUnlock._(
        cipherKey: k.cipherKey,
        source: LegacyCipherKeySource.keystore,
        address: storedAddress ?? k.address,
        keys: k,
      );
    }
    throw const LegacyFormatException(
        'Persistence box holds no usable wallet credentials');
  }

  /// Path 1 in one call: unlock the Persistence box, then import the vault
  /// boxes. The caller owns (and should dispose) the returned unlock.
  Future<({LegacyVault vault, LegacyPersistenceUnlock unlock})>
      importInstalledApp({
    required String hiveDirectory,
    required String persistenceBoxFile,
    required Uint8List staticKey,
  }) async {
    final unlock =
        await unlockPersistenceBox(persistenceBoxFile, staticKey: staticKey);
    final key = unlock.cipherKey;
    try {
      final vault = await importHiveDirectory(hiveDirectory, cipherKey: key);
      return (vault: vault, unlock: unlock);
    } finally {
      key.fillRange(0, key.length, 0);
    }
  }

  // ------------------------------------------------------------- (c) .liso

  /// Decrypts and parses `vault.liso`, a `.liso` export or a cloud backup.
  ///
  /// Throws [LegacyDecryptException] for a wrong key or a non-vault file.
  LegacyVault importLisoBytes(Uint8List bytes, {required Uint8List cipherKey}) {
    final plain = LegacyAes.decrypt(bytes, cipherKey);
    final Object? json;
    try {
      json = jsonDecode(utf8.decode(plain));
    } on FormatException {
      throw const LegacyDecryptException(
          'Decrypted data is not vault JSON (wrong key or not a vault file)');
    }
    return vaultFromJson(json, source: LegacySource.lisoFile);
  }

  /// [importLisoBytes] with keys derived from the v1 recovery phrase.
  LegacyVault importLisoWithMnemonic(Uint8List bytes, String mnemonic) {
    final keys = LegacyV1Keys.fromMnemonic(mnemonic);
    try {
      return importLisoBytes(bytes, cipherKey: keys.cipherKey);
    } finally {
      keys.dispose();
    }
  }

  /// [importLisoBytes] with keys from a `.wallet.json` and its password.
  LegacyVault importLisoWithKeystore(
    Uint8List bytes, {
    required String keystoreJson,
    required String password,
  }) {
    final keys = LegacyV1Keys.fromKeystore(keystoreJson, password);
    try {
      return importLisoBytes(bytes, cipherKey: keys.cipherKey);
    } finally {
      keys.dispose();
    }
  }

  // ------------------------------------------------------------- (d) JSON

  /// Parses a plaintext `.json` vault export.
  LegacyVault importPlainJson(Uint8List bytes) {
    final Object? json;
    try {
      json = jsonDecode(utf8.decode(bytes));
    } on FormatException {
      throw const LegacyFormatException('Not a JSON vault export');
    }
    return vaultFromJson(json, source: LegacySource.plainJson);
  }

  // ------------------------------------------------------------- helpers

  /// Decrypts a `.liso.enc` attachment (or passes through a pre-0.8.0
  /// plaintext upload).
  LegacyAttachmentPayload decryptAttachment(
          Uint8List bytes, Uint8List cipherKey) =>
      decodeLegacyAttachment(bytes, cipherKey);

  /// Decrypts v1 Cipher Tool text output (padded base64 of the v1 cipher).
  String decryptCipherToolText(String base64Text, Uint8List cipherKey) {
    final Uint8List bytes;
    try {
      bytes = base64Decode(base64Text.trim());
    } on FormatException {
      throw const LegacyFormatException('Cipher Tool text is not base64');
    }
    final plain = LegacyAes.decrypt(bytes, cipherKey);
    try {
      return utf8.decode(plain);
    } on FormatException {
      throw const LegacyDecryptException('Decrypted text is not UTF-8');
    }
  }

  /// Maps already-parsed vault box snapshots (see [HiveReader.parse]).
  static LegacyVault vaultFromSnapshots({
    required HiveBoxSnapshot items,
    required HiveBoxSnapshot groups,
    required HiveBoxSnapshot categories,
  }) =>
      vaultFromHiveSnapshots(items: items, groups: groups, categories: categories);

  /// Guesses the kind of a user-supplied v1 file without decrypting.
  static LegacyFileKind detectFileKind(Uint8List bytes) {
    var i = 0;
    while (i < bytes.length && (bytes[i] == 0x20 || bytes[i] == 0x0a ||
        bytes[i] == 0x0d || bytes[i] == 0x09 || bytes[i] == 0xef ||
        bytes[i] == 0xbb || bytes[i] == 0xbf)) {
      i++;
    }
    if (i < bytes.length && bytes[i] == 0x7b) {
      try {
        final j = jsonDecode(utf8.decode(bytes));
        if (j is Map) {
          if (j['version'] == 3 && (j['crypto'] ?? j['Crypto']) is Map) {
            return LegacyFileKind.keystore;
          }
          if (j['items'] is List) return LegacyFileKind.plainVaultJson;
        }
      } on FormatException {
        // fall through
      }
    }
    final text = String.fromCharCodes(bytes).trim();
    if (text.length >= 24 &&
        text.length % 4 == 0 &&
        RegExp(r'^[A-Za-z0-9+/]+={0,2}$').hasMatch(text)) {
      try {
        final raw = base64Decode(text);
        if (raw.length % 16 == 0) return LegacyFileKind.cipherToolText;
      } on FormatException {
        // fall through
      }
    }
    if (bytes.isNotEmpty && bytes.length % 16 == 0) {
      return LegacyFileKind.encrypted;
    }
    return LegacyFileKind.unknown;
  }

  Future<T> _withCopies<T>(
    List<File> originals,
    Future<T> Function(List<File?> copies) body,
  ) async {
    final tmp = await (tempRoot ?? Directory.systemTemp)
        .createTemp('liso_legacy_v1_');
    try {
      final copies = <File?>[];
      for (var i = 0; i < originals.length; i++) {
        final src = originals[i];
        if (await src.exists()) {
          copies.add(await src.copy('${tmp.path}/$i-${_baseName(src.path)}'));
        } else {
          copies.add(null);
        }
      }
      return await body(copies);
    } finally {
      try {
        await tmp.delete(recursive: true);
      } on FileSystemException {
        // Best effort; the copies hold ciphertext only.
      }
    }
  }

  static String _baseName(String path) =>
      path.split(RegExp(r'[/\\]')).last;
}

// --------------------------------------------------------------- vault builders

/// Builds a [LegacyVault] from vault JSON (`vault.liso` plaintext or `.json`
/// export). Drops the `persistence` map.
LegacyVault vaultFromJson(Object? json, {required LegacySource source}) {
  if (json is! Map<String, dynamic>) {
    throw const LegacyFormatException('Vault JSON is not an object');
  }
  final rawItems = json['items'];
  if (rawItems is! List) {
    throw const LegacyFormatException('Vault JSON has no items list');
  }
  final issues = <LegacyImportIssue>[];

  List<T> mapList<T>(String box, Object? list, T Function(Object?) f) {
    if (list == null) return [];
    if (list is! List) {
      issues.add(LegacyImportIssue(box: box, reason: '$box is not a list'));
      return [];
    }
    final out = <T>[];
    for (var i = 0; i < list.length; i++) {
      try {
        out.add(f(list[i]));
      } on MappingError catch (e) {
        issues.add(LegacyImportIssue(box: box, key: i, reason: e.message));
      }
    }
    return out;
  }

  final persistence = json['persistence'];
  LegacyMetadata? metadata;
  if (json['metadata'] != null) {
    try {
      metadata = metadataFromJson(json['metadata']);
    } on MappingError catch (e) {
      issues.add(LegacyImportIssue(box: 'metadata', reason: e.message));
    }
  }
  final version = json['version'];
  return LegacyVault(
    source: source,
    groups: mapList('groups', json['groups'], groupFromJson),
    categories: mapList('categories', json['categories'], categoryFromJson),
    items: mapList('items', rawItems, itemFromJson),
    version: version is int ? version : null,
    metadata: metadata,
    report: LegacyImportReport(
      unreadable: issues,
      discardedPersistenceKeys: persistence is Map ? persistence.length : 0,
    ),
  );
}

/// Builds a [LegacyVault] from parsed vault box snapshots.
LegacyVault vaultFromHiveSnapshots({
  required HiveBoxSnapshot items,
  required HiveBoxSnapshot groups,
  required HiveBoxSnapshot categories,
}) {
  final issues = <LegacyImportIssue>[];
  final tails = <String, int>{};

  List<T> mapBox<T>(
      HiveBoxSnapshot snap, int typeId, T Function(HiveRecord) f) {
    for (final u in snap.unreadable) {
      issues.add(LegacyImportIssue(
        box: snap.boxName,
        key: u.key,
        typeId: u.typeId,
        offset: u.offset,
        reason: u.reason,
      ));
    }
    if (snap.corruptTailOffset != null) {
      tails[snap.boxName] = snap.corruptTailOffset!;
    }
    final out = <T>[];
    for (final e in snap.entries.entries) {
      final v = e.value;
      if (v is! HiveRecord) {
        issues.add(LegacyImportIssue(
            box: snap.boxName,
            key: e.key,
            reason: 'Not a custom object (${v.runtimeType})'));
        continue;
      }
      if (v.typeId != typeId) {
        issues.add(LegacyImportIssue(
          box: snap.boxName,
          key: e.key,
          typeId: v.typeId,
          reason: preRenumberingTypeIds.contains(v.typeId)
              ? 'Pre-2022-05-28 type id ${v.typeId} (old layout, not mapped)'
              : 'Unknown type id ${v.typeId}',
        ));
        continue;
      }
      try {
        out.add(f(v));
      } on MappingError catch (err) {
        issues.add(LegacyImportIssue(
            box: snap.boxName, key: e.key, typeId: v.typeId, reason: err.message));
      }
    }
    return out;
  }

  return LegacyVault(
    source: LegacySource.hiveBoxes,
    groups: mapBox(groups, typeGroup, groupFromHive),
    categories: mapBox(categories, typeCategory, categoryFromHive),
    items: mapBox(items, typeItem, itemFromHive),
    report: LegacyImportReport(unreadable: issues, corruptTails: tails),
  );
}
