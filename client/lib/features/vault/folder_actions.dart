// SPDX-License-Identifier: AGPL-3.0-only
// Folders are shared by items and files in a vault: one tree per vault (`parent_id`).
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:liso_contracts/liso_contracts.dart';
import 'package:material_ui/material_ui.dart';
import 'package:material_symbols_icons/symbols.dart';

import '../../l10n/l10n.dart';
import '../../state/providers.dart';
import '../../state/vault_repository.dart';
import '../../ui/adaptive_sheet.dart';
import '../../ui/dialogs.dart';
import '../../ui/snack.dart';

/// A folder with its place in the tree.
class FolderNode {
  const FolderNode(this.vaultId, this.folder, this.depth);
  final String vaultId;
  final FolderRecord folder;
  final int depth;
  String get id => folder.id;
  String get name => folder.nameValue;
}

/// Every folder of every vault, depth-first and sorted by name within a parent.
final folderTreeProvider = Provider<List<FolderNode>>((ref) {
  final out = <FolderNode>[];
  for (final (v, _) in ref.watch(vaultsProvider)) {
    final all = ref.watch(foldersProvider(v.vaultId));
    final ids = {for (final f in all) f.id};
    final byParent = <String?, List<FolderRecord>>{};
    for (final f in all) {
      // A parent missing locally (not synced yet) shows the folder at the top level.
      final parent = ids.contains(f.parentId) ? f.parentId : null;
      (byParent[parent] ??= []).add(f);
    }
    void walk(String? parent, int depth) {
      final kids = [...?byParent[parent]]
        ..sort(
          (a, b) =>
              a.nameValue.toLowerCase().compareTo(b.nameValue.toLowerCase()),
        );
      for (final f in kids) {
        out.add(FolderNode(v.vaultId, f, depth));
        if (depth < 16) walk(f.id, depth + 1);
      }
    }

    walk(null, 0);
  }
  return out;
});

/// The folder and its ancestors, root first.
List<FolderRecord> folderPath(WidgetRef ref, String vaultId, String? folderId) {
  final all = {for (final f in ref.read(foldersProvider(vaultId))) f.id: f};
  final out = <FolderRecord>[];
  var id = folderId;
  while (id != null && all.containsKey(id) && out.length < 32) {
    out.insert(0, all[id]!);
    id = all[id]!.parentId;
  }
  return out;
}

Future<void> _run(BuildContext context, Future<void> Function() f) async {
  try {
    await f();
  } on Object catch (e) {
    if (context.mounted) showError(context, e);
  }
}

/// Asks for a name and creates a folder; returns its id.
Future<String?> newFolderDialog(
  BuildContext context,
  WidgetRef ref, {
  required String vaultId,
  String? parentId,
}) async {
  final name = await textInputDialog(
    context,
    title: t('new_folder'),
    label: t('name'),
    confirmLabel: t('create'),
    textCapitalization: TextCapitalization.words,
  );
  if (name == null || name.trim().isEmpty || !context.mounted) return null;
  String? id;
  await _run(context, () async {
    final f = await ref
        .read(lisoProvider)
        .requireValue
        .folders
        .create(vaultId, name.trim(), parentId: parentId);
    id = f.id;
  });
  return id;
}

Future<void> renameFolderDialog(
  BuildContext context,
  WidgetRef ref,
  String vaultId,
  FolderRecord folder,
) async {
  final name = await textInputDialog(
    context,
    title: t('rename'),
    label: t('name'),
    initial: folder.nameValue,
    confirmLabel: t('save'),
    textCapitalization: TextCapitalization.words,
  );
  if (name == null || name.trim().isEmpty || !context.mounted) return;
  await _run(
    context,
    () => ref
        .read(lisoProvider)
        .requireValue
        .folders
        .update(vaultId, folder.id, name: name.trim()),
  );
}

/// Deletes a folder after confirming; what was in it moves up one level.
Future<bool> deleteFolderDialog(
  BuildContext context,
  WidgetRef ref,
  String vaultId,
  FolderRecord folder,
) async {
  final ok = await confirmDialog(
    context,
    title: t('delete_folder'),
    message: t('delete_folder_desc'),
    confirmLabel: t('delete'),
    destructive: true,
  );
  if (!ok || !context.mounted) return false;
  await _run(
    context,
    () =>
        ref.read(lisoProvider).requireValue.folders.delete(vaultId, folder.id),
  );
  return true;
}

/// Rename / Delete for a folder, as menu entries (right-click, long-press, "⋯").
List<PopupMenuEntry<String>> folderMenuItems() => [
  PopupMenuItem(
    value: 'rename',
    child: ListTile(
      leading: const Icon(Symbols.edit_rounded),
      title: Text(t('rename')),
      contentPadding: EdgeInsets.zero,
    ),
  ),
  PopupMenuItem(
    value: 'delete',
    child: ListTile(
      leading: const Icon(Symbols.delete_rounded),
      title: Text(t('delete')),
      contentPadding: EdgeInsets.zero,
    ),
  ),
];

Future<void> runFolderMenu(
  BuildContext context,
  WidgetRef ref,
  String? choice,
  String vaultId,
  FolderRecord folder,
) async {
  switch (choice) {
    case 'rename':
      await renameFolderDialog(context, ref, vaultId, folder);
    case 'delete':
      await deleteFolderDialog(context, ref, vaultId, folder);
  }
}

/// Shows the folder menu at a pointer position (right-click on desktop).
Future<void> showFolderMenuAt(
  BuildContext context,
  WidgetRef ref,
  Offset globalPosition,
  String vaultId,
  FolderRecord folder,
) async {
  final overlay = Overlay.of(context).context.findRenderObject()! as RenderBox;
  final choice = await showMenu<String>(
    context: context,
    position: RelativeRect.fromRect(
      globalPosition & const Size(1, 1),
      Offset.zero & overlay.size,
    ),
    items: folderMenuItems(),
  );
  if (context.mounted) {
    await runFolderMenu(context, ref, choice, vaultId, folder);
  }
}

/// Picks a folder (or "No Folder") in a vault; returns `(id,)` or null when cancelled.
Future<(String?,)?> pickFolder(
  BuildContext context,
  WidgetRef ref,
  String vaultId, {
  String? current,
}) async {
  final nodes = ref
      .read(folderTreeProvider)
      .where((n) => n.vaultId == vaultId)
      .toList();
  return showAdaptiveSheet<(String?,)>(
    context,
    title: t('move_to_folder'),
    builder: (c) => ListView(
      shrinkWrap: true,
      padding: const EdgeInsets.only(bottom: 12),
      children: [
        ListTile(
          leading: const Icon(Symbols.folder_off_rounded),
          title: Text(t('no_folder')),
          selected: current == null,
          onTap: () => Navigator.pop(c, (null,)),
        ),
        for (final n in nodes)
          ListTile(
            contentPadding: EdgeInsetsDirectional.only(
              start: 24.0 + n.depth * 20,
              end: 24,
            ),
            leading: const Icon(Symbols.folder_rounded),
            title: Text(n.name),
            selected: current == n.id,
            onTap: () => Navigator.pop(c, (n.id,)),
          ),
        ListTile(
          leading: const Icon(Symbols.create_new_folder_rounded),
          title: Text(t('new_folder')),
          onTap: () async {
            final id = await newFolderDialog(c, ref, vaultId: vaultId);
            if (id != null && c.mounted) Navigator.pop(c, (id,));
          },
        ),
      ],
    ),
  );
}
