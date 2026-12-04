// SPDX-License-Identifier: Apache-2.0
import 'dart:convert';
import 'dart:typed_data';

import 'package:liso_contracts/liso_contracts.dart';
import 'package:liso_crypto/liso_crypto.dart' as cr;

import '../core/crypto_jobs.dart';
import '../core/errors.dart';
import '../core/ids.dart';
import '../liso.dart';
import 'items.dart';
import 'otp.dart';

/// Plaintext inside a `.liso` export (SDK-defined; contracts do not specify it yet):
/// `{format: "liso.export", version: 1, exported_at, vaults: [{vault_id, kind, name, records:
/// [{record_id, record_type, payload}]}]}`. File contents are not included (manifests are).
class LisoExportBundle {
  LisoExportBundle({required this.exportedAt, required this.vaults});

  factory LisoExportBundle.fromJson(Map<String, Object?> j) {
    if (j['format'] != 'liso.export' || j['version'] != 1) {
      throw const LisoUnsupportedException('unknown export format');
    }
    return LisoExportBundle(
      exportedAt: (j['exported_at']! as num).toInt(),
      vaults: [
        for (final v in j['vaults']! as List<Object?>)
          ExportedVault.fromJson(v! as Map<String, Object?>),
      ],
    );
  }

  final int exportedAt;
  final List<ExportedVault> vaults;

  int get recordCount => vaults.fold(0, (n, v) => n + v.records.length);

  Map<String, Object?> toJson() => {
    'format': 'liso.export',
    'version': 1,
    'exported_at': exportedAt,
    'vaults': [for (final v in vaults) v.toJson()],
  };
}

class ExportedVault {
  ExportedVault({
    required this.vaultId,
    required this.kind,
    required this.name,
    required this.records,
  });

  factory ExportedVault.fromJson(Map<String, Object?> j) => ExportedVault(
    vaultId: j['vault_id']! as String,
    kind: j['kind']! as String,
    name: j['name'] as String?,
    records: [
      for (final r
          in (j['records']! as List<Object?>).cast<Map<String, Object?>>())
        (
          r['record_id']! as String,
          RecordPayload.fromJson(r['payload']! as Map<String, Object?>),
        ),
    ],
  );

  final String vaultId;
  final String kind;
  final String? name;
  final List<(String, RecordPayload)> records;

  Map<String, Object?> toJson() => {
    'vault_id': vaultId,
    'kind': kind,
    'name': name,
    'records': [
      for (final (id, p) in records)
        {'record_id': id, 'record_type': p.type, 'payload': p.toJson()},
    ],
  };
}

/// Exports: `.liso` encrypted backups (Argon2id passphrase, SPEC §11) and plaintext JSON/CSV,
/// which need an explicit acknowledgement because they contain every secret in the clear.
class ExportService {
  ExportService(this.liso);

  final Liso liso;

  LisoExportBundle bundle({
    List<String>? vaultIds,
    bool includeTrashed = true,
  }) {
    final e = liso.engine;
    final ids = vaultIds ?? [for (final v in e.vaults) v.vaultId];
    return LisoExportBundle(
      exportedAt: liso.clock.nowMs(),
      vaults: [
        for (final id in ids)
          ExportedVault(
            vaultId: id,
            kind: e.vault(id).kind,
            name: liso.sharing.vaultName(id),
            records: [
              for (final d in e.records(id))
                if (d.payload case final RecordPayload p)
                  if (includeTrashed || p is! ItemRecord || p.trashedAt == null)
                    (d.recordId, p),
            ],
          ),
      ],
    );
  }

  /// Encrypted `.liso` bytes. Argon2id and encryption run on a worker isolate unless
  /// [LisoConfig.kdfInIsolate] is false.
  Future<Uint8List> exportEncryptedAsync(
    String passphrase, {
    List<String>? vaultIds,
  }) => encryptBundleAsync(bundle(vaultIds: vaultIds), passphrase);

  /// Encrypted `.liso` bytes of any [bundle], for example the read-only copy of another
  /// account's vaults a trusted contact opened through emergency access.
  Future<Uint8List> encryptBundleAsync(
    LisoExportBundle bundle,
    String passphrase,
  ) async {
    final pt = Uint8List.fromList(utf8.encode(jsonEncode(bundle.toJson())));
    try {
      return await runCryptoJob(
        _encryptJob(
          passphrase,
          liso.config.kdf.newParams(),
          uuidBytes(newUuidV7(clock: liso.clock)),
          pt,
          liso.config.kdf.allowWeakForTesting,
        ),
        isolate: liso.config.kdfInIsolate,
      );
    } finally {
      cr.wipe(pt);
    }
  }

  static Uint8List Function() _encryptJob(
    String passphrase,
    cr.KdfParams params,
    Uint8List exportId,
    Uint8List plaintext,
    bool allowWeakForTesting,
  ) => () {
    try {
      return cr.encryptExport(
        passphrase: passphrase,
        params: params,
        exportId: exportId,
        plaintext: plaintext,
        allowWeakForTesting: allowWeakForTesting,
      );
    } finally {
      cr.wipe(
        plaintext,
      ); // the worker's copy (inline: the caller's buffer, wiped anyway)
    }
  };

  /// Encrypted `.liso` bytes, derived on the calling isolate (blocks it for the Argon2id
  /// cost). Prefer [exportEncryptedAsync].
  Uint8List exportEncrypted(String passphrase, {List<String>? vaultIds}) {
    final pt = Uint8List.fromList(
      utf8.encode(jsonEncode(bundle(vaultIds: vaultIds).toJson())),
    );
    try {
      return cr.encryptExport(
        passphrase: passphrase,
        params: liso.config.kdf.newParams(),
        exportId: uuidBytes(newUuidV7(clock: liso.clock)),
        plaintext: pt,
        allowWeakForTesting: liso.config.kdf.allowWeakForTesting,
      );
    } finally {
      cr.wipe(pt);
    }
  }

  /// Opens a `.liso` file (does not need an unlocked vault). Argon2id and decryption run on a
  /// worker isolate unless [isolate] is false.
  static Future<LisoExportBundle> readEncryptedAsync(
    Uint8List data,
    String passphrase, {
    bool isolate = true,
  }) async {
    final Uint8List pt;
    try {
      pt = await runSecretJob(_decryptJob(data, passphrase), isolate: isolate);
    } on cr.LisoCryptoException catch (e) {
      throw LisoAuthException('cannot open export (${e.code.wire})');
    }
    try {
      return LisoExportBundle.fromJson(
        jsonDecode(utf8.decode(pt)) as Map<String, Object?>,
      );
    } finally {
      cr.wipe(pt);
    }
  }

  static Uint8List Function() _decryptJob(Uint8List data, String passphrase) =>
      () => cr.decryptExport(passphrase: passphrase, data: data).plaintext;

  /// Opens a `.liso` file on the calling isolate (blocks it for the Argon2id cost). Prefer
  /// [readEncryptedAsync].
  static LisoExportBundle readEncrypted(Uint8List data, String passphrase) {
    final cr.DecryptedExport d;
    try {
      d = cr.decryptExport(passphrase: passphrase, data: data);
    } on cr.LisoCryptoException catch (e) {
      throw LisoAuthException('cannot open export (${e.code.wire})');
    }
    try {
      return LisoExportBundle.fromJson(
        jsonDecode(utf8.decode(d.plaintext)) as Map<String, Object?>,
      );
    } finally {
      cr.wipe(d.plaintext);
    }
  }

  /// Restores items, folders and templates from a bundle into [vaultId] with new ids
  /// (folder references remapped). Returns the number of records written.
  Future<int> restore(LisoExportBundle b, {String? vaultId}) async {
    final target = vaultId ?? liso.personalVaultId;
    final e = liso.engine;
    var n = 0;
    for (final v in b.vaults) {
      final folderMap = <String, String>{};
      for (final (_, p) in v.records) {
        if (p is FolderRecord) folderMap[p.id] = newUuidV7(clock: liso.clock);
      }
      for (final (_, p) in v.records) {
        switch (p) {
          case FolderRecord():
            await e.put(
              target,
              FolderRecord.fromJson({
                ...p.toJson(),
                'id': folderMap[p.id],
                'parent_id': p.parentId == null ? null : folderMap[p.parentId],
              }),
            );
            n++;
          case ItemRecord():
            await e.put(
              target,
              patchItem(p, {
                'id': newUuidV7(clock: liso.clock),
                'folder_id': p.folderId == null ? null : folderMap[p.folderId],
                'attachments': const <String>[],
              }),
            );
            n++;
          case TemplateRecord():
            await e.put(target, p);
            n++;
          default:
            break; // vault meta, settings, history, manifests and packs stay per vault
        }
      }
    }
    return n;
  }

  void _requireAck(bool ack) {
    if (!ack) throw const LisoPlaintextExportException();
  }

  /// Plaintext JSON of everything. Pass [acknowledgePlaintext] = true after warning the user.
  String exportPlainJson({
    required bool acknowledgePlaintext,
    List<String>? vaultIds,
  }) {
    _requireAck(acknowledgePlaintext);
    return const JsonEncoder.withIndent('  ')
        .convert(bundle(vaultIds: vaultIds).toJson());
  }

  /// Plaintext CSV of items (`vault,folder,title,template,username,password,url,totp,notes,
  /// tags,favorite`). Pass [acknowledgePlaintext] = true after warning the user.
  String exportCsv({
    required bool acknowledgePlaintext,
    List<String>? vaultIds,
  }) {
    _requireAck(acknowledgePlaintext);
    const header = [
      'vault',
      'folder',
      'title',
      'template',
      'username',
      'password',
      'url',
      'totp',
      'notes', //
      'tags', 'favorite',
    ];
    final rows = <List<String>>[header];
    for (final vi in liso.items.list(
      vaultId: vaultIds?.length == 1 ? vaultIds!.first : null,
    )) {
      if (vaultIds != null && !vaultIds.contains(vi.vaultId)) continue;
      final i = vi.item;
      String byType(Set<String> types, [String? key]) {
        for (final f in i.fields) {
          if ((key != null && f.id == key) ||
              (key == null && types.contains(f.type))) {
            final v = fieldValue(f);
            if (v is String && v.isNotEmpty) return v;
          }
        }
        return '';
      }

      final totp = i.fields
          .where((f) => f.type == 'totp')
          .map(fieldValue)
          .whereType<Map<String, Object?>>()
          .map((m) => Otp.formatTotpUri(TotpValue.fromJson(m)))
          .firstOrNull;
      rows.add([
        liso.sharing.vaultName(vi.vaultId) ?? vi.vaultId,
        i.folderId == null
            ? ''
            : (liso.folders.get(vi.vaultId, i.folderId!)?.nameValue ?? ''),
        i.title,
        i.template.templateId,
        byType(const {}, 'username').isNotEmpty
            ? byType(const {}, 'username')
            : byType(const {'email'}),
        byType(const {'password'}),
        i.urls.isNotEmpty ? i.urls.first.url : byType(const {'url'}),
        totp ?? '',
        [
          i.notes,
          byType(const {}, 'note'),
        ].where((s) => s.isNotEmpty).join('\n'),
        i.tags.join(','),
        i.favorite ? 'true' : 'false',
      ]);
    }
    return rows.map((r) => r.map(_csv).join(',')).join('\r\n');
  }

  static String _csv(String v) =>
      RegExp(r'[",\r\n]').hasMatch(v) ? '"${v.replaceAll('"', '""')}"' : v;
}
