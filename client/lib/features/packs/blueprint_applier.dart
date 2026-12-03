// SPDX-License-Identifier: AGPL-3.0-only
import 'package:liso_sdk/liso_sdk.dart';

/// Preview summary of a pack blueprint (`dev.liso/blueprints/*.json`).
class BlueprintSummary {
  const BlueprintSummary({
    required this.id,
    required this.title,
    required this.description,
    required this.folderCount,
    required this.itemCount,
  });

  final String id;
  final String title;
  final String description;
  final int folderCount;
  final int itemCount;
}

/// Result of applying a pack blueprint into a vault.
class BlueprintApplyResult {
  const BlueprintApplyResult({
    required this.foldersCreated,
    required this.itemsCreated,
    required this.skippedItems,
  });

  final int foldersCreated;
  final int itemsCreated;
  final int skippedItems;
}

int _countFolders(List<Object?> folders) {
  var total = 0;
  for (final raw in folders) {
    if (raw is! Map<String, Object?>) continue;
    final name = (raw['name'] as String?)?.trim() ?? '';
    if (name.isEmpty) continue;
    total++;
    final children = raw['children'];
    if (children is List<Object?>) {
      total += _countFolders(children);
    }
  }
  return total;
}

/// Summarizes a blueprint document's metadata and folder/item counts before applying.
BlueprintSummary summarizeBlueprint(Map<String, Object?> bp) {
  final folders = bp['folders'] is List<Object?>
      ? bp['folders']! as List<Object?>
      : const <Object?>[];
  final items = bp['items'] is List<Object?>
      ? bp['items']! as List<Object?>
      : const <Object?>[];
  return BlueprintSummary(
    id: (bp['id'] as String?) ?? 'blueprint',
    title: (bp['title'] as String?) ?? 'Blueprint',
    description: (bp['description'] as String?) ?? '',
    folderCount: _countFolders(folders),
    itemCount: items.whereType<Map<String, Object?>>().length,
  );
}

/// Applies a pack blueprint into [vaultId] (defaulting to the Travel-Mode-safe default vault).
/// Existing folders with the same parent & name are reused idempotently; unknown templates are
/// skipped cleanly without failing the rest of the blueprint.
Future<BlueprintApplyResult> applyPackBlueprint(
  Liso liso,
  Map<String, Object?> bp, {
  String? vaultId,
}) async {
  final vid =
      vaultId ??
      (liso.travelMode.isEnabled &&
              !liso.travelMode.isVaultSafe(liso.personalVaultId)
          ? (liso.travelMode.visibleVaultIds().firstOrNull ??
                liso.personalVaultId)
          : liso.personalVaultId);

  final existingFolders = liso.folders.list(vid);
  final folderIdByParentAndName = <(String?, String), String>{
    for (final f in existingFolders)
      (f.parentId, f.nameValue.toLowerCase()): f.id,
  };
  final folderIdByPath = <String, String>{};
  var foldersCreated = 0;

  Future<String> ensureFolder(String name, String? parentId, String path) async {
    final key = (parentId, name.toLowerCase());
    final existing = folderIdByParentAndName[key];
    if (existing != null) {
      folderIdByPath[path.toLowerCase()] = existing;
      return existing;
    }
    final created = await liso.folders.create(vid, name, parentId: parentId);
    folderIdByParentAndName[key] = created.id;
    folderIdByPath[path.toLowerCase()] = created.id;
    foldersCreated++;
    return created.id;
  }

  Future<void> walkFolders(
    List<Object?> list,
    String? parentId,
    String prefix,
  ) async {
    for (final raw in list) {
      if (raw is! Map<String, Object?>) continue;
      final name = (raw['name'] as String?)?.trim() ?? '';
      if (name.isEmpty) continue;
      final path = prefix.isEmpty ? name : '$prefix/$name';
      final id = await ensureFolder(name, parentId, path);
      final children = raw['children'];
      if (children is List<Object?>) {
        await walkFolders(children, id, path);
      }
    }
  }

  if (bp['folders'] case final List<Object?> folders) {
    await walkFolders(folders, null, '');
  }

  var itemsCreated = 0;
  var skippedItems = 0;
  if (bp['items'] case final List<Object?> items) {
    for (final raw in items) {
      if (raw is! Map<String, Object?>) continue;
      final title = (raw['title'] as String?)?.trim() ?? '';
      final templateId = (raw['template'] as String?)?.trim() ?? '';
      if (title.isEmpty || templateId.isEmpty) {
        skippedItems++;
        continue;
      }
      if (liso.packs.template(templateId) == null) {
        skippedItems++;
        continue;
      }
      final folderPath = (raw['folder'] as String?)?.trim();
      final folderId = (folderPath != null && folderPath.isNotEmpty)
          ? folderIdByPath[folderPath.toLowerCase()]
          : null;
      final tags = [
        if (raw['tags'] case final List<Object?> tl)
          for (final tag in tl)
            if (tag is String && tag.trim().isNotEmpty) tag.trim(),
      ];
      final checklist = [
        if (raw['checklist'] case final List<Object?> cl)
          for (final step in cl)
            if (step is String && step.trim().isNotEmpty) '- [ ] ${step.trim()}',
      ];
      await liso.items.create(
        vaultId: vid,
        templateId: templateId,
        title: title,
        folderId: folderId,
        tags: tags,
        notes: checklist.join('\n'),
      );
      itemsCreated++;
    }
  }

  return BlueprintApplyResult(
    foldersCreated: foldersCreated,
    itemsCreated: itemsCreated,
    skippedItems: skippedItems,
  );
}
