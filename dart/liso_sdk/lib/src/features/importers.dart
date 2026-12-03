// SPDX-License-Identifier: Apache-2.0
import 'package:liso_contracts/liso_contracts.dart';
import 'package:liso_packs/liso_packs.dart';

import '../core/errors.dart';
import '../core/ids.dart';
import '../liso.dart';
import 'items.dart';
import 'otp.dart';

/// Mapped import, ready to commit.
class ImportPlan {
  ImportPlan({
    required this.folders,
    required this.items,
    required this.skipped,
    required this.warnings,
  });
  final List<FolderRecord> folders;
  final List<ItemRecord> items;
  final int skipped;
  final List<String> warnings;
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

  /// Runs importer [importerId] and maps the result (nothing is written).
  ImportPlan plan(String importerId, String text, {String? vaultId}) {
    final ImportResult r;
    try {
      r = liso.packs.runImporter(importerId, text);
    } on ImportFormatException catch (e) {
      throw LisoSdkException('import failed: ${e.message}');
    }
    final target = vaultId ?? liso.personalVaultId;
    final existing = {
      for (final f in liso.folders.list(target))
        f.nameValue.toLowerCase(): f.id,
    };
    final newFolders = <String, FolderRecord>{};
    final items = <ItemRecord>[];
    final warnings = [...r.warnings];
    for (final ii in r.items) {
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
      skipped: r.skipped,
      warnings: warnings,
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
    final types = {for (final f in t.fields) f.key: f.type};
    final values = <String, Object?>{
      for (final e in ii.fields.entries)
        if (types.containsKey(e.key)) e.key: _convert(types[e.key]!, e.value),
    };
    var item = liso.items.newItem(
      templateId: ii.templateId,
      title: ii.title.isEmpty ? t.title : ii.title,
      values: values,
      folderId: folderId,
      tags: ii.tags.toSet().toList(),
      favorite: ii.favorite,
    );
    final extra = [
      for (final (name, value) in ii.customFields)
        makeField(
          type: 'textField',
          id: newUuidV7(clock: liso.clock),
          label: name,
          value: value,
        ),
    ];
    final url = [
      for (final f in t.fields)
        if (f.type == 'url' && ii.fields[f.key]?.isNotEmpty == true)
          ii.fields[f.key]!,
    ];
    item = patchItem(item, {
      if (extra.isNotEmpty)
        'fields': [
          for (final f in [...item.fields, ...extra]) f.toJson(),
        ],
      if (url.isNotEmpty)
        'urls': [ItemUrl(url: url.first, match: UrlMatch.domain).toJson()],
      if (_ms(ii.createdAt) case final int c) 'created_at': c,
      if (_ms(ii.updatedAt) case final int u) 'updated_at': u,
    });
    return item;
  }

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
