// SPDX-License-Identifier: AGPL-3.0-only
import 'package:flutter/services.dart';
import 'package:liso_sdk/liso_sdk.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:liso_contracts/liso_contracts.dart';
import 'package:material_ui/material_ui.dart';
import 'package:material_symbols_icons/symbols.dart';

import '../../core/file_io.dart';
import '../../core/file_types.dart';
import '../../l10n/l10n.dart';
import '../../state/providers.dart';
import '../../state/vault_repository.dart';
import '../../ui/dialogs.dart';
import '../../ui/list_header.dart';
import '../../ui/snack.dart';
import '../../ui/widgets.dart';
import '../../ui/floating_tab_bar.dart';
import '../../ui/adaptive_sheet.dart';
import '../../ui/theme.dart';
import '../cloud/upsell.dart' show TitleWithTrialTag;
import '../shell/adaptive_shell.dart';
import '../shell/sidebar.dart' show pointerDragsItems;
import '../vault/field_views.dart';
import '../vault/folder_actions.dart';
import 'preview/file_icons.dart';
import 'preview/file_preview_body.dart';
import 'preview/preview_common.dart' show NoPreviewCard;
import '../../ui/humane_time.dart';
import '../../ui/edge_fade.dart';

final filesVaultProvider = NotifierProvider<FilesVault, String?>(
  FilesVault.new,
);

class FilesVault extends Notifier<String?> {
  @override
  String? build() {
    ref.watch(lisoStateProvider);
    return null;
  }

  void set(String? v) => state = v;
}

final filesProvider = Provider.family<List<FileManifestRecord>, String>((
  ref,
  vaultId,
) {
  ref.watch(vaultRevisionProvider);
  final liso = ref.watch(lisoOrNullProvider);
  if (liso == null || !liso.isUnlocked) return const [];
  if (liso.travelMode.isEnabled && !liso.travelMode.isVaultSafe(vaultId)) {
    return const [];
  }
  return liso.files.list(vaultId);
});

/// The open folder in Files (null = the vault's top level). Kept while switching tabs.
final filesFolderProvider = NotifierProvider<_FilesFolder, String?>(
  _FilesFolder.new,
);

class _FilesFolder extends Notifier<String?> {
  @override
  String? build() {
    ref.watch(lisoStateProvider);
    ref.watch(filesVaultProvider);
    return null;
  }

  void set(String? id) => state = id;
}

/// Remembered Files view choices: `sort` (name|date|size) and `layout` (list|grid).
final filesViewProvider =
    NotifierProvider<_FilesView, ({String sort, String layout})>(
      _FilesView.new,
    );

class _FilesView extends Notifier<({String sort, String layout})> {
  @override
  ({String sort, String layout}) build() {
    final p = ref.read(prefsProvider);
    return (
      sort: p.viewPref('files_sort', 'name'),
      layout: p.viewPref('files_layout', 'list'),
    );
  }

  void setSort(String v) {
    ref.read(prefsProvider).setViewPref('files_sort', v);
    state = (sort: v, layout: state.layout);
  }

  void setLayout(String v) {
    ref.read(prefsProvider).setViewPref('files_layout', v);
    state = (sort: state.sort, layout: v);
  }
}

IconData fileIcon(String mime, String name) => fileIconFor(mime, name);

/// Encrypted files (LISO2F, per-file DEK) in folders, like a small Finder: browse folders,
/// search, sort, list or grid, upload into the open folder, rename, move (also by dragging onto
/// a folder on desktops), download, delete, select several; a preview panel on wide screens.
class FilesScreen extends ConsumerStatefulWidget {
  const FilesScreen({super.key});

  @override
  ConsumerState<FilesScreen> createState() => _FilesScreenState();
}

class _FilesScreenState extends ConsumerState<FilesScreen> {
  double? _progress;
  String _q = '';
  final _search = TextEditingController();

  /// Wide screens: the file shown in the side panel.
  String? _selected;

  /// Checked files in selection mode; null when not selecting.
  Set<String>? _checked;

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  bool _starting = false;

  Future<void> _upload(String vaultId, String? folderId) async {
    // One upload at a time: the entitlement check and the picker run before _progress is
    // set, so guard them too, and surface network errors from the check.
    if (_starting || _progress != null) return;
    _starting = true;
    final liso = ref.read(lisoProvider).requireValue;
    final PickedFile? f;
    try {
      final ent = await liso.entitlements();
      if (!ent.files) {
        if (mounted) {
          showSnack(context, t('files_unavailable'), kind: SnackKind.error);
        }
        return;
      }
      f = await pickFileBytes();
    } on Object catch (e) {
      if (mounted) showError(context, e);
      return;
    } finally {
      _starting = false;
    }
    if (f == null || !mounted) return;
    setState(() => _progress = 0);
    try {
      await liso.files.upload(
        vaultId,
        f.bytes,
        name: f.name,
        mime: guessMime(f.name),
        folderId: folderId,
        onProgress: (sent, total) {
          if (mounted) {
            setState(() => _progress = total == 0 ? 1 : sent / total);
          }
        },
      );
      if (mounted) {
        showSnack(context, t('successfully_uploaded'), kind: SnackKind.success);
      }
    } on Object catch (e) {
      if (mounted) showError(context, e);
    } finally {
      if (mounted) setState(() => _progress = null);
    }
  }

  void _openFolder(String? id) {
    _search.clear();
    setState(() {
      _q = '';
      _checked = null;
    });
    ref.read(filesFolderProvider.notifier).set(id);
  }

  void _toggle(String fileId) => setState(() {
    final s = {...?_checked};
    if (!s.remove(fileId)) s.add(fileId);
    _checked = s.isEmpty ? null : s;
  });

  Future<void> _bulk(String vaultId, String action) async {
    // Only files that still exist (another device may have deleted some meanwhile), so a
    // stale id cannot abort the batch halfway.
    final present = {
      for (final f in ref.read(filesProvider(vaultId))) f.fileId,
    };
    final ids = [...?_checked].where(present.contains).toList();
    if (ids.isEmpty) {
      setState(() => _checked = null);
      return;
    }
    final liso = ref.read(lisoProvider).requireValue;
    try {
      if (action == 'move') {
        final choice = await pickFolder(context, ref, vaultId);
        if (choice == null) return;
        for (final id in ids) {
          await liso.files.move(vaultId, id, choice.$1);
        }
      } else if (action == 'delete') {
        final ok = await confirmDialog(
          context,
          title: tp('delete_files', ids.length),
          message: t('delete_files_desc'),
          confirmLabel: t('delete'),
          destructive: true,
        );
        if (!ok) return;
        for (final id in ids) {
          await liso.files.delete(vaultId, id);
        }
      }
      if (mounted) setState(() => _checked = null);
    } on Object catch (e) {
      if (mounted) showError(context, e);
    }
  }

  @override
  Widget build(BuildContext context) {
    final liso = ref.watch(lisoOrNullProvider);
    if (liso == null || !liso.isUnlocked) return const Scaffold();
    final vaults = ref.watch(vaultsProvider);
    final chosenVault = ref.watch(filesVaultProvider);
    final vaultId =
        (chosenVault != null && vaults.any((v) => v.$1.vaultId == chosenVault))
        ? chosenVault
        : (vaults.isNotEmpty ? vaults.first.$1.vaultId : liso.personalVaultId);
    final folderId = ref.watch(filesFolderProvider);
    final view = ref.watch(filesViewProvider);
    final writable =
        ref.watch(vaultRepositoryProvider)?.canWrite(vaultId) ?? false;
    final all = ref.watch(filesProvider(vaultId));
    final tree = ref
        .watch(folderTreeProvider)
        .where((n) => n.vaultId == vaultId)
        .toList();
    final path = folderPath(ref, vaultId, folderId);
    final q = _q.trim().toLowerCase();

    // Searching looks through every folder; otherwise show the open folder's contents.
    final subfolders = q.isNotEmpty
        ? <FolderNode>[]
        : tree
              .where(
                (n) =>
                    n.folder.parentId == folderId ||
                    (folderId == null &&
                        n.depth == 0 &&
                        n.folder.parentId != null &&
                        !tree.any((p) => p.id == n.folder.parentId)),
              )
              .toList();
    final files = [
      for (final f in all)
        if (q.isNotEmpty
            ? f.nameValue.toLowerCase().contains(q)
            : liso.files.folderOf(vaultId, f) == folderId)
          f,
    ];
    switch (view.sort) {
      case 'date':
        files.sort((a, b) => b.createdAt.compareTo(a.createdAt));
      case 'size':
        files.sort((a, b) => b.size.compareTo(a.size));
      default:
        files.sort(
          (a, b) =>
              a.nameValue.toLowerCase().compareTo(b.nameValue.toLowerCase()),
        );
    }
    final wide = isWide(context);
    final selecting = _checked != null;
    final checked = _checked
        ?.where((id) => all.any((f) => f.fileId == id))
        .toSet();
    final current = path.isEmpty ? null : path.last;
    final selectedFile = all.where((f) => f.fileId == _selected).firstOrNull;

    void openFile(FileManifestRecord f) {
      final keys = HardwareKeyboard.instance;
      if (selecting || keys.isMetaPressed || keys.isControlPressed) {
        _toggle(f.fileId);
      } else if (wide) {
        setState(() => _selected = f.fileId);
      } else {
        openFilePreview(context, ref, vaultId, f);
      }
    }

    final scaffoldBg = Theme.of(context).scaffoldBackgroundColor;
    final empty = subfolders.isEmpty && files.isEmpty;
    final totalEntries = subfolders.length + files.length;
    final searchHeader = Material(
      color: scaffoldBg,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          ListSearchField(
            fieldKey: const Key('files.search'),
            controller: _search,
            query: _q,
            hintText: t('search_files'),
            onChanged: (v) => setState(() => _q = v),
            onClear: () {
              _search.clear();
              setState(() => _q = '');
            },
          ),
          if (vaults.length > 1)
            SizedBox(
              height: 48,
              child: EdgeFade(
                child: ListView(
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  children: [
                    FilterMenuChip<String>(
                      key: const Key('files.vault_filter'),
                      label:
                          vaults
                              .where((v) => v.$1.vaultId == vaultId)
                              .firstOrNull
                              ?.$2 ??
                          t('vault'),
                      selected:
                          vaults.isNotEmpty &&
                          vaultId != vaults.first.$1.vaultId,
                      currentValue: vaultId,
                      options: [
                        for (final (v, name) in vaults) (v.vaultId, name),
                      ],
                      onSelected: ref.read(filesVaultProvider.notifier).set,
                    ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
    final pinnedHeader = Material(
      color: scaffoldBg,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (path.isNotEmpty || q.isNotEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: SizedBox(
                height: 40,
                child: _Breadcrumbs(
                  vaultId: vaultId,
                  path: path,
                  searching: q.isNotEmpty,
                  onOpen: _openFolder,
                ),
              ),
            ),
          ListMetaBar(
            countKey: const Key('files.count'),
            countLabel: tp('items_count', totalEntries),
            sort: SortMenuButton<String>(
              buttonKey: const Key('files.sort'),
              value: view.sort,
              options: [
                ('name', t('sort_name')),
                ('date', t('sort_date_added')),
                ('size', t('sort_size')),
              ],
              onSelected: ref.read(filesViewProvider.notifier).setSort,
            ),
            trailing: [
              CompactBarIconButton(
                key: const Key('files.layout'),
                tooltip: view.layout == 'grid'
                    ? t('list_view')
                    : t('grid_view'),
                icon: view.layout == 'grid'
                    ? Symbols.view_list_rounded
                    : Symbols.grid_view_rounded,
                onPressed: () => ref
                    .read(filesViewProvider.notifier)
                    .setLayout(view.layout == 'grid' ? 'list' : 'grid'),
              ),
              if (writable)
                CompactBarIconButton(
                  key: const Key('files.new_folder'),
                  tooltip: t('new_folder'),
                  icon: Symbols.create_new_folder_rounded,
                  onPressed: () async {
                    final id = await newFolderDialog(
                      context,
                      ref,
                      vaultId: vaultId,
                      parentId: folderId,
                    );
                    if (id != null) _openFolder(id);
                  },
                ),
            ],
          ),
        ],
      ),
    );

    Widget folderTile(FolderNode n) => _FolderDropTarget(
      vaultId: vaultId,
      folderId: n.id,
      name: n.name,
      builder: (hover) => view.layout == 'grid'
          ? _GridTile(
              key: Key('files.folder.${n.id}'),
              icon: Symbols.folder_rounded,
              title: n.name,
              subtitle: tp(
                'items_count',
                _countIn(liso, vaultId, all, tree, n.id),
              ),
              highlight: hover,
              onTap: () => _openFolder(n.id),
              menu: writable ? _folderMenu(context, vaultId, n) : null,
            )
          : ListTile(
              key: Key('files.folder.${n.id}'),
              tileColor: hover
                  ? Theme.of(context).colorScheme.primary
                        .withValues(alpha: 0.10)
                  : null,
              leading: _IconBadge(icon: Symbols.folder_rounded, folder: true),
              title: Text(n.name),
              subtitle: Text(
                tp('items_count', _countIn(liso, vaultId, all, tree, n.id)),
              ),
              onTap: () => _openFolder(n.id),
              trailing: writable
                  ? _folderMenu(context, vaultId, n)
                  : const Icon(Symbols.chevron_right_rounded),
            ),
    );

    Widget fileTile(FileManifestRecord f) {
      final isChecked = checked?.contains(f.fileId);
      final subtitle = q.isNotEmpty
          ? _locationOf(ref, liso, vaultId, f)
          : '${formatBytes(f.size)} · ${timeAgo(f.createdAt)}';
      Widget tile = view.layout == 'grid'
          ? _GridTile(
              key: Key('files.file.${f.fileId}'),
              icon: fileIcon(f.mime, f.nameValue),
              title: f.nameValue,
              subtitle: subtitle,
              selected: (wide && _selected == f.fileId) || (isChecked ?? false),
              checked: isChecked,
              onTap: () => openFile(f),
              onLongPress: () => _toggle(f.fileId),
              menu: selecting
                  ? null
                  : _FileMenu(vaultId: vaultId, file: f, writable: writable),
            )
          : ListTile(
              key: Key('files.file.${f.fileId}'),
              selected: (wide && _selected == f.fileId) || (isChecked ?? false),
              leading: isChecked == null
                  ? _IconBadge(icon: fileIcon(f.mime, f.nameValue))
                  : _CheckBadge(checked: isChecked),
              title: Text(
                f.nameValue,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              subtitle: Text(
                subtitle,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              onTap: () => openFile(f),
              onLongPress: () => _toggle(f.fileId),
              trailing: selecting
                  ? null
                  : _FileMenu(vaultId: vaultId, file: f, writable: writable),
            );
      if (writable &&
          !selecting &&
          !isPhoneLayout(context) &&
          pointerDragsItems) {
        tile = Draggable<FileManifestRecord>(
          data: f,
          dragAnchorStrategy: pointerDragAnchorStrategy,
          feedback: _DragLabel(
            icon: fileIcon(f.mime, f.nameValue),
            title: f.nameValue,
          ),
          child: tile,
        );
      }
      return tile;
    }

    Widget entryAt(int i) => i < subfolders.length
        ? folderTile(subfolders[i])
        : fileTile(files[i - subfolders.length]);

    final browser = CustomScrollView(
      controller: TabReselect.controllerFor(ShellBranch.files),
      slivers: [
        SliverFloatingHeader(
          snapMode: FloatingHeaderSnapMode.overlay,
          child: searchHeader,
        ),
        PinnedHeaderSliver(child: pinnedHeader),
        if (empty)
          SliverFillRemaining(
            hasScrollBody: false,
            child: EmptyState(
              icon: q.isNotEmpty
                  ? Symbols.search_off_rounded
                  : Symbols.folder_open_rounded,
              title: q.isNotEmpty
                  ? t('no_results')
                  : current != null
                  ? t('folder_empty')
                  : t('no_files'),
              message: q.isNotEmpty || current != null
                  ? null
                  : t('no_files_desc'),
              action: q.isEmpty && writable
                  ? FilledButton.icon(
                      key: const Key('files.empty_upload'),
                      onPressed: _progress == null
                          ? () => _upload(vaultId, folderId)
                          : null,
                      icon: const Icon(Symbols.upload_rounded),
                      label: Text(t('upload')),
                    )
                  : null,
            ),
          )
        else if (view.layout == 'grid')
          SliverPadding(
            padding: EdgeInsets.fromLTRB(
              12,
              4,
              12,
              FloatingTabBar.listInset(context) + 12,
            ),
            sliver: SliverGrid.builder(
              gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                maxCrossAxisExtent: 180,
                mainAxisExtent: 160,
                crossAxisSpacing: 10,
                mainAxisSpacing: 10,
              ),
              itemCount: totalEntries,
              itemBuilder: (_, i) => entryAt(i),
            ),
          )
        else
          SliverPadding(
            padding: EdgeInsets.only(bottom: FloatingTabBar.listInset(context)),
            sliver: SliverList.builder(
              itemCount: totalEntries,
              itemBuilder: (_, i) => entryAt(i),
            ),
          ),
      ],
    );

    return PopScope(
      canPop: !selecting && current == null,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        if (selecting) {
          setState(() => _checked = null);
        } else {
          _openFolder(current?.parentId);
        }
      },
      child: PrimaryScrollController(
        // iOS status-bar taps scroll the same list the tab's reselect does.
        controller: TabReselect.controllerFor(ShellBranch.files),
        child: Scaffold(
          appBar: selecting
              ? AppBar(
                  leading: IconButton(
                    tooltip: t('cancel'),
                    icon: const Icon(Symbols.close_rounded),
                    onPressed: () => setState(() => _checked = null),
                  ),
                  title: Text(
                    isPhoneLayout(context)
                        ? '${checked?.length ?? 0}'
                        : tp('n_selected', checked?.length ?? 0),
                  ),
                  actions: [
                    IconButton(
                      tooltip: t('select_all'),
                      icon: const Icon(Symbols.select_all_rounded),
                      onPressed: () => setState(
                        () => _checked = {for (final f in files) f.fileId},
                      ),
                    ),
                    if (writable) ...[
                      IconButton(
                        key: const Key('files.select.move'),
                        tooltip: t('move_to_folder'),
                        icon: const Icon(Symbols.drive_file_move_rounded),
                        onPressed: () => _bulk(vaultId, 'move'),
                      ),
                      IconButton(
                        key: const Key('files.select.delete'),
                        tooltip: t('delete'),
                        icon: const Icon(Symbols.delete_rounded),
                        onPressed: () => _bulk(vaultId, 'delete'),
                      ),
                    ],
                    const SizedBox(width: 8),
                  ],
                )
              : AppBar(
                  leading: current == null
                      ? null
                      : BackButton(
                          key: const Key('files.up'),
                          onPressed: () => _openFolder(current.parentId),
                        ),
                  title: current == null
                      ? TitleWithTrialTag(t('files'))
                      : Text(current.nameValue),
                  actions: const [ShellActions()],
                  bottom: _progress == null
                      ? null
                      : PreferredSize(
                          preferredSize: const Size.fromHeight(4),
                          child: LinearProgressIndicator(value: _progress),
                        ),
                ),
          floatingActionButtonLocation: FloatingTabBar.fabLocation(context),
          floatingActionButton: selecting || !writable
              ? null
              : GradientFab(
                  key: const Key('files.upload'),
                  onPressed: _progress == null
                      ? () => _upload(vaultId, folderId)
                      : null,
                  icon: const Icon(Symbols.upload_rounded),
                  label: Text(t('upload')),
                ),
          body: wide
              ? Row(
                  children: [
                    // Same proportions as Vault and 2FA: a fixed list, the preview takes the rest.
                    SizedBox(width: masterListWidth, child: browser),
                    const VerticalDivider(width: 1),
                    Expanded(
                      child: selectedFile == null
                          ? EmptyState(
                              icon: Symbols.draft_rounded,
                              title: t('select_a_file'),
                            )
                          : _FileDetail(
                              key: ValueKey(selectedFile.fileId),
                              vaultId: vaultId,
                              file: selectedFile,
                              writable: writable,
                              onClose: () => setState(() => _selected = null),
                            ),
                    ),
                  ],
                )
              : browser,
        ),
      ),
    );
  }

  Widget _folderMenu(BuildContext context, String vaultId, FolderNode n) =>
      PopupMenuButton<String>(
        icon: const Icon(Symbols.more_vert_rounded),
        itemBuilder: (_) => folderMenuItems(),
        onSelected: (v) => runFolderMenu(context, ref, v, vaultId, n.folder),
      );
}

/// Files and subfolders directly in a folder.
int _countIn(
  Liso liso,
  String vaultId,
  List<FileManifestRecord> all,
  List<FolderNode> tree,
  String folderId,
) =>
    all.where((f) => liso.files.folderOf(vaultId, f) == folderId).length +
    tree.where((n) => n.folder.parentId == folderId).length;

String _locationOf(
  WidgetRef ref,
  Liso liso,
  String vaultId,
  FileManifestRecord f,
) {
  final path = folderPath(ref, vaultId, liso.files.folderOf(vaultId, f));
  return path.isEmpty
      ? t('files')
      : [t('files'), for (final p in path) p.nameValue].join(' › ');
}

/// Opens a file full screen after decrypting it in memory. Files too large for their viewer
/// are not downloaded: the preview shows the "too large" card with Save instead.
Future<void> openFilePreview(
  BuildContext context,
  WidgetRef ref,
  String vaultId,
  FileManifestRecord m,
) async {
  final liso = ref.read(lisoProvider).requireValue;
  try {
    final kind = previewKindOf(m.nameValue, m.mime);
    final tooLarge =
        m.size >
        (kind == PreviewKind.other ? 4 * 1024 * 1024 : previewSizeLimit(kind));
    final bytes = tooLarge
        ? null
        : await liso.files.download(vaultId, m.fileId);
    if (!context.mounted) return;
    await Navigator.of(context, rootNavigator: true).push(
      MaterialPageRoute<void>(
        builder: (_) =>
            FilePreviewScreen(vaultId: vaultId, manifest: m, bytes: bytes),
      ),
    );
  } on Object catch (e) {
    if (context.mounted) showError(context, e);
  }
}

/// Preview / Download / Rename / Move / Delete for one file.
Future<void> runFileAction(
  BuildContext context,
  WidgetRef ref,
  String vaultId,
  FileManifestRecord m,
  String action,
) async {
  final liso = ref.read(lisoProvider).requireValue;
  try {
    switch (action) {
      case 'open':
        await openFilePreview(context, ref, vaultId, m);
      case 'save':
        final bytes = await liso.files.download(vaultId, m.fileId);
        if (await saveBytes(m.nameValue, bytes, mime: m.mime) &&
            context.mounted) {
          showSnack(context, t('downloaded'), kind: SnackKind.success);
        }
      case 'rename':
        final name = await textInputDialog(
          context,
          title: t('rename'),
          label: t('name'),
          initial: m.nameValue,
          confirmLabel: t('save'),
          autocorrect: false,
        );
        if (name != null &&
            name.trim().isNotEmpty &&
            name.trim() != m.nameValue) {
          await liso.files.rename(vaultId, m.fileId, name.trim());
        }
      case 'move':
        final choice = await pickFolder(
          context,
          ref,
          vaultId,
          current: liso.files.folderOf(vaultId, m),
        );
        if (choice != null) await liso.files.move(vaultId, m.fileId, choice.$1);
      case 'delete':
        final ok = await confirmDialog(
          context,
          title: t('delete_file'),
          message: t('delete_file_desc', args: {'name': m.nameValue}),
          destructive: true,
          confirmLabel: t('delete'),
        );
        if (ok) await liso.files.delete(vaultId, m.fileId);
    }
  } on Object catch (e) {
    if (context.mounted) showError(context, e);
  }
}

List<(String, IconData, String)> _fileActions(bool writable) => [
  ('open', Symbols.visibility_rounded, t('preview')),
  ('save', Symbols.download_rounded, t('download')),
  if (writable) ...[
    ('rename', Symbols.edit_rounded, t('rename')),
    ('move', Symbols.drive_file_move_rounded, t('move_to_folder')),
    ('delete', Symbols.delete_rounded, t('delete')),
  ],
];

class _FileMenu extends ConsumerWidget {
  const _FileMenu({
    required this.vaultId,
    required this.file,
    required this.writable,
  });
  final String vaultId;
  final FileManifestRecord file;
  final bool writable;

  @override
  Widget build(BuildContext context, WidgetRef ref) => PopupMenuButton<String>(
    key: Key('files.menu.${file.fileId}'),
    icon: const Icon(Symbols.more_vert_rounded),
    onSelected: (v) => runFileAction(context, ref, vaultId, file, v),
    itemBuilder: (_) => [
      for (final (key, icon, label) in _fileActions(writable))
        PopupMenuItem(
          key: Key('files.action.$key'),
          value: key,
          child: ListTile(
            leading: Icon(icon),
            title: Text(label),
            contentPadding: EdgeInsets.zero,
          ),
        ),
    ],
  );
}

/// "Files › Work › Taxes": every level opens; files dropped on one move there.
class _Breadcrumbs extends StatelessWidget {
  const _Breadcrumbs({
    required this.vaultId,
    required this.path,
    required this.searching,
    required this.onOpen,
  });
  final String vaultId;
  final List<FolderRecord> path;
  final bool searching;
  final ValueChanged<String?> onOpen;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    if (searching) {
      return Padding(
        padding: const EdgeInsets.only(left: 4),
        child: Align(
          alignment: AlignmentDirectional.centerStart,
          child: Text(
            t('searching_all_folders'),
            style: theme.textTheme.labelLarge?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ),
      );
    }
    final crumbs = <(String?, String)>[
      (null, t('files')),
      for (final f in path) (f.id, f.nameValue),
    ];
    final last = crumbs.length - 1;
    return EdgeFade(
      child: ListView(
        scrollDirection: Axis.horizontal,
        children: [
          for (final (i, (id, name)) in crumbs.indexed) ...[
            if (i > 0)
              Icon(
                Symbols.chevron_right_rounded,
                size: 18,
                color: theme.colorScheme.onSurfaceVariant,
              ),
            if (i == last)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8),
                child: Center(
                  child: Text(
                    name,
                    style: theme.textTheme.labelLarge?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              )
            else
              _FolderDropTarget(
                vaultId: vaultId,
                folderId: id,
                name: name,
                builder: (hover) => TextButton(
                  key: Key('files.crumb.${id ?? 'root'}'),
                  style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    backgroundColor: hover
                        ? theme.colorScheme.primary.withValues(alpha: 0.12)
                        : null,
                  ),
                  onPressed: () => onOpen(id),
                  child: Text(name),
                ),
              ),
          ],
        ],
      ),
    );
  }
}

/// Files dragged from the list drop here to move into [folderId] (null = top level).
class _FolderDropTarget extends ConsumerWidget {
  const _FolderDropTarget({
    required this.vaultId,
    required this.folderId,
    required this.name,
    required this.builder,
  });
  final String vaultId;
  final String? folderId;
  final String name;
  final Widget Function(bool hover) builder;

  @override
  Widget build(BuildContext context, WidgetRef ref) =>
      DragTarget<FileManifestRecord>(
        onWillAcceptWithDetails: (d) =>
            ref
                .read(lisoProvider)
                .requireValue
                .files
                .folderOf(vaultId, d.data) !=
            folderId,
        onAcceptWithDetails: (d) async {
          try {
            await ref
                .read(lisoProvider)
                .requireValue
                .files
                .move(vaultId, d.data.fileId, folderId);
            if (context.mounted) {
              showSnack(context, t('moved_to_folder', args: {'name': name}));
            }
          } on Object catch (e) {
            if (context.mounted) showError(context, e);
          }
        },
        builder: (context, candidates, _) => builder(candidates.isNotEmpty),
      );
}

class _IconBadge extends StatelessWidget {
  const _IconBadge({required this.icon, this.folder = false});
  final IconData icon;
  final bool folder;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      width: 44,
      height: 44,
      decoration: BoxDecoration(
        color: folder
            ? scheme.primary.withValues(alpha: 0.14)
            : softFill(scheme),
        borderRadius: BorderRadius.circular(14),
      ),
      child: Icon(
        icon,
        color: folder ? scheme.primary : scheme.onSurfaceVariant,
        fill: folder ? 1 : 0,
      ),
    );
  }
}

class _CheckBadge extends StatelessWidget {
  const _CheckBadge({required this.checked});
  final bool checked;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      width: 44,
      height: 44,
      decoration: BoxDecoration(
        color: checked ? scheme.primary : softFill(scheme),
        borderRadius: BorderRadius.circular(14),
      ),
      child: Icon(
        checked ? Symbols.check_rounded : Symbols.circle_rounded,
        color: checked ? scheme.onPrimary : scheme.outline,
        size: checked ? 24 : 20,
      ),
    );
  }
}

class _GridTile extends StatelessWidget {
  const _GridTile({
    super.key,
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.onTap,
    this.onLongPress,
    this.menu,
    this.selected = false,
    this.highlight = false,
    this.checked,
  });
  final IconData icon;
  final String title;
  final String subtitle;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;
  final Widget? menu;
  final bool selected;
  final bool highlight;
  final bool? checked;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final folder = icon == Symbols.folder_rounded;
    return Material(
      color: selected || highlight
          ? scheme.primary.withValues(alpha: 0.12)
          : softFill(scheme),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(20),
        side: highlight
            ? BorderSide(color: scheme.primary, width: 1.5)
            : BorderSide.none,
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        onLongPress: onLongPress,
        child: Stack(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 18, 12, 12),
              child: Column(
                children: [
                  Icon(
                    icon,
                    size: 52,
                    fill: folder ? 1 : 0,
                    color: folder ? scheme.primary : scheme.onSurfaceVariant,
                  ),
                  const Spacer(),
                  Text(
                    title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    textAlign: TextAlign.center,
                    style: theme.textTheme.labelLarge?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    subtitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
            if (checked != null)
              PositionedDirectional(
                top: 8,
                start: 8,
                child: Icon(
                  checked!
                      ? Symbols.check_circle_rounded
                      : Symbols.circle_rounded,
                  fill: checked! ? 1 : 0,
                  color: checked! ? scheme.primary : scheme.outline,
                ),
              ),
            if (menu != null)
              PositionedDirectional(top: 0, end: 0, child: menu!),
          ],
        ),
      ),
    );
  }
}

class _DragLabel extends StatelessWidget {
  const _DragLabel({required this.icon, required this.title});
  final IconData icon;
  final String title;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Material(
      elevation: 6,
      borderRadius: BorderRadius.circular(14),
      color: scheme.primaryContainer,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 18, color: scheme.onPrimaryContainer),
            const SizedBox(width: 8),
            Text(
              title,
              style: TextStyle(
                color: scheme.onPrimaryContainer,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Width cap for the details under the preview, so they don't stretch across wide windows.
const double _detailInfoMaxWidth = 720;

/// Files decrypted automatically for the side preview; larger ones wait for a tap.
const int _autoPreviewBytes = 48 * 1024 * 1024;

/// The preview pane on wide screens: an in-memory preview (every type FilePreviewBody knows)
/// above the file's actions and details.
class _FileDetail extends ConsumerStatefulWidget {
  const _FileDetail({
    super.key,
    required this.vaultId,
    required this.file,
    required this.writable,
    required this.onClose,
  });
  final String vaultId;
  final FileManifestRecord file;
  final bool writable;
  final VoidCallback onClose;

  @override
  ConsumerState<_FileDetail> createState() => _FileDetailState();
}

class _FileDetailState extends ConsumerState<_FileDetail> {
  /// Decrypted bytes for the preview, kept only while this panel shows the file.
  Uint8List? _bytes;
  bool _loading = false;
  bool _failed = false;

  PreviewKind get _kind =>
      previewKindOf(widget.file.nameValue, widget.file.mime);

  /// Unknown types are fetched only when small, to check whether they are text.
  int get _limit =>
      _kind == PreviewKind.other ? 1024 * 1024 : previewSizeLimit(_kind);

  bool get _previewable => widget.file.size <= _limit;

  @override
  void initState() {
    super.initState();
    if (_previewable && widget.file.size <= _autoPreviewBytes) _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _failed = false;
    });
    try {
      final b = await ref
          .read(lisoProvider)
          .requireValue
          .files
          .download(widget.vaultId, widget.file.fileId);
      if (mounted) setState(() => _bytes = b);
    } on Object {
      // no preview; the actions still work
      if (mounted) setState(() => _failed = true);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _save() async {
    final b = _bytes;
    if (b == null) {
      return runFileAction(context, ref, widget.vaultId, widget.file, 'save');
    }
    if (await saveBytes(widget.file.nameValue, b, mime: widget.file.mime) &&
        mounted) {
      showSnack(context, t('downloaded'), kind: SnackKind.success);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final m = widget.file;
    final liso = ref.watch(lisoOrNullProvider)!;
    Widget preview;
    if (_loading) {
      preview = const Center(child: CircularProgressIndicator());
    } else if (_bytes != null) {
      preview = LayoutBuilder(
        builder: (context, c) => FilePreviewBody(
          bytes: _bytes!,
          name: m.nameValue,
          mime: m.mime,
          compact: c.maxWidth < 560 || c.maxHeight < 320,
          onSave: _save,
          onOpenNested: (name, bytes) =>
              openNestedPreview(context, name, bytes),
        ),
      );
    } else {
      preview = Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              fileIcon(m.mime, m.nameValue),
              size: 72,
              color: scheme.onSurfaceVariant,
            ),
            const SizedBox(height: 12),
            if (_failed)
              Text(t('preview_failed'))
            else if (!_previewable)
              Text(
                _kind == PreviewKind.other
                    ? t('no_preview')
                    : t('preview_too_large'),
                textAlign: TextAlign.center,
              )
            else
              FilledButton.tonalIcon(
                key: const Key('files.detail.load_preview'),
                onPressed: _load,
                icon: const Icon(Symbols.visibility_rounded),
                label: Text(t('preview_load')),
              ),
          ],
        ),
      );
    }
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 8, 12, 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(fileIcon(m.mime, m.nameValue), color: scheme.primary),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  m.nameValue,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.titleLarge?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              IconButton(
                tooltip: t('close'),
                icon: const Icon(Symbols.close_rounded),
                onPressed: widget.onClose,
              ),
            ],
          ),
          const SizedBox(height: 8),
          Expanded(
            child: Container(
              key: const Key('files.detail.preview'),
              clipBehavior: Clip.antiAlias,
              decoration: BoxDecoration(
                color: softFill(scheme),
                borderRadius: BorderRadius.circular(20),
              ),
              child: preview,
            ),
          ),
          const SizedBox(height: 12),
          ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: MediaQuery.sizeOf(context).height * 0.4,
            ),
            child: SingleChildScrollView(
              child: Align(
                alignment: AlignmentDirectional.topStart,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(
                    maxWidth: _detailInfoMaxWidth,
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          for (final (key, icon, label) in _fileActions(
                            widget.writable,
                          ))
                            if (key == 'open')
                              FilledButton.icon(
                                onPressed: () => runFileAction(
                                  context,
                                  ref,
                                  widget.vaultId,
                                  m,
                                  key,
                                ),
                                icon: Icon(icon),
                                label: Text(label),
                              )
                            else
                              OutlinedButton.icon(
                                key: Key('files.detail.$key'),
                                style: key == 'delete'
                                    ? OutlinedButton.styleFrom(
                                        foregroundColor: scheme.error,
                                      )
                                    : null,
                                onPressed: () => key == 'save'
                                    ? _save()
                                    : runFileAction(
                                        context,
                                        ref,
                                        widget.vaultId,
                                        m,
                                        key,
                                      ),
                                icon: Icon(icon),
                                label: Text(label),
                              ),
                        ],
                      ),
                      const SizedBox(height: 16),
                      FieldGroup(
                        children: [
                          FieldRow(
                            label: t('size'),
                            value: Text(formatBytes(m.size)),
                          ),
                          FieldRow(label: t('type'), value: Text(m.mime)),
                          FieldRow(
                            label: t('folder'),
                            value: Text(
                              _locationOf(ref, liso, widget.vaultId, m),
                            ),
                          ),
                          FieldRow(
                            label: t('added'),
                            value: Tooltip(
                              message: fullDateTime(m.createdAt),
                              child: Text(humaneDateTime(m.createdAt)),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class FileTile extends ConsumerWidget {
  const FileTile({super.key, required this.vaultId, required this.fileId});
  final String vaultId;
  final String fileId;

  Future<void> _open(
    BuildContext context,
    WidgetRef ref,
    FileManifestRecord m,
  ) => openFilePreview(context, ref, vaultId, m);

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.watch(vaultRevisionProvider);
    final liso = ref.watch(lisoOrNullProvider);
    final m = liso == null || !liso.isUnlocked
        ? null
        : liso.files.manifest(vaultId, fileId);
    if (m == null) {
      return ListTile(
        leading: const Icon(Symbols.insert_drive_file_rounded),
        title: Text(t('file_missing')),
      );
    }
    return ListTile(
      leading: Icon(fileIcon(m.mime, m.nameValue)),
      title: Text(m.nameValue),
      subtitle: Text('${formatBytes(m.size)} · ${timeAgo(m.createdAt)}'),
      onTap: () => _open(context, ref, m),
      trailing: PopupMenuButton<String>(
        onSelected: (v) async {
          try {
            if (v == 'save') {
              final bytes = await liso!.files.download(vaultId, fileId);
              if (await saveBytes(m.nameValue, bytes, mime: m.mime) &&
                  context.mounted) {
                showSnack(context, t('downloaded'), kind: SnackKind.success);
              }
            } else if (v == 'delete' && context.mounted) {
              final ok = await confirmDialog(
                context,
                title: t('delete_file'),
                message: t('delete_file_desc', args: {'name': m.nameValue}),
                destructive: true,
                confirmLabel: t('delete'),
              );
              if (ok) await liso!.files.delete(vaultId, fileId);
            }
          } on Object catch (e) {
            if (context.mounted) showError(context, e);
          }
        },
        itemBuilder: (_) => [
          PopupMenuItem(value: 'save', child: Text(t('download'))),
          PopupMenuItem(value: 'delete', child: Text(t('delete'))),
        ],
      ),
    );
  }
}

/// Opens a file found inside another (an archive entry, an email attachment) full screen.
Future<void> openNestedPreview(
  BuildContext context,
  String name,
  Uint8List bytes,
) => Navigator.of(context, rootNavigator: true).push(
  MaterialPageRoute<void>(
    builder: (_) => FilePreviewScreen.nested(name: name, bytes: bytes),
  ),
);

/// Previews decrypted bytes held in RAM. Only the audio/video player needs a short-lived temp
/// file (deleted on close and on lock, see preview_media_source.dart). Closes itself when the
/// vault locks, so decrypted content never stays on screen or in memory after lock.
class FilePreviewScreen extends ConsumerStatefulWidget {
  const FilePreviewScreen({
    super.key,
    required String this.vaultId,
    required FileManifestRecord this.manifest,
    required this.bytes,
  }) : nestedName = null;

  const FilePreviewScreen.nested({
    super.key,
    required String name,
    required Uint8List this.bytes,
  }) : vaultId = null,
       manifest = null,
       nestedName = name;

  final String? vaultId;
  final FileManifestRecord? manifest;

  /// Null when the file is too large to preview (it was not downloaded).
  final Uint8List? bytes;
  final String? nestedName;

  @override
  ConsumerState<FilePreviewScreen> createState() => _FilePreviewScreenState();
}

class _FilePreviewScreenState extends ConsumerState<FilePreviewScreen> {
  Future<void> _save(String name, String mime) async {
    final b = widget.bytes;
    final m = widget.manifest;
    if (b == null && m != null) {
      return runFileAction(context, ref, widget.vaultId!, m, 'save');
    }
    if (b != null && await saveBytes(name, b, mime: mime) && mounted) {
      showSnack(context, t('downloaded'), kind: SnackKind.success);
    }
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(lisoStateProvider, (prev, next) {
      if (next != LisoState.unlocked) Navigator.of(context).maybePop();
    });
    ref.watch(vaultRevisionProvider);
    final liso = ref.watch(lisoOrNullProvider);
    final vaultId = widget.vaultId;
    final base = widget.manifest;
    // Follow renames made while the preview is open.
    final m = base == null || liso == null || !liso.isUnlocked
        ? base
        : liso.files.manifest(vaultId!, base.fileId) ?? base;
    final name = m?.nameValue ?? widget.nestedName ?? '';
    final mime = m?.mime ?? mimeForName(name);
    final writable =
        vaultId != null &&
        (ref.watch(vaultRepositoryProvider)?.canWrite(vaultId) ?? false);
    final bytes = widget.bytes;
    return Scaffold(
      appBar: AppBar(
        title: Text(name, maxLines: 1, overflow: TextOverflow.ellipsis),
        actions: [
          IconButton(
            key: const Key('files.preview.save'),
            tooltip: t('download'),
            icon: const Icon(Symbols.download_rounded),
            onPressed: () => _save(name, mime),
          ),
          if (writable && m != null)
            IconButton(
              key: const Key('files.preview.rename'),
              tooltip: t('rename'),
              icon: const Icon(Symbols.edit_rounded),
              onPressed: () =>
                  runFileAction(context, ref, vaultId, m, 'rename'),
            ),
          const SizedBox(width: 8),
        ],
      ),
      body: SafeArea(
        top: false,
        child: bytes == null
            ? NoPreviewCard(
                name: name,
                size: m?.size ?? 0,
                mime: mime,
                message: t('preview_too_large'),
              )
            : FilePreviewBody(
                bytes: bytes,
                name: name,
                mime: mime,
                onSave: () => _save(name, mime),
                onOpenNested: (n, b) => openNestedPreview(context, n, b),
              ),
      ),
    );
  }
}
