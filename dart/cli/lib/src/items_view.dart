// SPDX-License-Identifier: Apache-2.0
import 'package:liso_contracts/liso_contracts.dart';
import 'package:liso_sdk/liso_sdk.dart';

import 'output.dart';

/// Items the CLI may show: like [ItemService.list], minus vaults hidden by Travel Mode (the
/// setting syncs to this device, and hidden vaults must stay hidden here too).
List<VaultItem> cliItems(Liso l, {String? vaultId, bool trashed = false}) {
  final all = l.items.list(vaultId: vaultId, trashed: trashed);
  if (!l.travelMode.isEnabled) return all;
  return [
    for (final vi in all)
      if (l.travelMode.isVaultSafe(vi.vaultId)) vi,
  ];
}

/// Label of [f]: its own label, else the template field's label, else its id.
String fieldLabel(Liso l, ItemRecord item, ItemField f) {
  if (f.label != null && f.label!.isNotEmpty) return f.label!;
  final t = l.packs.template(item.template.templateId);
  if (t != null) {
    for (final tf in t.fields) {
      if (tf.key == f.id && tf.label != null) return tf.label!;
    }
  }
  return f.id;
}

/// Template key of [f] when it came from the template (field id == template key).
String? fieldKey(Liso l, ItemRecord item, ItemField f) {
  final t = l.packs.template(item.template.templateId);
  if (t == null) return null;
  for (final tf in t.fields) {
    if (tf.key == f.id) return tf.key;
  }
  return null;
}

String? folderName(Liso l, String vaultId, String? folderId) =>
    folderId == null ? null : l.folders.get(vaultId, folderId)?.nameValue;

String vaultLabel(Liso l, String vaultId) => l.sharing.vaultName(vaultId) ?? vaultId;

/// Non-secret summary of an item (what `list items` and MCP `list_items` show).
Map<String, Object?> itemSummary(Liso l, VaultItem vi) {
  final i = vi.item;
  return {
    'id': i.id,
    'title': i.title,
    'vault_id': vi.vaultId,
    'vault': vaultLabel(l, vi.vaultId),
    'folder_id': i.folderId,
    'folder': folderName(l, vi.vaultId, i.folderId),
    'tags': i.tags,
    'template': i.template.templateId,
    'favorite': i.favorite,
    'trashed': i.trashedAt != null,
    'updated_at': i.updatedAt,
  };
}

/// Full item including secret values (`liso get item`, the user's own terminal).
Map<String, Object?> itemFull(Liso l, VaultItem vi) {
  final i = vi.item;
  return {
    ...itemSummary(l, vi),
    'fields': [
      for (final f in i.fields)
        if (!layoutFieldTypes.contains(f.type))
          {
            'id': f.id,
            'key': fieldKey(l, i, f),
            'label': fieldLabel(l, i, f),
            'type': f.type,
            'sensitive': f.sensitive,
            'value': fieldValue(f),
          },
    ],
    'urls': [for (final u in i.urls) u.url],
    'notes': i.notes,
    'attachments': i.attachments,
    'protected': i.protected,
    'created_at': i.createdAt,
  };
}

/// Finds a field by id, template key or label (case-insensitive).
ItemField? findField(Liso l, ItemRecord item, String name) {
  final n = name.trim().toLowerCase();
  for (final f in item.fields) {
    if (f.id.toLowerCase() == n) return f;
  }
  for (final f in item.fields) {
    if (layoutFieldTypes.contains(f.type)) continue;
    if (fieldLabel(l, item, f).toLowerCase() == n) return f;
  }
  return null;
}

String? _str(Object? v) => v is String && v.isNotEmpty ? v : null;

/// The main secret: a `password` field, else `secretText`, `pin`, then `mnemonicSeed`.
String? itemPassword(ItemRecord i) {
  for (final type in const ['password', 'secretText', 'pin', 'mnemonicSeed']) {
    for (final f in i.fields) {
      if (f.type == type) {
        final v = _str(fieldValue(f));
        if (v != null) return v;
      }
    }
  }
  return null;
}

String? itemUsername(Liso l, ItemRecord i) {
  final t = l.packs.template(i.template.templateId);
  final autofillUser = {
    if (t != null)
      for (final tf in t.fields)
        if (tf.autofill == 'username' && tf.key != null) tf.key!,
  };
  for (final f in i.fields) {
    if (autofillUser.contains(f.id) || f.id == 'username') {
      final v = _str(fieldValue(f));
      if (v != null) return v;
    }
  }
  for (final f in i.fields) {
    if (f.type == 'email') {
      final v = _str(fieldValue(f));
      if (v != null) return v;
    }
  }
  return null;
}

String? itemUri(ItemRecord i) {
  if (i.urls.isNotEmpty) return i.urls.first.url;
  for (final f in i.fields) {
    if (f.type == 'url') {
      final v = _str(fieldValue(f));
      if (v != null) return v;
    }
  }
  return null;
}

String? itemNotes(ItemRecord i) {
  final parts = [
    if (i.notes.isNotEmpty) i.notes,
    for (final f in i.fields)
      if ((f.type == 'textArea' || f.type == 'richText') && (f.id == 'note' || f.id == 'notes'))
        ?_str(fieldValue(f)),
  ];
  return parts.isEmpty ? null : parts.join('\n');
}

/// The first TOTP field's value, or null.
TotpValue? itemTotp(ItemRecord i) {
  for (final f in i.fields) {
    if (f.type == 'totp') {
      final v = fieldValue(f);
      if (v is Map<String, Object?>) return TotpValue.fromJson(v);
    }
  }
  return null;
}

/// Current code and seconds left for a TOTP field value.
({String code, int remaining}) totpNow(TotpValue v) =>
    (code: Otp.totp(v), remaining: Otp.secondsRemaining(v));

/// Resolves `<id|search>` among [candidates]: exact id, then exact title (case-insensitive),
/// then a unique search hit. Throws not found / ambiguous with the candidates' ids and titles.
VaultItem resolveItem(Liso l, String query, Iterable<VaultItem> candidates) {
  final all = candidates.toList();
  for (final vi in all) {
    if (vi.item.id == query) return vi;
  }
  final q = query.trim().toLowerCase();
  final byTitle = [for (final vi in all) if (vi.item.title.toLowerCase() == q) vi];
  if (byTitle.length == 1) return byTitle.single;
  final hits = byTitle.isNotEmpty ? byTitle : searchItems(l, query, all);
  if (hits.isEmpty) throw CliException(ExitCodes.notFound, 'no item matches "$query"');
  if (hits.length > 1) {
    throw CliException(
      ExitCodes.ambiguous,
      '${hits.length} items match "$query"; use an id',
      details: [
        for (final h in hits.take(20)) {'id': h.item.id, 'title': h.item.title},
      ],
    );
  }
  return hits.single;
}

/// Search over titles, tags, URLs, notes and non-sensitive values, limited to [candidates].
List<VaultItem> searchItems(Liso l, String query, Iterable<VaultItem> candidates) {
  final q = query.trim().toLowerCase();
  if (q.isEmpty) return candidates.toList();
  bool matches(ItemRecord i) {
    if (i.title.toLowerCase().contains(q)) return true;
    if (i.notes.toLowerCase().contains(q)) return true;
    if (i.tags.any((t) => t.toLowerCase().contains(q))) return true;
    if (i.urls.any((u) => u.url.toLowerCase().contains(q))) return true;
    for (final f in i.fields) {
      if (f.sensitive || secretFieldTypes.contains(f.type)) continue;
      final v = fieldValue(f);
      if (v is String && v.toLowerCase().contains(q)) return true;
    }
    return false;
  }

  return [for (final vi in candidates) if (matches(vi.item)) vi];
}

/// Resolves a folder by id or name in [vaultId].
FolderRecord? resolveFolder(Liso l, String vaultId, String idOrName) {
  final n = idOrName.toLowerCase();
  for (final f in l.folders.list(vaultId)) {
    if (f.id == idOrName) return f;
  }
  for (final f in l.folders.list(vaultId)) {
    if (f.nameValue.toLowerCase() == n) return f;
  }
  return null;
}

/// Resolves a vault by id or name.
String resolveVault(Liso l, String idOrName) {
  final n = idOrName.toLowerCase();
  for (final v in l.engine.vaults) {
    if (v.vaultId == idOrName) return v.vaultId;
  }
  for (final v in l.engine.vaults) {
    if ((l.sharing.vaultName(v.vaultId) ?? '').toLowerCase() == n) return v.vaultId;
  }
  throw CliException(ExitCodes.notFound, 'no vault "$idOrName"');
}
