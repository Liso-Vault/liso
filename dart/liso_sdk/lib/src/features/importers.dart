// SPDX-License-Identifier: Apache-2.0
import 'dart:typed_data';

import 'package:liso_contracts/liso_contracts.dart';
import 'package:liso_packs/liso_packs.dart';

import '../core/errors.dart';
import '../core/ids.dart';
import '../liso.dart';
import 'import_files.dart';
import 'items.dart';
import 'otp.dart';

/// Mapped import, ready to commit.
class ImportPlan {
  ImportPlan({
    required this.folders,
    required this.items,
    required this.skipped,
    required this.warnings,
    this.importerIds = const [],
  });
  final List<FolderRecord> folders;
  final List<ItemRecord> items;
  final int skipped;
  final List<String> warnings;

  /// The importers that read the file (several for a Dashlane zip).
  final List<String> importerIds;
}

/// Imports from other password managers through the declarative importers in packs
/// (`packs/core-importers`), mapped to v2 items on pack templates.
class ImportService {
  ImportService(this.liso);

  final Liso liso;

  /// Available importers: `(id, title)`.
  List<(String, String)> get available => [
    for (final i in liso.packs.importers)
      (i['id']! as String, (i['title'] as String?) ?? i['id']! as String),
  ];

  /// Best-matching importer id for [text], or null.
  String? detect(String text) =>
      liso.packs.detectImporter(text)?['id'] as String?;

  /// The files to read in an exported file and the importer for each: a zip (1Password
  /// `.1pux`, Proton Pass, Dashlane) is opened here. With [importerId], importers from the same
  /// source may read it too (Dashlane's `securenotes.csv`, 1Password's CSV). Throws
  /// [ImportFileException] when nothing can read the file.
  List<ImportPart> open(Uint8List bytes, {String? importerId}) =>
      openImportFile(liso.packs, bytes, importerId: importerId);

  /// [open]s an exported file and maps every part (nothing is written).
  ImportPlan planFile(Uint8List bytes, {String? importerId, String? vaultId}) =>
      _planAll([
        for (final p in open(bytes, importerId: importerId))
          (p.importerId, p.text),
      ], vaultId: vaultId);

  /// Runs importer [importerId] and maps the result (nothing is written).
  ImportPlan plan(String importerId, String text, {String? vaultId}) =>
      _planAll([(importerId, text)], vaultId: vaultId);

  ImportPlan _planAll(List<(String, String)> parts, {String? vaultId}) {
    final results = <ImportResult>[];
    for (final (importerId, text) in parts) {
      try {
        results.add(liso.packs.runImporter(importerId, text));
      } on ImportFormatException catch (e) {
        throw LisoSdkException('import failed: ${e.message}');
      }
    }
    final target = vaultId ?? liso.personalVaultId;
    final existing = {
      for (final f in liso.folders.list(target))
        f.nameValue.toLowerCase(): f.id,
    };
    final newFolders = <String, FolderRecord>{};
    final items = <ItemRecord>[];
    final warnings = [for (final r in results) ...r.warnings];
    for (final ii in [for (final r in results) ...r.items]) {
      String? folderId;
      final fname = ii.folder?.trim();
      if (fname != null && fname.isNotEmpty) {
        folderId =
            existing[fname.toLowerCase()] ??
            (newFolders[fname.toLowerCase()] ??= _folder(fname)).id;
      }
      try {
        items.add(mapImported(ii, folderId: folderId));
      } on Object {
        warnings.add('an item could not be mapped (template ${ii.templateId})');
      }
    }
    return ImportPlan(
      folders: newFolders.values.toList(),
      items: items,
      skipped: results.fold(0, (n, r) => n + r.skipped),
      warnings: warnings,
      importerIds: [for (final (id, _) in parts) id],
    );
  }

  FolderRecord _folder(String name) {
    final now = liso.clock.nowMs();
    return FolderRecord(
      schema: LisoRecordSchemas.folder,
      id: newUuidV7(clock: liso.clock),
      nameValue: name,
      parentId: null,
      icon: null,
      color: null,
      createdAt: now,
      updatedAt: now,
    );
  }

  /// Maps one imported item onto its pack template.
  ItemRecord mapImported(ImportedItem ii, {String? folderId}) {
    final t = liso.items.template(ii.templateId);
    final List<String> urls;
    (ii, urls) = normalizeImported(ii, t);
    final types = {for (final f in t.fields) f.key: f.type};
    final labels = {for (final f in t.fields) f.key: f.label};
    final values = <String, Object?>{};
    // Values a typed field cannot hold (an SSH private key, an address, an unparsable 2FA
    // secret) are kept as custom fields instead of being dropped without a word.
    final kept = <ItemField>[];
    for (final e in ii.fields.entries) {
      final type = types[e.key];
      if (type == null) continue;
      final v = _convert(type, e.value);
      if (v == null && e.value.trim().isNotEmpty && type != 'slider') {
        kept.add(
          makeField(
            type: _sensitiveTypes.contains(type) ? 'password' : 'textField',
            id: newUuidV7(clock: liso.clock),
            label: labels[e.key] ?? e.key,
            sensitive: _sensitiveTypes.contains(type),
            value: e.value,
          ),
        );
        continue;
      }
      values[e.key] = v;
    }
    var item = liso.items.newItem(
      templateId: ii.templateId,
      title: ii.title.isEmpty ? t.title : ii.title,
      values: values,
      folderId: folderId,
      tags: ii.tags.toSet().toList(),
      favorite: ii.favorite,
    );
    final extra = [
      ...kept,
      for (final c in ii.customFields)
        makeField(
          type: c.sensitive ? 'password' : 'textField',
          id: newUuidV7(clock: liso.clock),
          label: c.name,
          sensitive: c.sensitive,
          value: c.value,
        ),
    ];
    item = patchItem(item, {
      if (extra.isNotEmpty)
        'fields': [
          for (final f in [...item.fields, ...extra]) f.toJson(),
        ],
      if (urls.isNotEmpty)
        'urls': [
          for (final u in urls)
            ItemUrl(url: u, match: UrlMatch.domain).toJson(),
        ],
      if (_ms(ii.createdAt) case final int c) 'created_at': c,
      if (_ms(ii.updatedAt) case final int u) 'updated_at': u,
    });
    return item;
  }

  /// Field types whose raw imported text is secret.
  static const Set<String> _sensitiveTypes = {
    'sshKey',
    'totp',
    'hotp',
    'passkey',
  };

  static int? _ms(String? iso) =>
      iso == null ? null : DateTime.tryParse(iso)?.millisecondsSinceEpoch;

  static Object? _convert(String type, String v) {
    switch (type) {
      case 'toggle':
        return const {'1', 'true', 'yes', 'y', 'on'}.contains(v.toLowerCase());
      case 'slider':
        return double.tryParse(v);
      case 'tags':
        return v
            .split(',')
            .map((s) => s.trim())
            .where((s) => s.isNotEmpty)
            .toSet()
            .toList();
      case 'totp':
        try {
          if (v.toLowerCase().startsWith('otpauth://')) {
            return Otp.parseUri(v).totp?.toJson();
          }
          return TotpValue(
            secret: Otp.normalizeSecret(v),
            algorithm: OtpAlgorithm.sha1,
            digits: 6,
            period: 30,
          ).toJson();
        } on Object {
          return null;
        }
      case 'address' ||
          'coordinates' ||
          'hotp' ||
          'passkey' ||
          'sshKey' ||
          'file':
        return null;
      default:
        return v;
    }
  }

  /// Writes a plan into [vaultId] (default: personal vault).
  Future<int> commit(ImportPlan p, {String? vaultId}) async {
    final target = vaultId ?? liso.personalVaultId;
    for (final f in p.folders) {
      await liso.engine.put(target, f);
    }
    for (final i in p.items) {
      await liso.engine.put(target, i);
    }
    return p.items.length;
  }
}
