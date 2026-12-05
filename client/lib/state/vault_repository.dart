// SPDX-License-Identifier: AGPL-3.0-only
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:liso_contracts/liso_contracts.dart';
import 'package:liso_crypto/liso_crypto.dart' as cr;
import 'package:liso_packs/liso_packs.dart';
import 'package:liso_sdk/liso_sdk.dart';

import 'providers.dart';

/// Pack id used for templates the user builds (stored as `template` records in a vault).
const String userTemplatePackId = 'user';

/// What the vault list shows.
class ItemFilter {
  const ItemFilter({
    this.vaultId,
    this.folderId,
    this.tag,
    this.favorites = false,
    this.trashed = false,
    this.query = '',
    this.templateId,
  });

  final String? vaultId;
  final String? folderId;
  final String? tag;
  final bool favorites;
  final bool trashed;
  final String query;
  final String? templateId;

  ItemFilter copyWith({
    String? vaultId,
    bool clearVault = false,
    String? folderId,
    bool clearFolder = false,
    String? tag,
    bool clearTag = false,
    bool? favorites,
    bool? trashed,
    String? query,
    String? templateId,
    bool clearTemplate = false,
  }) => ItemFilter(
    vaultId: clearVault ? null : vaultId ?? this.vaultId,
    folderId: clearFolder ? null : folderId ?? this.folderId,
    tag: clearTag ? null : tag ?? this.tag,
    favorites: favorites ?? this.favorites,
    trashed: trashed ?? this.trashed,
    query: query ?? this.query,
    templateId: clearTemplate ? null : templateId ?? this.templateId,
  );

  @override
  bool operator ==(Object other) =>
      other is ItemFilter &&
      other.vaultId == vaultId &&
      other.folderId == folderId &&
      other.tag == tag &&
      other.favorites == favorites &&
      other.trashed == trashed &&
      other.query == query &&
      other.templateId == templateId;

  @override
  int get hashCode => Object.hash(
    vaultId,
    folderId,
    tag,
    favorites,
    trashed,
    query,
    templateId,
  );
}

/// One OTP field of an item, for the 2FA tab.
class OtpEntry {
  const OtpEntry({
    required this.vaultId,
    required this.item,
    required this.fieldId,
    this.totp,
    this.hotp,
  });

  final String vaultId;
  final ItemRecord item;
  final String fieldId;
  final TotpValue? totp;
  final HotpValue? hotp;
}

/// The vault operations the UI uses, on top of the SDK services. Everything reads the
/// in-RAM index of the unlocked engine; nothing here touches plaintext on disk.
class VaultRepository {
  VaultRepository(this.liso);

  final Liso liso;

  bool get ready => liso.isUnlocked;

  // ------------------------------------------------------------------ vaults

  /// Vaults with their display names. Hides vaults not marked safe for travel when Travel Mode
  /// is enabled, unless [includeHiddenInTravel] is true (used by the Travel Mode settings picker).
  List<(StoredVault, String)> vaults({bool includeHiddenInTravel = false}) {
    if (!ready) return const [];
    final allowed = (!includeHiddenInTravel && liso.travelMode.isEnabled)
        ? liso.travelMode.safeVaultIds
        : null;
    final out = [
      for (final (v, name) in liso.sharing.vaults())
        if (allowed == null || allowed.contains(v.vaultId)) (v, name ?? ''),
    ];
    out.sort((a, b) {
      if (a.$1.vaultId == liso.personalVaultId) return -1;
      if (b.$1.vaultId == liso.personalVaultId) return 1;
      return a.$2.toLowerCase().compareTo(b.$2.toLowerCase());
    });
    return out;
  }

  String vaultName(String vaultId) => liso.sharing.vaultName(vaultId) ?? '';

  bool canWrite(String vaultId) {
    final v = liso.engine.vaultOrNull(vaultId);
    return v != null && v.role != VaultRole.viewer.wire;
  }

  /// Creates another vault. With a server it is a vault only this account belongs to (members
  /// can be invited later); in local-only mode it is a local vault keyed by the AMK.
  Future<String> createVault(String name) async {
    if (!liso.isLocalOnly) return liso.sharing.createSharedVault(name);
    // SDK gap: no public API for extra local-only vaults. Same construction as the SDK's
    // personal vault (wire_formats.dart convention 5: AMK-wrapped vault key, kid "amk").
    final vaultId = newUuidV7(clock: liso.clock);
    final vk = cr.generateKey();
    final String entry;
    try {
      entry = cr.toBase64Url(
        cr.wrapKey(
          wrappingKey: liso.keys.amk,
          key: vk,
          kid: 'amk',
          slotType: cr.slotVaultKey,
          scopeId: cr.uuidToBytes(vaultId),
        ),
      );
    } finally {
      cr.wipe(vk);
    }
    await liso.engine.upsertVault(
      StoredVault(
        vaultId: vaultId,
        kind: VaultKind.personal.wire,
        role: VaultRole.owner.wire,
        ownerAccountId: liso.accountId,
        currentEpoch: 1,
        sealedKeys: {'1': entry},
        createdAt: liso.clock.nowMs(),
        localOnly: true,
      ),
    );
    await renameVault(vaultId, name);
    return vaultId;
  }

  Future<void> renameVault(String vaultId, String name) => liso.engine.put(
    vaultId,
    VaultMetaRecord(
      schema: LisoRecordSchemas.vaultMeta,
      nameValue: name,
      icon: null,
      color: null,
      description: '',
      updatedAt: liso.clock.nowMs(),
    ),
  );

  /// Deletes a vault this account owns (not the personal vault).
  Future<void> deleteVault(String vaultId) async {
    if (vaultId == liso.personalVaultId) {
      throw const LisoStateException('the personal vault cannot be deleted');
    }
    final v = liso.engine.vault(vaultId);
    if (v.localOnly) {
      await liso.engine.removeVault(vaultId);
    } else {
      await liso.sharing.deleteVault(vaultId);
    }
  }

  // ------------------------------------------------------------------ items

  List<VaultItem> items(ItemFilter f) {
    if (!ready) return const [];
    final allowedVaults = liso.travelMode.isEnabled
        ? liso.travelMode.safeVaultIds
        : null;
    if (allowedVaults != null &&
        f.vaultId != null &&
        !allowedVaults.contains(f.vaultId)) {
      return const [];
    }
    var list = liso.items.list(
      vaultId: f.vaultId,
      trashed: f.trashed,
      folderId: f.folderId,
      tag: f.tag,
      favorite: f.favorites ? true : null,
      templateId: f.templateId,
    );
    if (allowedVaults != null) {
      list = [
        for (final vi in list)
          if (allowedVaults.contains(vi.vaultId)) vi,
      ];
    }
    final q = f.query.trim();
    if (q.isNotEmpty) {
      final hits = {
        for (final i in liso.items.search(
          q,
          vaultId: f.vaultId,
          includeTrashed: f.trashed,
        ))
          i.id,
      };
      list = list.where((v) => hits.contains(v.item.id)).toList();
    }
    return list;
  }

  VaultItem? find(String vaultId, String itemId) {
    if (!ready) return null;
    if (liso.travelMode.isEnabled && !liso.travelMode.isVaultSafe(vaultId)) {
      return null;
    }
    final i = liso.items.get(vaultId, itemId);
    return i == null ? null : VaultItem(vaultId, i);
  }

  List<String> tags({String? vaultId}) {
    if (!ready) return const [];
    if (!liso.travelMode.isEnabled) return liso.items.tags(vaultId: vaultId);
    final set = <String>{};
    for (final vi in items(ItemFilter(vaultId: vaultId))) {
      set.addAll(vi.item.tags);
    }
    return set.toList()..sort();
  }

  List<FolderRecord> folders(String vaultId) {
    if (!ready) return const [];
    if (liso.travelMode.isEnabled && !liso.travelMode.isVaultSafe(vaultId)) {
      return const [];
    }
    return liso.folders.list(vaultId);
  }

  Future<ItemRecord> save(String vaultId, ItemRecord item) =>
      liso.items.save(vaultId, item);

  Future<void> trash(String vaultId, String itemId) =>
      liso.items.trash(vaultId, itemId);

  Future<void> restore(String vaultId, String itemId) =>
      liso.items.restore(vaultId, itemId);

  Future<void> deletePermanently(String vaultId, String itemId) =>
      liso.items.deletePermanently(vaultId, itemId);

  Future<int> emptyTrash() async {
    if (!ready) return 0;
    if (!liso.travelMode.isEnabled) return liso.items.emptyTrash();
    // Under Travel Mode, never destroy trashed items inside hidden vaults.
    final visibleTrashed = [
      for (final vi in items(const ItemFilter(trashed: true)))
        if (canWrite(vi.vaultId)) vi,
    ];
    for (final vi in visibleTrashed) {
      await liso.items.deletePermanently(vi.vaultId, vi.item.id);
    }
    return visibleTrashed.length;
  }

  /// Default target vault for new items/folders/imports, respecting Travel Mode.
  String defaultVaultId() {
    if (!ready) return liso.personalVaultId;
    if (!liso.travelMode.isEnabled ||
        liso.travelMode.isVaultSafe(liso.personalVaultId)) {
      return liso.personalVaultId;
    }
    // Prefer a vault this account can write to: the first safe vault by name may be one it
    // only views, and every new item or import there would fail.
    final visible = vaults();
    for (final (v, _) in visible) {
      if (canWrite(v.vaultId)) return v.vaultId;
    }
    return visible.isNotEmpty ? visible.first.$1.vaultId : liso.personalVaultId;
  }

  Future<void> setFavorite(String vaultId, String itemId, bool v) =>
      liso.items.setFavorite(vaultId, itemId, v);

  Future<void> setProtected(String vaultId, String itemId, bool v) =>
      liso.items.setProtected(vaultId, itemId, v);

  /// Every TOTP/HOTP field that has a secret.
  List<OtpEntry> otpEntries() {
    final out = <OtpEntry>[];
    for (final vi in items(const ItemFilter())) {
      for (final f in vi.item.fields) {
        if (f case ItemFieldTotp(:final value?)) {
          out.add(
            OtpEntry(
              vaultId: vi.vaultId,
              item: vi.item,
              fieldId: f.id,
              totp: value,
            ),
          );
        } else if (f case ItemFieldHotp(:final value?)) {
          out.add(
            OtpEntry(
              vaultId: vi.vaultId,
              item: vi.item,
              fieldId: f.id,
              hotp: value,
            ),
          );
        }
      }
    }
    out.sort(
      (a, b) =>
          a.item.title.toLowerCase().compareTo(b.item.title.toLowerCase()),
    );
    return out;
  }

  /// Shows the next HOTP code: advances and saves the counter.
  Future<String> nextHotp(OtpEntry e) async {
    // Use the stored counter, not the entry snapshot: a second tap before the list rebuilds
    // would otherwise show the same code again and write the same counter.
    final stored = liso.items
        .get(e.vaultId, e.item.id)
        ?.fields
        .whereType<ItemFieldHotp>()
        .where((f) => f.id == e.fieldId)
        .firstOrNull
        ?.value;
    final v = stored ?? e.hotp!;
    final code = Otp.hotp(v);
    await liso.items.setField(
      e.vaultId,
      e.item.id,
      e.fieldId,
      Otp.nextHotp(v).toJson(),
    );
    return code;
  }

  // ------------------------------------------------------------------ templates

  /// User templates (`template` records) across visible vaults (respects Travel Mode).
  List<(String, TemplateRecord)> customTemplates() {
    if (!ready) return const [];
    final allowed = liso.travelMode.isEnabled
        ? liso.travelMode.safeVaultIds
        : null;
    return [
      for (final v in liso.engine.vaults)
        if (allowed == null || allowed.contains(v.vaultId))
          for (final t in liso.engine.payloads<TemplateRecord>(v.vaultId))
            (v.vaultId, t),
    ];
  }

  Template? template(String templateId) {
    final p = liso.packs.template(templateId);
    if (p != null) return p;
    for (final (_, r) in customTemplates()) {
      if (r.definition.id == templateId) {
        return Template.fromJson(
          r.definition.toJson(),
          packId: userTemplatePackId,
        );
      }
    }
    return null;
  }

  Template? templateFor(ItemRecord i) => template(i.template.templateId);

  /// Templates offered for new items: pack templates (minus schema-only and v1 compatibility
  /// templates, which exist for migrated items) and user templates.
  List<Template> creatableTemplates() => [
    for (final t in liso.packs.templates)
      if (!t.schemaOnly && t.legacyCategory == null) t,
    for (final (_, r) in customTemplates())
      Template.fromJson(r.definition.toJson(), packId: userTemplatePackId),
  ];

  /// Saves a user template built in the template builder.
  Future<TemplateRecord> saveCustomTemplate({
    String? vaultId,
    String? recordId,
    required String title,
    required String icon,
    required List<Map<String, Object?>> fields,
    int version = 1,
  }) async {
    final now = liso.clock.nowMs();
    final id = recordId ?? newUuidV7(clock: liso.clock);
    final r = TemplateRecord.fromJson({
      'type': 'template',
      'schema': LisoRecordSchemas.template,
      'id': id,
      'definition': {
        'id': 'user.$id',
        'version': version,
        'title': title,
        'icon': icon,
        'category': 'custom',
        'fields': fields,
      },
      'created_at': now,
      'updated_at': now,
    });
    await liso.engine.put(vaultId ?? liso.personalVaultId, r);
    return r;
  }

  Future<void> deleteCustomTemplate(String vaultId, String recordId) =>
      liso.engine.delete(vaultId, recordId);

  /// A new, unsaved item. Pack templates go through the SDK; user templates are built the same
  /// way here (the SDK's `ItemService.newItem` only knows pack templates).
  ItemRecord newItem(String templateId, {String title = ''}) {
    if (liso.packs.template(templateId) != null) {
      return liso.items.newItem(templateId: templateId, title: title);
    }
    final t =
        template(templateId) ??
        (throw LisoNotFoundException('no template $templateId'));
    final now = liso.clock.nowMs();
    final fields = <ItemField>[];
    String? section;
    for (final f in t.fields) {
      final id = f.key ?? newUuidV7(clock: liso.clock);
      if (f.type == 'section') {
        section = id;
        fields.add(makeField(type: 'section', id: id, label: f.label));
        continue;
      }
      fields.add(
        makeField(
          type: f.type,
          id: id,
          label: f.label,
          sensitive: f.sensitive,
          section: section,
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
      urls: const [],
      appIds: const [],
      tags: const [],
      folderId: null,
      favorite: false,
      protected: false,
      trashedAt: null,
      notes: '',
      attachments: const [],
      passwordHistory: const [],
      createdAt: now,
      updatedAt: now,
    );
  }
}

/// The repository for the open engine; lists that use it also watch [vaultRevisionProvider].
final vaultRepositoryProvider = Provider<VaultRepository?>((ref) {
  final liso = ref.watch(lisoOrNullProvider);
  ref.watch(lisoStateProvider);
  return liso == null ? null : VaultRepository(liso);
});

/// Auto-disposed: each search query is its own family member, and decrypted lists must not
/// outlive the screens that show them (or the session: SecurityLayer invalidates on lock).
final itemsProvider = Provider.autoDispose.family<List<VaultItem>, ItemFilter>((
  ref,
  filter,
) {
  ref.watch(vaultRevisionProvider);
  return ref.watch(vaultRepositoryProvider)?.items(filter) ?? const [];
});

final itemProvider = Provider.autoDispose.family<VaultItem?, (String, String)>((
  ref,
  id,
) {
  ref.watch(vaultRevisionProvider);
  return ref.watch(vaultRepositoryProvider)?.find(id.$1, id.$2);
});

final vaultsProvider = Provider<List<(StoredVault, String)>>((ref) {
  ref.watch(vaultRevisionProvider);
  return ref.watch(vaultRepositoryProvider)?.vaults() ?? const [];
});

/// All vaults regardless of Travel Mode (for configuring Travel-Safe Vaults).
final allVaultsProvider = Provider<List<(StoredVault, String)>>((ref) {
  ref.watch(vaultRevisionProvider);
  return ref
          .watch(vaultRepositoryProvider)
          ?.vaults(includeHiddenInTravel: true) ??
      const [];
});

final otpEntriesProvider = Provider.autoDispose<List<OtpEntry>>((ref) {
  ref.watch(vaultRevisionProvider);
  return ref.watch(vaultRepositoryProvider)?.otpEntries() ?? const [];
});

final tagsProvider = Provider.autoDispose<List<String>>((ref) {
  ref.watch(vaultRevisionProvider);
  return ref.watch(vaultRepositoryProvider)?.tags() ?? const [];
});

final foldersProvider = Provider.autoDispose.family<List<FolderRecord>, String>(
  (ref, vaultId) {
    ref.watch(vaultRevisionProvider);
    return ref.watch(vaultRepositoryProvider)?.folders(vaultId) ?? const [];
  },
);
