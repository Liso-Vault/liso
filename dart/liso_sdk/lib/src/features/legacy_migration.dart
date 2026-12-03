// SPDX-License-Identifier: Apache-2.0
import 'dart:convert';
import 'dart:typed_data';

import 'package:liso_contracts/liso_contracts.dart';
import 'package:liso_legacy_v1/liso_legacy_v1.dart';
import 'package:liso_packs/liso_packs.dart';

import '../core/errors.dart';
import '../core/ids.dart';
import '../liso.dart';
import 'items.dart';
import 'otp.dart';

/// Title of the item that keeps the v1 wallet (PLAN §8.5). The v1 phrase is never reused as a
/// v2 recovery phrase.
const String legacyWalletTitle = 'Liso v1 wallet (legacy)';

const String legacyWalletNotice =
    'This is your Liso 1.x recovery phrase. It is also an Ethereum wallet and was stored with '
    'weak protection in Liso 1.x. Liso 2 does not use it. If this wallet ever held funds, move '
    'them to a new wallet.';

/// Converts a Quill Delta (v1 richText) to Markdown. Unknown attributes are dropped; the
/// original Delta is kept in `legacy.rich_text_delta`.
String quillDeltaToMarkdown(List<Map<String, Object?>> ops) {
  final out = StringBuffer();
  var line = StringBuffer();
  var orderedIndex = 0;

  String inline(String text, Map<String, Object?>? a) {
    if (a == null || text.isEmpty) return text;
    var t = text;
    if (a['code'] == true) t = '`$t`';
    if (a['bold'] == true) t = '**$t**';
    if (a['italic'] == true) t = '_${t}_';
    if (a['strike'] == true) t = '~~$t~~';
    if (a['link'] case final String href) t = '[$t]($href)';
    return t;
  }

  void endLine(Map<String, Object?>? a) {
    final text = line.toString();
    line = StringBuffer();
    final header = a?['header'];
    final list = a?['list'];
    if (list != 'ordered') orderedIndex = 0;
    if (header is int && header >= 1 && header <= 6) {
      out.writeln('${'#' * header} $text');
    } else if (list == 'bullet') {
      out.writeln('- $text');
    } else if (list == 'ordered') {
      orderedIndex++;
      out.writeln('$orderedIndex. $text');
    } else if (list == 'checked' || list == 'unchecked') {
      out.writeln('- [${list == 'checked' ? 'x' : ' '}] $text');
    } else if (a?['blockquote'] == true) {
      out.writeln('> $text');
    } else if (a?['code-block'] != null && a?['code-block'] != false) {
      out.writeln('    $text');
    } else {
      out.writeln(text);
    }
  }

  for (final op in ops) {
    final ins = op['insert'];
    final attrs = op['attributes'] as Map<String, Object?>?;
    if (ins is! String) continue; // embeds (images) are dropped
    final parts = ins.split('\n');
    for (var i = 0; i < parts.length; i++) {
      line.write(inline(parts[i], attrs));
      if (i < parts.length - 1) endLine(attrs);
    }
  }
  if (line.isNotEmpty) out.write(line.toString());
  return out.toString().trimRight();
}

/// Counts shown before an import is committed.
class LegacyMigrationPreview {
  const LegacyMigrationPreview({
    required this.items,
    required this.trashed,
    required this.folders,
    required this.templates,
    required this.unresolvedAttachments,
    required this.unreadableEntries,
    required this.hasSeedItem,
  });

  final int items;
  final int trashed;
  final int folders;
  final int templates;
  final int unresolvedAttachments;
  final int unreadableEntries;
  final bool hasSeedItem;
}

/// The mapped v2 records, ready to write.
class LegacyMigrationPlan {
  LegacyMigrationPlan({
    required this.folders,
    required this.templates,
    required this.items,
    required this.preview,
    required this.warnings,
  });

  final List<FolderRecord> folders;
  final List<TemplateRecord> templates;
  final List<ItemRecord> items;
  final LegacyMigrationPreview preview;
  final List<String> warnings;
}

/// Maps a v1 vault to v2 records exactly per PLAN §8.4.
class LegacyMapper {
  LegacyMapper({required this.packs, required this.newId, required this.now});

  final PackRegistry packs;
  final String Function() newId;
  final int Function() now;

  /// [attachmentFileIds] maps resolved v1 ETags (without quotes) to v2 `file_id`s; the rest are
  /// kept in `legacy.attachment_refs`. [v1Mnemonic] (when the user typed it for a file import)
  /// goes into the legacy wallet item only.
  LegacyMigrationPlan map(
    LegacyVault vault, {
    Map<String, String> attachmentFileIds = const {},
    String? v1Mnemonic,
  }) {
    final warnings = <String>[];
    // Groups: built-in reserved groups become smart views (kept as v1_group_id); custom groups
    // become folders.
    final folderByGroup = <String, String>{};
    final folders = <FolderRecord>[];
    for (final g in vault.groups) {
      if (g.isBuiltin || g.deleted) continue;
      final id = newId();
      folderByGroup[g.id] = id;
      folders.add(
        FolderRecord(
          schema: LisoRecordSchemas.folder,
          id: id,
          nameValue: g.name.isEmpty ? g.id : g.name,
          parentId: null,
          icon: null,
          color: null,
          createdAt: g.metadata?.createdTime.millisecondsSinceEpoch ?? now(),
          updatedAt: g.metadata?.updatedTime.millisecondsSinceEpoch ?? now(),
        ),
      );
    }
    // Categories: built-in → pack template `liso.v1.<category>`; custom → user template.
    final templateRefs = <String, (ItemTemplateRef, Template?)>{};
    final templates = <TemplateRecord>[];
    for (final c in vault.categories) {
      if (c.isBuiltin) continue;
      final recId = newId();
      final def = _userTemplate(recId, c);
      templates.add(
        TemplateRecord(
          schema: LisoRecordSchemas.template,
          id: recId,
          definition: def,
          source: null,
          createdAt: c.metadata?.createdTime.millisecondsSinceEpoch ?? now(),
          updatedAt: c.metadata?.updatedTime.millisecondsSinceEpoch ?? now(),
        ),
      );
      templateRefs[c.id] = (
        ItemTemplateRef(packId: 'user', templateId: def.id, templateVersion: 1),
        null,
      );
    }
    (ItemTemplateRef, Template?) templateFor(String category) {
      final known = templateRefs[category];
      if (known != null) return known;
      final t =
          packs.legacyTemplate(category) ?? packs.legacyTemplate('custom');
      if (t == null) {
        throw LisoStateException(
          'pack template liso.v1.$category is not loaded (load packs/core-vault)',
        );
      }
      if (t.legacyCategory != category) {
        warnings.add('category $category mapped to ${t.id}');
      }
      return (
        ItemTemplateRef(
          packId: t.packId,
          templateId: t.id,
          templateVersion: t.version,
        ),
        t,
      );
    }

    final items = <ItemRecord>[];
    var trashed = 0;
    var unresolved = 0;
    for (final li in vault.items) {
      final item = li.isSeedItem
          ? _walletItem(li, templateFor('cryptoWallet'), v1Mnemonic)
          : _item(
              li,
              templateFor(li.category),
              folderByGroup,
              attachmentFileIds,
            );
      if (item.trashedAt != null) trashed++;
      unresolved += item.legacy?.attachmentRefs?.length ?? 0;
      items.add(item);
    }
    if (vault.seedItem == null && v1Mnemonic != null) {
      items.add(_walletFromMnemonic(templateFor('cryptoWallet'), v1Mnemonic));
    }
    return LegacyMigrationPlan(
      folders: folders,
      templates: templates,
      items: items,
      warnings: warnings,
      preview: LegacyMigrationPreview(
        items: items.length,
        trashed: trashed,
        folders: folders.length,
        templates: templates.length,
        unresolvedAttachments: unresolved,
        unreadableEntries: vault.report.unreadable.length,
        hasSeedItem: vault.seedItem != null || v1Mnemonic != null,
      ),
    );
  }

  TemplateDefinition _userTemplate(String recId, LegacyCategory c) {
    final used = <String>{};
    return TemplateDefinition.fromJson({
      'id': 'user.$recId',
      'version': 1,
      'title': c.name.isEmpty ? c.id : c.name,
      if (c.description.isNotEmpty) 'description': c.description,
      'fields': [
        for (final f in c.fields)
          {
            if (f.type != LegacyFieldType.section &&
                f.type != LegacyFieldType.divider &&
                f.type != LegacyFieldType.spacer)
              'key': _uniqueKey(f.identifier, used),
            'type': f.type == LegacyFieldType.unknown
                ? 'textField'
                : f.type.name,
            if (f.label != null && f.label!.isNotEmpty) 'label': f.label,
            if (f.hint != null && f.hint!.isNotEmpty) 'hint': f.hint,
            if (_isSecretType(f.type)) 'sensitive': true,
            'legacy': {'identifier': f.identifier, 'reserved': f.reserved},
          },
      ],
      'legacy': {'v1Category': c.id},
    });
  }

  static bool _isSecretType(LegacyFieldType t) =>
      t == LegacyFieldType.password ||
      t == LegacyFieldType.pin ||
      t == LegacyFieldType.totp ||
      t == LegacyFieldType.mnemonicSeed;

  static String _uniqueKey(String identifier, Set<String> used) {
    var base = identifier.replaceAll(RegExp(r'[^A-Za-z0-9_.-]'), '_');
    if (base.isEmpty) base = 'field';
    var k = base;
    for (var i = 2; used.contains(k); i++) {
      k = '${base}_$i';
    }
    used.add(k);
    return k;
  }

  ItemRecord _item(
    LegacyItem li,
    (ItemTemplateRef, Template?) tpl,
    Map<String, String> folderByGroup,
    Map<String, String> attachmentFileIds,
  ) {
    final (ref, template) = tpl;
    final byIdentifier = <String, TemplateField>{
      for (final f in template?.fields ?? const <TemplateField>[])
        if (f.legacyIdentifier != null &&
            f.legacyIdentifier!.isNotEmpty &&
            f.key != null)
          f.legacyIdentifier!: f,
    };
    final used = <String>{};
    final fields = <ItemField>[];
    final deltas = <String, String>{};
    final raw = <Map<String, Object?>>[];
    String? section;
    for (final f in li.fields) {
      final tf = byIdentifier[f.identifier];
      if (f.type == LegacyFieldType.unknown) {
        raw.add(f.toV1Json());
        continue;
      }
      final layout =
          f.type == LegacyFieldType.section ||
          f.type == LegacyFieldType.divider ||
          f.type == LegacyFieldType.spacer;
      final id = layout
          ? newId()
          : (tf?.key != null && !used.contains(tf!.key)
                ? (used..add(tf.key!)).lookup(tf.key!)!
                : _uniqueKey(f.identifier, used));
      final type = f.type.name;
      final label = tf != null ? null : _label(f);
      if (f.type == LegacyFieldType.section) {
        section = id;
        fields.add(makeField(type: type, id: id, label: label));
        continue;
      }
      if (layout) {
        fields.add(makeField(type: type, id: id, section: section));
        continue;
      }
      final (value, delta) = _value(f);
      if (delta != null) deltas[id] = delta;
      fields.add(
        makeField(
          type: type,
          id: id,
          label: label,
          sensitive: tf?.sensitive ?? _isSecretType(f.type),
          section: section,
          value: value,
        ),
      );
    }
    final otp = li.otpConfig;
    if (otp != null && otp.secret.trim().isNotEmpty) {
      try {
        fields.add(
          makeField(
            type: 'totp',
            id: _uniqueKey('totp', used),
            label: 'One-time code',
            sensitive: true,
            value: TotpValue(
              secret: Otp.normalizeSecret(otp.secret),
              algorithm: OtpAlgorithm.values.firstWhere(
                (a) => a.wire == otp.algorithm.toLowerCase(),
                orElse: () => OtpAlgorithm.sha1,
              ),
              digits: otp.digits.clamp(6, 10),
              period: otp.interval <= 0 ? 30 : otp.interval,
              issuer: li.title.isEmpty ? null : li.title,
            ).toJson(),
          ),
        );
      } on FormatException {
        // not base32: the secret stays in its text field
      }
    }
    final fileIds = <String>[];
    final refs = <String>[];
    for (final a in li.attachments) {
      final id = attachmentFileIds[a.etag];
      if (id != null) {
        fileIds.add(id);
      } else {
        refs.add(a.rawEtag);
      }
    }
    final created = li.metadata.createdTime.millisecondsSinceEpoch;
    final updated = li.metadata.updatedTime.millisecondsSinceEpoch;
    return ItemRecord(
      schema: LisoRecordSchemas.item,
      id: newId(),
      template: ref,
      title: li.title,
      fields: fields,
      urls: [
        for (final u in li.uris ?? const <String>[])
          if (u.trim().isNotEmpty)
            ItemUrl(url: u.trim(), match: UrlMatch.domain),
      ],
      appIds: li.appIds ?? const [],
      tags: li.tags.toSet().toList(),
      folderId: folderByGroup[li.groupId],
      favorite: li.favorite,
      protected: li.protected,
      // v1 `deleted` (soft-hidden) items come over as trashed so nothing is lost silently.
      trashedAt: (li.trashed || li.deleted) ? updated : null,
      notes: '',
      attachments: fileIds,
      passwordHistory: const [],
      createdAt: created,
      updatedAt: updated,
      legacy: ItemLegacy(
        v1Identifier: li.identifier,
        v1Category: li.category,
        v1GroupId: li.groupId,
        richTextDelta: deltas.isEmpty ? null : deltas,
        attachmentRefs: refs.isEmpty ? null : refs,
        rawFields: raw.isEmpty ? null : raw,
      ),
    );
  }

  static String? _label(LegacyField f) => f.type == LegacyFieldType.section
      ? (f.value is LegacySectionValue
            ? (f.value as LegacySectionValue).title
            : f.label)
      : (f.label?.isNotEmpty ?? false)
      ? f.label
      : null;

  /// v2 value of a v1 field and, for richText, the original Delta JSON.
  static (Object?, String?) _value(LegacyField f) {
    final v = f.value;
    return switch (v) {
      LegacySeedValue(:final phrase) => (phrase, null),
      LegacyTextValue(:final type, :final text)
          when type == LegacyFieldType.totp =>
        (_totpFromSecret(text), null),
      LegacyTextValue(:final text) => (text, null),
      LegacyRichTextValue(:final ops, :final deltaJson) => (
        ops == null ? deltaJson : quillDeltaToMarkdown(ops),
        deltaJson.isEmpty ? null : deltaJson,
      ),
      LegacyAddressValue() => (
        v.isEmpty
            ? null
            : {
                if (v.street1.isNotEmpty) 'street1': v.street1,
                if (v.street2.isNotEmpty) 'street2': v.street2,
                if (v.city.isNotEmpty) 'city': v.city,
                if (v.state.isNotEmpty) 'state': v.state,
                if (v.zip.isNotEmpty) 'zip': v.zip,
                if (v.country.isNotEmpty) 'country': v.country,
              },
        null,
      ),
      LegacyDateValue(:final iso) => (iso ?? '', null),
      LegacyUnstoredValue(:final type) => (
        type == LegacyFieldType.coordinates ? null : '',
        null,
      ),
      LegacyChoicesValue(:final selected) => (selected, null),
      LegacyTagsValue(:final raw) => (
        raw
            .split(',')
            .map((t) => t.trim())
            .where((t) => t.isNotEmpty)
            .toSet()
            .toList(),
        null,
      ),
      LegacyNumberValue(:final raw) => (raw.trim(), null),
      LegacyToggleValue(:final value) => (value ?? false, null),
      LegacySliderValue(:final value) => (value, null),
      LegacyUnknownValue(:final raw) => (raw, null),
      LegacySectionValue() || LegacyLayoutValue() => (null, null),
    };
  }

  static Map<String, Object?>? _totpFromSecret(String text) {
    final t = text.trim();
    if (t.isEmpty) return null;
    try {
      if (t.toLowerCase().startsWith('otpauth://')) {
        final p = Otp.parseUri(t);
        return p.totp?.toJson();
      }
      return TotpValue(
        secret: Otp.normalizeSecret(t),
        algorithm: OtpAlgorithm.sha1,
        digits: 6,
        period: 30,
      ).toJson();
    } on Object {
      return null;
    }
  }

  ItemRecord _walletItem(
    LegacyItem li,
    (ItemTemplateRef, Template?) tpl,
    String? v1Mnemonic,
  ) {
    final base = _item(li, tpl, const {}, const {});
    var fields = base.fields;
    if (v1Mnemonic != null && !fields.any((f) => f.type == 'mnemonicSeed')) {
      fields = [
        makeField(
          type: 'mnemonicSeed',
          id: 'seed',
          sensitive: true,
          value: v1Mnemonic,
        ),
        ...fields,
      ];
    }
    return patchItem(base, {
      'title': legacyWalletTitle,
      'protected': true,
      'trashed_at': null,
      'folder_id': null,
      'notes': legacyWalletNotice,
      'fields': [for (final f in fields) f.toJson()],
    });
  }

  ItemRecord _walletFromMnemonic(
    (ItemTemplateRef, Template?) tpl,
    String phrase,
  ) {
    final t = now();
    return ItemRecord(
      schema: LisoRecordSchemas.item,
      id: newId(),
      template: tpl.$1,
      title: legacyWalletTitle,
      fields: [
        makeField(
          type: 'mnemonicSeed',
          id: 'seed',
          sensitive: true,
          value: phrase,
        ),
      ],
      urls: const [],
      appIds: const [],
      tags: const [],
      folderId: null,
      favorite: false,
      protected: true,
      trashedAt: null,
      notes: legacyWalletNotice,
      attachments: const [],
      passwordHistory: const [],
      createdAt: t,
      updatedAt: t,
      legacy: const ItemLegacy(
        v1Identifier: LegacyBuiltins.seedItemIdentifier,
        v1Category: 'cryptoWallet',
        v1GroupId: 'secrets',
      ),
    );
  }
}

/// Legacy v1 migration (PLAN §8.3 paths 1 and 3): read a v1 vault, preview, then commit the
/// mapped records into a v2 vault. Reading Hive boxes from an installed v1 app goes through
/// `LegacyImporter.importInstalledApp` (dart:io, copies the files first).
class LegacyMigrationService {
  LegacyMigrationService(this.liso);

  final Liso liso;
  static const LegacyImporter importer = LegacyImporter();

  LegacyMapper get _mapper => LegacyMapper(
    packs: liso.packs,
    newId: () => newUuidV7(clock: liso.clock),
    now: liso.clock.nowMs,
  );

  /// Detects what a v1 file is (`.liso`, plaintext JSON, keystore, Cipher Tool text).
  static LegacyFileKind detect(Uint8List bytes) =>
      LegacyImporter.detectFileKind(bytes);

  /// Reads a v1 `.liso` file with the v1 recovery phrase (used only to derive the v1 key).
  LegacyVault readLisoFile(Uint8List bytes, String v1Mnemonic) =>
      importer.importLisoWithMnemonic(bytes, v1Mnemonic);

  /// Reads a v1 plaintext `.json` export.
  LegacyVault readPlainJson(Uint8List bytes) => importer.importPlainJson(bytes);

  /// Maps without writing (for the preview screen).
  LegacyMigrationPlan plan(
    LegacyVault vault, {
    Map<String, String> attachmentFileIds = const {},
    String? v1Mnemonic,
  }) => _mapper.map(
    vault,
    attachmentFileIds: attachmentFileIds,
    v1Mnemonic: v1Mnemonic,
  );

  /// Writes a plan into [vaultId] (default: personal vault). Mapping already succeeded, so the
  /// write only fails on storage errors.
  Future<LegacyMigrationPreview> commit(
    LegacyMigrationPlan plan, {
    String? vaultId,
  }) async {
    final v = vaultId ?? liso.personalVaultId;
    final e = liso.engine;
    for (final t in plan.templates) {
      await e.put(v, t);
    }
    for (final f in plan.folders) {
      await e.put(v, f);
    }
    for (final i in plan.items) {
      await e.put(v, i);
    }
    return plan.preview;
  }

  /// Decrypts a v1 Cipher Tool text with the v1 phrase.
  String decryptV1CipherText(String text, String v1Mnemonic) {
    final keys = LegacyV1Keys.fromMnemonic(v1Mnemonic);
    try {
      return importer.decryptCipherToolText(text, keys.cipherKey);
    } finally {
      keys.dispose();
    }
  }

  /// Debug: JSON of a plan without secret values.
  static String describe(LegacyMigrationPlan p) => jsonEncode({
    'items': p.preview.items,
    'trashed': p.preview.trashed,
    'folders': p.preview.folders,
    'templates': p.preview.templates,
    'unresolved_attachments': p.preview.unresolvedAttachments,
    'unreadable': p.preview.unreadableEntries,
    'warnings': p.warnings,
  });
}
