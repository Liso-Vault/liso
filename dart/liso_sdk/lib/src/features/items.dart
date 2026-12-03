// SPDX-License-Identifier: Apache-2.0
import 'package:liso_contracts/liso_contracts.dart';
import 'package:liso_packs/liso_packs.dart';

import '../core/errors.dart';
import '../core/ids.dart';
import '../liso.dart';

/// Trash retention before [ItemService.purgeTrash] deletes items for good (v1: 30 days).
const Duration trashRetention = Duration(days: 30);

/// An item and the vault it lives in.
class VaultItem {
  const VaultItem(this.vaultId, this.item);
  final String vaultId;
  final ItemRecord item;
}

/// Field types whose values are secrets (password history, health checks).
const Set<String> secretFieldTypes = {
  'password',
  'pin',
  'secretText',
  'mnemonicSeed',
};

/// Default `value` for a new field of [type] (RECORDS.md "Fields"); [_noValue] for layout types.
Object? defaultFieldValue(String type) => switch (type) {
  'tags' => <String>[],
  'toggle' => false,
  'slider' ||
  'address' ||
  'coordinates' ||
  'totp' ||
  'hotp' ||
  'passkey' ||
  'sshKey' ||
  'file' => null,
  _ => '',
};

const Set<String> layoutFieldTypes = {'section', 'divider', 'spacer'};

/// Builds a field from JSON parts (`value` omitted for layout types).
ItemField makeField({
  required String type,
  required String id,
  String? label,
  bool sensitive = false,
  String? section,
  Object? value,
}) => ItemField.fromJson({
  'type': type,
  'id': id,
  'label': ?label,
  'sensitive': sensitive,
  'section': ?section,
  if (!layoutFieldTypes.contains(type))
    'value': value ?? defaultFieldValue(type),
});

/// The `value` member of [f] as JSON (null for layout fields).
Object? fieldValue(ItemField f) => f.toJson()['value'];

/// Returns [f] with a new value (same type, id, label, section).
ItemField withFieldValue(ItemField f, Object? value) {
  final j = f.toJson();
  if (layoutFieldTypes.contains(j['type'])) return f;
  j['value'] = value;
  return ItemField.fromJson(j);
}

/// Returns [item] with JSON members replaced.
ItemRecord patchItem(ItemRecord item, Map<String, Object?> changes) =>
    ItemRecord.fromJson({...item.toJson(), ...changes});

/// Items CRUD on top of the vault engine: pack templates, folders, tags, favorites, protected
/// flag, trash with 30-day purge, and password history.
class ItemService {
  ItemService(this.liso);

  final Liso liso;

  String _vault(String? vaultId) => vaultId ?? liso.personalVaultId;

  // ------------------------------------------------------------------ reads

  /// Items of one vault (or every vault when [vaultId] is null), newest first.
  List<VaultItem> list({
    String? vaultId,
    bool trashed = false,
    String? folderId,
    String? tag,
    bool? favorite,
    String? templateId,
  }) {
    final e = liso.engine;
    final ids = vaultId == null ? e.vaults.map((v) => v.vaultId) : [vaultId];
    final out = <VaultItem>[];
    for (final v in ids) {
      for (final i in e.payloads<ItemRecord>(v)) {
        if ((i.trashedAt != null) != trashed) continue;
        if (folderId != null && i.folderId != folderId) continue;
        if (tag != null && !i.tags.contains(tag)) continue;
        if (favorite != null && i.favorite != favorite) continue;
        if (templateId != null && i.template.templateId != templateId) continue;
        out.add(VaultItem(v, i));
      }
    }
    out.sort((a, b) => b.item.updatedAt.compareTo(a.item.updatedAt));
    return out;
  }

  ItemRecord? get(String vaultId, String itemId) {
    final p = liso.engine.get(vaultId, itemId)?.payload;
    return p is ItemRecord ? p : null;
  }

  /// Finds an item in any vault.
  VaultItem? find(String itemId) {
    for (final v in liso.engine.vaults) {
      final i = get(v.vaultId, itemId);
      if (i != null) return VaultItem(v.vaultId, i);
    }
    return null;
  }

  /// Full-text search over titles, tags, URLs, notes and non-secret field values.
  List<ItemRecord> search(
    String query, {
    String? vaultId,
    bool includeTrashed = false,
  }) => liso.engine.searchItems(
    query,
    vaultId: vaultId,
    includeTrashed: includeTrashed,
  );

  /// Every tag in use, sorted.
  List<String> tags({String? vaultId}) {
    final s = <String>{};
    for (final i in list(vaultId: vaultId)) {
      s.addAll(i.item.tags);
    }
    return s.toList()..sort();
  }

  // ------------------------------------------------------------------ templates

  Template template(String templateId) =>
      liso.packs.template(templateId) ??
      (throw LisoNotFoundException('unknown template $templateId'));

  /// A new, unsaved item with one field per template field (ids = template keys; sections get
  /// random ids and later fields point at them). [values] fills fields by key.
  ItemRecord newItem({
    required String templateId,
    required String title,
    Map<String, Object?> values = const {},
    String? folderId,
    List<String> tags = const [],
    bool favorite = false,
    bool protected = false,
    List<ItemUrl> urls = const [],
    String notes = '',
  }) {
    final t = template(templateId);
    final now = liso.clock.nowMs();
    final fields = <ItemField>[];
    String? section;
    for (final f in t.fields) {
      final id = f.key ?? newUuidV7(clock: liso.clock);
      if (f.type == 'section') {
        section = id;
        fields.add(
          makeField(
            type: 'section',
            id: id,
            label: f.key == null ? f.label : null,
          ),
        );
        continue;
      }
      fields.add(
        makeField(
          type: f.type,
          id: id,
          label: f.key == null ? f.label : null,
          sensitive: f.sensitive,
          section: section,
          value: values.containsKey(f.key)
              ? values[f.key]
              : (f.defaultValue != null && defaultFieldValue(f.type) is String
                    ? f.defaultValue
                    : null),
        ),
      );
    }
    return ItemRecord(
      schema: LisoRecordSchemas.item,
      id: newUuidV7(clock: liso.clock),
      template: ItemTemplateRef(
        packId: t.packId,
        templateId: t.id,
        templateVersion: t.version,
      ),
      title: title,
      fields: fields,
      urls: urls,
      appIds: const [],
      tags: tags,
      folderId: folderId,
      favorite: favorite,
      protected: protected,
      trashedAt: null,
      notes: notes,
      attachments: const [],
      passwordHistory: const [],
      createdAt: now,
      updatedAt: now,
    );
  }

  /// Creates and saves an item from a template.
  Future<ItemRecord> create({
    String? vaultId,
    required String templateId,
    required String title,
    Map<String, Object?> values = const {},
    String? folderId,
    List<String> tags = const [],
    bool favorite = false,
    bool protected = false,
    List<ItemUrl> urls = const [],
    String notes = '',
  }) async {
    final item = newItem(
      templateId: templateId,
      title: title,
      values: values,
      folderId: folderId,
      tags: tags,
      favorite: favorite,
      protected: protected,
      urls: urls,
      notes: notes,
    );
    await liso.engine.put(_vault(vaultId), item);
    return item;
  }

  // ------------------------------------------------------------------ writes

  /// Saves [item] (insert or update). Bumps `updated_at` and records replaced secret values in
  /// `password_history` (newest first, at most 50).
  Future<ItemRecord> save(String vaultId, ItemRecord item) async {
    final old = get(vaultId, item.id);
    final now = liso.clock.nowMs();
    var history = item.passwordHistory;
    if (old != null) {
      final oldById = {for (final f in old.fields) f.id: f};
      final added = <PasswordHistoryEntry>[];
      for (final f in item.fields) {
        final o = oldById[f.id];
        if (o == null || !secretFieldTypes.contains(f.type)) continue;
        final ov = fieldValue(o);
        if (ov is String && ov.isNotEmpty && ov != fieldValue(f)) {
          added.add(
            PasswordHistoryEntry(value: ov, changedAt: now, fieldId: f.id),
          );
        }
      }
      if (added.isNotEmpty) {
        history = [...added, ...history].take(maxPasswordHistory).toList();
      }
    }
    final saved = patchItem(item, {
      'updated_at': now,
      'password_history': [for (final h in history) h.toJson()],
    });
    await liso.engine.put(vaultId, saved);
    return saved;
  }

  /// Sets one field value by field id and saves.
  Future<ItemRecord> setField(
    String vaultId,
    String itemId,
    String fieldId,
    Object? value,
  ) async {
    final i = _require(vaultId, itemId);
    var found = false;
    final fields = [
      for (final f in i.fields)
        if (f.id == fieldId) (found = true, withFieldValue(f, value)).$2 else f,
    ];
    if (!found) throw LisoNotFoundException('no field $fieldId');
    return save(
      vaultId,
      patchItem(i, {
        'fields': [for (final f in fields) f.toJson()],
      }),
    );
  }

  /// Adds a custom field (random id) and saves.
  Future<ItemRecord> addField(
    String vaultId,
    String itemId, {
    required String type,
    required String label,
    Object? value,
    bool? sensitive,
    String? section,
  }) async {
    final i = _require(vaultId, itemId);
    final f = makeField(
      type: type,
      id: newUuidV7(clock: liso.clock),
      label: label,
      sensitive: sensitive ?? kSensitiveFieldTypes.contains(type),
      section: section,
      value: value,
    );
    return save(
      vaultId,
      patchItem(i, {
        'fields': [
          for (final x in [...i.fields, f]) x.toJson(),
        ],
      }),
    );
  }

  ItemRecord _require(String vaultId, String itemId) =>
      get(vaultId, itemId) ?? (throw LisoNotFoundException('no item $itemId'));

  Future<ItemRecord> _patch(
    String vaultId,
    String itemId,
    Map<String, Object?> c,
  ) => save(vaultId, patchItem(_require(vaultId, itemId), c));

  Future<ItemRecord> setFavorite(
    String vaultId,
    String itemId,
    bool favorite,
  ) => _patch(vaultId, itemId, {'favorite': favorite});

  /// Protected items need a fresh re-authentication before they are shown (app policy).
  Future<ItemRecord> setProtected(
    String vaultId,
    String itemId,
    bool protected,
  ) => _patch(vaultId, itemId, {'protected': protected});

  Future<ItemRecord> moveToFolder(
    String vaultId,
    String itemId,
    String? folderId,
  ) => _patch(vaultId, itemId, {'folder_id': folderId});

  Future<ItemRecord> setTags(
    String vaultId,
    String itemId,
    List<String> tags,
  ) => _patch(vaultId, itemId, {'tags': tags.toSet().toList()});

  Future<ItemRecord> trash(String vaultId, String itemId) =>
      _patch(vaultId, itemId, {'trashed_at': liso.clock.nowMs()});

  Future<ItemRecord> restore(String vaultId, String itemId) =>
      _patch(vaultId, itemId, {'trashed_at': null});

  /// Deletes the record for good (a tombstone syncs to other devices).
  Future<void> deletePermanently(String vaultId, String itemId) =>
      liso.engine.delete(vaultId, itemId);

  /// Moves an item to another vault (new record there, tombstone here).
  Future<ItemRecord> moveToVault(
    String fromVaultId,
    String itemId,
    String toVaultId,
  ) async {
    final i = _require(fromVaultId, itemId);
    final moved = patchItem(i, {
      'id': newUuidV7(clock: liso.clock),
      'folder_id': null,
      'updated_at': liso.clock.nowMs(),
    });
    await liso.engine.put(toVaultId, moved);
    await liso.engine.delete(fromVaultId, itemId);
    return moved;
  }

  /// Permanently deletes items trashed longer than [olderThan]. Returns how many.
  Future<int> purgeTrash({
    Duration olderThan = trashRetention,
    String? vaultId,
  }) async {
    final cutoff = liso.clock.nowMs() - olderThan.inMilliseconds;
    var n = 0;
    for (final v in list(vaultId: vaultId, trashed: true)) {
      if ((v.item.trashedAt ?? cutoff + 1) <= cutoff) {
        await deletePermanently(v.vaultId, v.item.id);
        n++;
      }
    }
    return n;
  }

  /// Deletes everything in the trash now.
  Future<int> emptyTrash({String? vaultId}) =>
      purgeTrash(olderThan: Duration.zero, vaultId: vaultId);
}
