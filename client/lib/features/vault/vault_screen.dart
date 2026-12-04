// SPDX-License-Identifier: AGPL-3.0-only
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:liso_contracts/liso_contracts.dart';
import 'package:liso_sdk/liso_sdk.dart';
import 'package:material_ui/material_ui.dart';
import 'package:material_symbols_icons/symbols.dart';

import '../../l10n/l10n.dart';
import '../../state/providers.dart';
import '../../state/vault_repository.dart';
import '../../ui/adaptive_sheet.dart';
import '../../ui/dialogs.dart';
import '../../ui/icons.dart';
import '../../ui/widgets.dart';
import '../../ui/floating_tab_bar.dart';
import '../../ui/snack.dart';
import '../cloud/trial_banner.dart';
import '../emergency/emergency_screen.dart';
import '../migration/legacy_banner.dart';
import '../migration/legacy_detect.dart';
import '../shell/sidebar.dart' show pointerDragsItems;
import 'folder_actions.dart';
import '../shell/adaptive_shell.dart';
import 'item_detail_screen.dart';
import 'template_picker.dart';
import 'vault_state.dart';

/// Sort orders of the vault list (`view.vault_sort`).
const List<String> itemSorts = ['name', 'modified', 'created'];

List<VaultItem> sortItems(List<VaultItem> items, String sort) {
  String title(VaultItem v) => v.item.title.toLowerCase();
  final out = [...items];
  switch (sort) {
    case 'modified':
      out.sort((a, b) => b.item.updatedAt.compareTo(a.item.updatedAt));
    case 'created':
      out.sort((a, b) => b.item.createdAt.compareTo(a.item.createdAt));
    default:
      out.sort((a, b) => title(a).compareTo(title(b)));
  }
  return out;
}

String _key(VaultItem v) => '${v.vaultId}/${v.item.id}';

class VaultScreen extends ConsumerStatefulWidget {
  const VaultScreen({super.key});

  @override
  ConsumerState<VaultScreen> createState() => _VaultScreenState();
}

class _VaultScreenState extends ConsumerState<VaultScreen> {
  /// Selected items in selection mode (`vaultId/itemId`); null when not selecting.
  Set<String>? _selection;

  bool get _selecting => _selection != null;

  void _toggle(VaultItem vi) => setState(() {
    final s = {...?_selection};
    final k = _key(vi);
    if (!s.remove(k)) s.add(k);
    _selection = s.isEmpty ? null : s;
  });

  void _endSelection() => setState(() => _selection = null);

  Future<void> _add() async {
    final f = ref.read(vaultFilterProvider);
    final templateId = await pickTemplate(context, ref);
    if (templateId == null || !mounted) return;
    final vault = f.vaultId == null ? '' : '&vault=${f.vaultId}';
    await context.push(
      '/vault/new?template=${Uri.encodeQueryComponent(templateId)}$vault',
    );
  }

  List<VaultItem> _selected(List<VaultItem> items) {
    final s = _selection ?? const <String>{};
    return items.where((v) => s.contains(_key(v))).toList();
  }

  Future<void> _bulk(String action, List<VaultItem> visible) async {
    final picked = _selected(visible);
    if (picked.isEmpty) return;
    final liso = ref.read(lisoProvider).requireValue;
    try {
      switch (action) {
        case 'favorite':
          final on = !picked.every((v) => v.item.favorite);
          for (final v in picked) {
            await liso.items.setFavorite(v.vaultId, v.item.id, on);
          }
        case 'folder':
          final vaults = {for (final v in picked) v.vaultId};
          if (vaults.length > 1) {
            showSnack(context, t('select_one_vault'));
            return;
          }
          final choice = await pickFolder(context, ref, vaults.single);
          if (choice == null) return;
          for (final v in picked) {
            await liso.items.moveToFolder(v.vaultId, v.item.id, choice.$1);
          }
        case 'vault':
          final allVaults = ref
              .read(vaultsProvider)
              .where((v) => v.$1.role != VaultRole.viewer.wire)
              .toList();
          if (allVaults.length < 2) {
            showSnack(context, t('no_other_vaults'));
            return;
          }
          final target = await showAdaptiveSheet<String>(
            context,
            title: t('move_to_vault'),
            builder: (c) => ListView(
              shrinkWrap: true,
              children: [
                for (final (v, name) in allVaults)
                  ListTile(
                    leading: const Icon(Symbols.lock_rounded),
                    title: Text(name),
                    onTap: () => Navigator.pop(c, v.vaultId),
                  ),
              ],
            ),
          );
          if (target == null) return;
          for (final v in picked) {
            if (v.vaultId != target) {
              await liso.items.moveToVault(v.vaultId, v.item.id, target);
            }
          }
        case 'tag':
          final tag = await textInputDialog(
            context,
            title: t('add_tag'),
            label: t('tags'),
            autocorrect: false,
            textCapitalization: TextCapitalization.none,
          );
          final clean = tag?.trim();
          if (clean == null || clean.isEmpty) return;
          for (final v in picked) {
            final merged = {...v.item.tags, clean}.toList();
            await liso.items.setTags(v.vaultId, v.item.id, merged);
          }
        case 'trash':
          for (final v in picked) {
            await liso.items.trash(v.vaultId, v.item.id);
          }
          if (mounted) {
            showSnack(
              context,
              tp('items_moved_to_trash', picked.length),
              onAction: () async {
                for (final v in picked) {
                  await liso.items.restore(v.vaultId, v.item.id);
                }
              },
            );
          }
      }
      _endSelection();
    } on Object catch (e) {
      if (mounted) showError(context, e);
    }
  }

  void _open(VaultItem vi) {
    final keys = HardwareKeyboard.instance;
    if (_selecting || keys.isMetaPressed || keys.isControlPressed) {
      _toggle(vi);
      return;
    }
    if (isWide(context)) {
      ref.read(selectedItemProvider.notifier).select((vi.vaultId, vi.item.id));
    } else {
      context.go('/vault/item/${vi.vaultId}/${vi.item.id}');
    }
  }

  String _title(ItemFilter f) {
    if (f.folderId != null) {
      return ref
              .watch(folderTreeProvider)
              .where((n) => n.id == f.folderId)
              .firstOrNull
              ?.name ??
          t('vault');
    }
    if (f.favorites) return t('favorites');
    return t('vault');
  }

  @override
  Widget build(BuildContext context) {
    final wide = isWide(context);
    final selected = ref.watch(selectedItemProvider);
    final f = ref.watch(vaultFilterProvider);
    final sort = ref.watch(_vaultSortProvider);
    final items = sortItems(ref.watch(itemsProvider(f)), sort);
    // Items deleted elsewhere drop out of the selection.
    final visible = {for (final v in items) _key(v)};
    final sel = _selection?.where(visible.contains).toSet();
    final count = sel?.length ?? 0;
    final list = _ItemList(
      items: items,
      onOpen: _open,
      onAdd: _add,
      onLongPress: (vi) => _toggle(vi),
      selection: sel,
      selected: wide ? selected : null,
      onSelectMode: () => setState(() => _selection = {}),
    );
    final picked = _selected(items);
    final allFavorite =
        picked.isNotEmpty && picked.every((v) => v.item.favorite);
    return PopScope(
      canPop: !_selecting,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _endSelection();
      },
      child: Scaffold(
        appBar: _selecting
            ? AppBar(
                leading: IconButton(
                  key: const Key('select.cancel'),
                  tooltip: t('cancel'),
                  icon: const Icon(Symbols.close_rounded),
                  onPressed: _endSelection,
                ),
                title: Text(
                  isPhoneLayout(context) ? '$count' : tp('n_selected', count),
                ),
                actions: [
                  IconButton(
                    key: const Key('select.all'),
                    tooltip: t('select_all'),
                    icon: const Icon(Symbols.select_all_rounded),
                    onPressed: () => setState(() => _selection = visible),
                  ),
                  IconButton(
                    key: const Key('select.favorite'),
                    tooltip: allFavorite ? t('unfavorite') : t('favorite'),
                    icon: Icon(Symbols.star_rounded, fill: allFavorite ? 1 : 0),
                    onPressed: count == 0
                        ? null
                        : () => _bulk('favorite', items),
                  ),
                  IconButton(
                    key: const Key('select.folder'),
                    tooltip: t('move_to_folder'),
                    icon: const Icon(Symbols.drive_file_move_rounded),
                    onPressed: count == 0 ? null : () => _bulk('folder', items),
                  ),
                  if (ref.watch(vaultsProvider).length > 1)
                    IconButton(
                      key: const Key('select.vault'),
                      tooltip: t('move_to_vault'),
                      icon: const Icon(Symbols.swap_horiz_rounded),
                      onPressed: count == 0
                          ? null
                          : () => _bulk('vault', items),
                    ),
                  IconButton(
                    key: const Key('select.tag'),
                    tooltip: t('add_tag'),
                    icon: const Icon(Symbols.sell_rounded),
                    onPressed: count == 0 ? null : () => _bulk('tag', items),
                  ),
                  IconButton(
                    key: const Key('select.trash'),
                    tooltip: t('move_to_trash'),
                    icon: const Icon(Symbols.delete_rounded),
                    onPressed: count == 0 ? null : () => _bulk('trash', items),
                  ),
                  const SizedBox(width: 8),
                ],
              )
            : AppBar(
                title: Text(_title(f)),
                actions: [
                  if (!isPhoneLayout(context) && items.isNotEmpty)
                    IconButton(
                      key: const Key('vault.select'),
                      tooltip: t('select'),
                      icon: const Icon(Symbols.checklist_rounded),
                      onPressed: () => setState(() => _selection = {}),
                    ),
                  const SyncIndicator(),
                  const ShellActions(),
                ],
              ),
        floatingActionButtonLocation: FloatingTabBar.fabLocation(context),
        floatingActionButton: _selecting
            ? null
            : GradientFab(
                key: const Key('vault.add'),
                tooltip: t('add_item'),
                onPressed: _add,
                child: const Icon(Symbols.add_rounded),
              ),
        body: wide
            ? Row(
                children: [
                  SizedBox(width: masterListWidth, child: list),
                  const VerticalDivider(width: 1),
                  Expanded(
                    child: selected == null
                        ? EmptyState(
                            icon: Symbols.lock_rounded,
                            title: t('select_an_item'),
                          )
                        : ForgetRevealOnClose(
                            key: ValueKey(selected),
                            itemId: selected.$2,
                            child: ItemDetailView(
                              vaultId: selected.$1,
                              itemId: selected.$2,
                              embedded: true,
                            ),
                          ),
                  ),
                ],
              )
            : list,
      ),
    );
  }
}

/// The vault list's sort order, remembered on this device.
final _vaultSortProvider = NotifierProvider<_ViewPref, String>(
  () => _ViewPref('vault_sort', 'name'),
);

/// A remembered view choice (`view.<key>` in the app preferences).
class _ViewPref extends Notifier<String> {
  _ViewPref(this.key, this.fallback);
  final String key;
  final String fallback;

  @override
  String build() => ref.read(prefsProvider).viewPref(key, fallback);

  void set(String v) {
    ref.read(prefsProvider).setViewPref(key, v);
    state = v;
  }
}

class SyncIndicator extends ConsumerWidget {
  const SyncIndicator({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final liso = ref.watch(lisoOrNullProvider);
    if (liso == null || liso.isLocalOnly) {
      return Tooltip(
        message: t('local_only'),
        child: const Padding(
          padding: EdgeInsets.all(12),
          child: Icon(Symbols.phone_android_rounded, size: 20),
        ),
      );
    }
    final s = ref.watch(syncStatusProvider).socket;
    final (icon, key) = switch (s) {
      AccountSocketStatus.connected => (Symbols.cloud_done_rounded, 'synced'),
      AccountSocketStatus.connecting => (Symbols.cloud_sync_rounded, 'syncing'),
      _ => (Symbols.cloud_off_rounded, 'offline'),
    };
    return IconButton(
      tooltip: t(key),
      icon: Icon(icon, size: 20),
      onPressed: () => liso.syncNow().catchError((Object _) {}),
    );
  }
}

class _ItemList extends ConsumerStatefulWidget {
  const _ItemList({
    required this.items,
    required this.onOpen,
    required this.onAdd,
    required this.onLongPress,
    required this.onSelectMode,
    this.selection,
    this.selected,
  });
  final List<VaultItem> items;
  final void Function(VaultItem) onOpen;
  final VoidCallback onAdd;
  final void Function(VaultItem) onLongPress;
  final VoidCallback onSelectMode;

  /// Checked items in selection mode, else null.
  final Set<String>? selection;
  final (String, String)? selected;

  @override
  ConsumerState<_ItemList> createState() => _ItemListState();
}

class _ItemListState extends ConsumerState<_ItemList> {
  final _search = TextEditingController();

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Future<void> _swipeTrash(VaultItem vi) async {
    final liso = ref.read(lisoProvider).requireValue;
    try {
      await liso.items.trash(vi.vaultId, vi.item.id);
      if (!mounted) return;
      showSnack(
        context,
        t('moved_to_trash'),
        onAction: () => liso.items.restore(vi.vaultId, vi.item.id),
      );
    } on Object catch (e) {
      if (mounted) showError(context, e);
    }
  }

  @override
  Widget build(BuildContext context) {
    final f = ref.watch(vaultFilterProvider);
    final items = widget.items;
    final vaults = ref.watch(vaultsProvider);
    final tags = ref.watch(tagsProvider);
    final repo = ref.watch(vaultRepositoryProvider);
    final setF = ref.read(vaultFilterProvider.notifier).set;
    final sort = ref.watch(_vaultSortProvider);
    final folders = ref.watch(folderTreeProvider);
    final phone = isPhoneLayout(context);
    final selecting = widget.selection != null;
    // Nothing filtered out: the vault really is empty, so offer the first item.
    final blank =
        f.query.isEmpty &&
        f.folderId == null &&
        f.tag == null &&
        f.templateId == null &&
        !f.favorites &&
        (f.vaultId == null || repo?.canWrite(f.vaultId!) == true);
    ref.watch(legacyPromptRevisionProvider);
    final legacyInstall =
        ref.watch(legacyInstallProvider).value ?? LegacyInstall.none;
    final prefs = ref.watch(prefsProvider);
    final accountId = ref.watch(lisoProvider).value?.account?.accountId;
    final pendingLegacyEmpty =
        blank &&
        legacyInstall.found &&
        !prefs.legacyMigrationDone &&
        !prefs.legacyInPlaceImportedFor(accountId);
    return Column(
      children: [
        if (!selecting) const LegacyMigrationBanner(),
        if (!selecting) const TrialEndingBanner(),
        if (!selecting) const EmergencyRequestBanner(),
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
          child: TextField(
            key: const Key('vault.search'),
            controller: _search,
            autocorrect: false,
            textInputAction: TextInputAction.search,
            decoration: InputDecoration(
              prefixIcon: const Icon(Symbols.search_rounded),
              hintText: t('search_items'),
              suffixIcon: f.query.isEmpty
                  ? null
                  : IconButton(
                      icon: const Icon(Symbols.clear_rounded),
                      onPressed: () {
                        _search.clear();
                        setF(f.copyWith(query: ''));
                      },
                    ),
            ),
            onChanged: (v) => setF(f.copyWith(query: v)),
          ),
        ),
        SizedBox(
          height: 48,
          child: ListView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 12),
            children: [
              FilterChip(
                label: Text(t('favorites')),
                selected: f.favorites,
                onSelected: (v) => setF(f.copyWith(favorites: v)),
              ),
              const SizedBox(width: 8),
              if (vaults.length > 1) ...[
                _MenuChip<String?>(
                  label: f.vaultId == null
                      ? t('all_vaults')
                      : repo?.vaultName(f.vaultId!) ?? '',
                  selected: f.vaultId != null,
                  options: [
                    (null, t('all_vaults')),
                    for (final (v, name) in vaults) (v.vaultId, name),
                  ],
                  onSelected: (id) => setF(
                    f.copyWith(
                      vaultId: id,
                      clearVault: id == null,
                      clearFolder: true,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
              ],
              if (folders.isNotEmpty) ...[
                _MenuChip<FolderNode?>(
                  key: const Key('vault.folder_filter'),
                  label: f.folderId == null
                      ? t('all_folders')
                      : folders
                                .where((x) => x.id == f.folderId)
                                .firstOrNull
                                ?.name ??
                            '',
                  selected: f.folderId != null,
                  options: [
                    (null, t('all_folders')),
                    for (final n in folders)
                      if (f.vaultId == null || n.vaultId == f.vaultId)
                        (n, '${'    ' * n.depth}${n.name}'),
                  ],
                  onSelected: (n) => setF(
                    n == null
                        ? f.copyWith(clearFolder: true)
                        : f.copyWith(
                            folderId: n.id,
                            vaultId: f.vaultId == null ? null : n.vaultId,
                          ),
                  ),
                ),
                const SizedBox(width: 8),
              ],
              if (tags.isNotEmpty) ...[
                _MenuChip<String?>(
                  label: f.tag == null ? t('tags') : '#${f.tag}',
                  selected: f.tag != null,
                  options: [
                    (null, t('all')),
                    for (final tag in tags) (tag, '#$tag'),
                  ],
                  onSelected: (v) =>
                      setF(f.copyWith(tag: v, clearTag: v == null)),
                ),
                const SizedBox(width: 8),
              ],
              Builder(
                builder: (context) {
                  final usedTemplateIds = {
                    for (final vi in ref.watch(itemsProvider(const ItemFilter())))
                      vi.item.template.templateId,
                  };
                  if (usedTemplateIds.length < 2 && f.templateId == null) {
                    return const SizedBox.shrink();
                  }
                  final entries = [
                    for (final tid in usedTemplateIds)
                      (tid, repo?.template(tid)?.title ?? tid),
                  ]..sort((a, b) => a.$2.compareTo(b.$2));
                  final currentLabel = f.templateId == null
                      ? t('all_types')
                      : (repo?.template(f.templateId!)?.title ?? f.templateId!);
                  return Padding(
                    padding: const EdgeInsetsDirectional.only(end: 8),
                    child: _MenuChip<String?>(
                      key: const Key('vault.template_filter'),
                      label: currentLabel,
                      selected: f.templateId != null,
                      options: [
                        (null, t('all_types')),
                        for (final e in entries) e,
                      ],
                      onSelected: (tid) => setF(
                        f.copyWith(templateId: tid, clearTemplate: tid == null),
                      ),
                    ),
                  );
                },
              ),
              _SortChip(
                value: sort,
                onSelected: ref.read(_vaultSortProvider.notifier).set,
              ),
            ],
          ),
        ),
        Expanded(
          child: items.isEmpty
              ? pendingLegacyEmpty
                    ? EmptyState(
                        icon: Symbols.history_rounded,
                        title: t('legacy_empty_title'),
                        message: t('legacy_empty_desc'),
                        action: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            FilledButton.icon(
                              key: const Key('vault.empty_import_v1'),
                              onPressed: () =>
                                  context.go('/settings/migration'),
                              icon: const Icon(Symbols.upgrade_rounded),
                              label: Text(t('import_v1_this_device')),
                            ),
                            const SizedBox(height: 8),
                            TextButton.icon(
                              key: const Key('vault.empty_add'),
                              onPressed: widget.onAdd,
                              icon: const Icon(Symbols.add_rounded),
                              label: Text(t('add_item')),
                            ),
                          ],
                        ),
                      )
                    : EmptyState(
                        icon: f.folderId != null
                            ? Symbols.folder_open_rounded
                            : Symbols.inventory_2_rounded,
                        title: f.query.isNotEmpty
                            ? t('no_results')
                            : f.folderId != null
                            ? t('folder_empty')
                            : t('no_items'),
                        message: blank ? t('no_items_desc') : null,
                        action: blank
                            ? FilledButton.icon(
                                key: const Key('vault.empty_add'),
                                onPressed: widget.onAdd,
                                icon: const Icon(Symbols.add_rounded),
                                label: Text(t('add_item')),
                              )
                            : null,
                      )
              : ListView.builder(
                  itemCount: items.length,
                  padding: EdgeInsets.only(
                    bottom: FloatingTabBar.listInset(context),
                  ),
                  itemBuilder: (context, i) {
                    final vi = items[i];
                    Widget tile = ItemTile(
                      key: ValueKey('item.${vi.item.id}'),
                      item: vi,
                      selected: widget.selected == (vi.vaultId, vi.item.id),
                      checked: widget.selection?.contains(_key(vi)),
                      onTap: () => widget.onOpen(vi),
                      onLongPress: () => widget.onLongPress(vi),
                    );
                    if (phone &&
                        !selecting &&
                        repo?.canWrite(vi.vaultId) == true) {
                      tile = _Swipeable(
                        key: ValueKey('swipe.${vi.item.id}'),
                        favorite: vi.item.favorite,
                        onFavorite: () => ref
                            .read(lisoProvider)
                            .requireValue
                            .items
                            .setFavorite(
                              vi.vaultId,
                              vi.item.id,
                              !vi.item.favorite,
                            ),
                        onTrash: () => _swipeTrash(vi),
                        child: tile,
                      );
                    } else if (!phone && pointerDragsItems && !selecting) {
                      tile = Draggable<VaultItem>(
                        data: vi,
                        dragAnchorStrategy: pointerDragAnchorStrategy,
                        feedback: _DragChip(title: vi.item.title),
                        child: tile,
                      );
                    }
                    return tile;
                  },
                ),
        ),
      ],
    );
  }
}

/// Swipe right to favorite (or unfavorite), left to move to Trash; the row springs back and
/// the list updates.
class _Swipeable extends StatelessWidget {
  const _Swipeable({
    super.key,
    required this.favorite,
    required this.onFavorite,
    required this.onTrash,
    required this.child,
  });
  final bool favorite;
  final Future<void> Function() onFavorite;
  final Future<void> Function() onTrash;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    Widget bg(
      Color color,
      Color fg,
      IconData icon,
      String label,
      Alignment align,
    ) => Container(
      color: color,
      alignment: align,
      padding: const EdgeInsets.symmetric(horizontal: 24),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, color: fg, fill: 1),
          const SizedBox(width: 8),
          Text(
            label,
            style: TextStyle(color: fg, fontWeight: FontWeight.w700),
          ),
        ],
      ),
    );
    return Dismissible(
      key: key!,
      background: bg(
        scheme.primary,
        scheme.onPrimary,
        Symbols.star_rounded,
        favorite ? t('unfavorite') : t('favorite'),
        Alignment.centerLeft,
      ),
      secondaryBackground: bg(
        scheme.error,
        scheme.onError,
        Symbols.delete_rounded,
        t('delete'),
        Alignment.centerRight,
      ),
      dismissThresholds: const {
        DismissDirection.startToEnd: 0.3,
        DismissDirection.endToStart: 0.4,
      },
      confirmDismiss: (d) async {
        if (d == DismissDirection.startToEnd) {
          await onFavorite();
        } else {
          await onTrash();
        }
        return false; // the list itself changes; the row springs back meanwhile
      },
      child: child,
    );
  }
}

class _DragChip extends StatelessWidget {
  const _DragChip({required this.title});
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
            Icon(
              Symbols.drive_file_move_rounded,
              size: 18,
              color: scheme.onPrimaryContainer,
            ),
            const SizedBox(width: 8),
            Text(
              title.isEmpty ? t('untitled') : title,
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

/// "Sort: Name ▾".
class _SortChip extends StatelessWidget {
  const _SortChip({required this.value, required this.onSelected});
  final String value;
  final ValueChanged<String> onSelected;

  static String label(String s) => switch (s) {
    'modified' => t('sort_modified'),
    'created' => t('sort_created'),
    _ => t('sort_name'),
  };

  @override
  Widget build(BuildContext context) => MenuAnchor(
    menuChildren: [
      for (final s in itemSorts)
        MenuItemButton(
          leadingIcon: Icon(
            s == value ? Symbols.check_rounded : null,
            size: 18,
          ),
          onPressed: () => onSelected(s),
          child: Text(label(s)),
        ),
    ],
    builder: (context, ctl, _) => ActionChip(
      key: const Key('vault.sort'),
      avatar: const Icon(Symbols.swap_vert_rounded, size: 18),
      label: Text(label(value)),
      onPressed: () => ctl.isOpen ? ctl.close() : ctl.open(),
    ),
  );
}

class _MenuChip<T> extends StatelessWidget {
  const _MenuChip({
    super.key,
    required this.label,
    required this.selected,
    required this.options,
    required this.onSelected,
  });

  final String label;
  final bool selected;
  final List<(T, String)> options;
  final ValueChanged<T> onSelected;

  @override
  Widget build(BuildContext context) => MenuAnchor(
    menuChildren: [
      for (final (v, l) in options)
        MenuItemButton(onPressed: () => onSelected(v), child: Text(l)),
    ],
    builder: (context, ctl, _) => FilterChip(
      label: Text(label),
      selected: selected,
      onSelected: (_) => ctl.isOpen ? ctl.close() : ctl.open(),
    ),
  );
}

/// Subtitle for an item: the template's primary field when it is not secret.
String itemSubtitle(VaultRepository? repo, ItemRecord i) {
  if (i.protected) return t('protected');
  final tmpl = repo?.templateFor(i);
  // The primary field, then the usual account fields; a value repeating the title (an
  // authenticator's issuer) says nothing.
  for (final key in [?tmpl?.primaryField, 'username', 'account', 'email']) {
    final f = i.fields.where((f) => f.id == key && !f.sensitive).firstOrNull;
    final v = f == null ? null : fieldValue(f);
    if (v is String &&
        v.isNotEmpty &&
        v.trim().toLowerCase() != i.title.trim().toLowerCase()) {
      return v;
    }
  }
  // No username: the website tells logins apart better than the word "Login".
  final url = i.urls.firstOrNull?.url;
  final host = url == null ? null : Uri.tryParse(url)?.host;
  if (host != null && host.isNotEmpty) {
    return host.startsWith('www.') ? host.substring(4) : host;
  }
  return tmpl?.title ?? '';
}

class ItemTile extends ConsumerWidget {
  const ItemTile({
    super.key,
    required this.item,
    required this.onTap,
    this.onLongPress,
    this.selected = false,
    this.checked,
  });
  final VaultItem item;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;
  final bool selected;

  /// In selection mode: whether this row is checked (null when not selecting).
  final bool? checked;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final repo = ref.watch(vaultRepositoryProvider);
    final i = item.item;
    final scheme = Theme.of(context).colorScheme;
    final avatar = ItemAvatar(template: repo?.templateFor(i), title: i.title);
    return ListTile(
      selected: selected || (checked ?? false),
      onTap: onTap,
      onLongPress: onLongPress,
      leading: checked == null
          ? avatar
          : AnimatedSwitcher(
              duration: const Duration(milliseconds: 150),
              child: checked!
                  ? Container(
                      key: const ValueKey('on'),
                      width: 44,
                      height: 44,
                      decoration: BoxDecoration(
                        color: scheme.primary,
                        borderRadius: BorderRadius.circular(14),
                      ),
                      child: Icon(
                        Symbols.check_rounded,
                        color: scheme.onPrimary,
                      ),
                    )
                  : Opacity(
                      key: const ValueKey('off'),
                      opacity: 0.55,
                      child: avatar,
                    ),
            ),
      title: Text(i.title.isEmpty ? t('untitled') : i.title, maxLines: 1),
      subtitle: Text(
        itemSubtitle(repo, i),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (i.protected) const Icon(Symbols.shield_rounded, size: 18),
          if (i.favorite)
            Icon(
              Symbols.star_rounded,
              size: 18,
              color: scheme.primary,
              fill: 1,
            ),
        ],
      ),
    );
  }
}
