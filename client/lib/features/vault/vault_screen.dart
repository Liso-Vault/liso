// SPDX-License-Identifier: AGPL-3.0-only
import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform;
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
import '../../ui/edge_fade.dart';
import '../../ui/icons.dart';
import '../../ui/list_header.dart';
import '../../ui/widgets.dart';
import '../../ui/floating_tab_bar.dart';
import '../../ui/snack.dart';
import '../agents/remote_approvals_widgets.dart';
import '../cloud/trial_banner.dart';
import '../cloud/upsell.dart' show UpsellHost;
import '../emergency/emergency_screen.dart';
import '../film/film_entry.dart';
import '../migration/legacy_banner.dart';
import '../migration/legacy_detect.dart';
import '../settings/rotate_phrase.dart';
import '../shell/sidebar.dart' show pointerDragsItems;
import 'folder_actions.dart';
import '../shell/adaptive_shell.dart';
import '../shell/command_palette.dart';
import 'item_detail_screen.dart';
import 'template_picker.dart';
import 'vault_state.dart';
import '../move/follow.dart' show MovedBanner;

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
    // Preselect the filtered vault only if the user can write to it (viewer vaults would
    // fail on save while the editor's dropdown showed a different vault).
    final writable =
        f.vaultId != null &&
        ref.read(vaultRepositoryProvider)?.canWrite(f.vaultId!) == true;
    final vault = writable ? '&vault=${f.vaultId}' : '';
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
                try {
                  for (final v in picked) {
                    await liso.items.restore(v.vaultId, v.item.id);
                  }
                } on Object catch (e) {
                  // e.g. the vault locked while the snack was still up
                  if (mounted) showError(context, e);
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
      child: PrimaryScrollController(
        // iOS status-bar taps scroll the same list the tab's reselect does.
        controller: TabReselect.controllerFor(ShellBranch.vault),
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
                      icon: Icon(
                        Symbols.star_rounded,
                        fill: allFavorite ? 1 : 0,
                      ),
                      onPressed: count == 0
                          ? null
                          : () => _bulk('favorite', items),
                    ),
                    IconButton(
                      key: const Key('select.folder'),
                      tooltip: t('move_to_folder'),
                      icon: const Icon(Symbols.drive_file_move_rounded),
                      onPressed: count == 0
                          ? null
                          : () => _bulk('folder', items),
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
                      onPressed: count == 0
                          ? null
                          : () => _bulk('trash', items),
                    ),
                    const SizedBox(width: 8),
                  ],
                )
              : AppBar(
                  title: isPhoneLayout(context)
                      ? Row(
                          key: const Key('vault.brand_title'),
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const LisoLogo(size: 28),
                            const SizedBox(width: 10),
                            Text(t('app_name')),
                          ],
                        )
                      : Text(_title(f)),
                  actions: const [ShellActions()],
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

  /// The one-time swipe hint has been handed to the first row (this session).
  bool _swipeHintClaimed = false;

  /// Whether the first row should play the one-time swipe hint: phones with touch (iOS and
  /// Android, where rows swipe), not while selecting, once per device.
  bool _wantsSwipeHint(bool phone, bool selecting) {
    if (_swipeHintClaimed || !phone || selecting) return false;
    final touch =
        defaultTargetPlatform == TargetPlatform.iOS ||
        defaultTargetPlatform == TargetPlatform.android;
    return touch && !ref.read(prefsProvider).swipeHintShown;
  }

  void _swipeHintDone() {
    _swipeHintClaimed = true;
    ref.read(prefsProvider).swipeHintShown = true;
  }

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
        onAction: () async {
          try {
            await liso.items.restore(vi.vaultId, vi.item.id);
          } on Object catch (e) {
            if (mounted) showError(context, e);
          }
        },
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
    return CustomScrollView(
      controller: TabReselect.controllerFor(ShellBranch.vault),
      slivers: [
        if (!selecting)
          const SliverToBoxAdapter(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                MovedBanner(),
                LegacyMigrationBanner(),
                TrialEndingBanner(),
                UpsellHost(),
                EmergencyRequestBanner(),
                PhraseUnconfirmedBanner(),
                AgentApproverPhoneCard(), // phones, once (O3)
              ],
            ),
          ),
        SliverFloatingHeader(
          snapMode: FloatingHeaderSnapMode.overlay,
          child: Material(
            color: Theme.of(context).scaffoldBackgroundColor,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                ListSearchField(
                  fieldKey: const Key('vault.search'),
                  controller: _search,
                  query: f.query,
                  hintText: t('search_items'),
                  onChanged: (v) => setF(f.copyWith(query: v)),
                  onClear: () {
                    _search.clear();
                    setF(f.copyWith(query: ''));
                  },
                ),
                SizedBox(
                  height: 48,
                  child: EdgeFade(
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
                        // A chip stays visible while its filter is set, even if the vault, folder or tag
                        // it points at is gone, so the user can always clear it.
                        if (vaults.length > 1 || f.vaultId != null) ...[
                          FilterMenuChip<String?>(
                            label: f.vaultId == null
                                ? t('all_vaults')
                                : repo?.vaultName(f.vaultId!) ??
                                      t('all_vaults'),
                            selected: f.vaultId != null,
                            currentValue: f.vaultId,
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
                        if (folders.isNotEmpty || f.folderId != null) ...[
                          FilterMenuChip<String?>(
                            key: const Key('vault.folder_filter'),
                            label: f.folderId == null
                                ? t('all_folders')
                                : folders
                                          .where((x) => x.id == f.folderId)
                                          .firstOrNull
                                          ?.name ??
                                      t('all_folders'),
                            selected: f.folderId != null,
                            currentValue: f.folderId,
                            options: [
                              (null, t('all_folders')),
                              for (final n in folders)
                                if (f.vaultId == null || n.vaultId == f.vaultId)
                                  (n.id, '${'    ' * n.depth}${n.name}'),
                            ],
                            onSelected: (id) {
                              final n = id == null
                                  ? null
                                  : folders
                                        .where((x) => x.id == id)
                                        .firstOrNull;
                              setF(
                                n == null
                                    ? f.copyWith(clearFolder: true)
                                    : f.copyWith(
                                        folderId: n.id,
                                        vaultId: f.vaultId == null
                                            ? null
                                            : n.vaultId,
                                      ),
                              );
                            },
                          ),
                          const SizedBox(width: 8),
                        ],
                        if (tags.isNotEmpty || f.tag != null) ...[
                          FilterMenuChip<String?>(
                            label: f.tag == null ? t('tags') : '#${f.tag}',
                            selected: f.tag != null,
                            currentValue: f.tag,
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
                              for (final vi in ref.watch(
                                itemsProvider(const ItemFilter()),
                              ))
                                vi.item.template.templateId,
                            };
                            if (usedTemplateIds.length < 2 &&
                                f.templateId == null) {
                              return const SizedBox.shrink();
                            }
                            final entries = [
                              for (final tid in usedTemplateIds)
                                (tid, repo?.template(tid)?.title ?? tid),
                            ]..sort((a, b) => a.$2.compareTo(b.$2));
                            final currentLabel = f.templateId == null
                                ? t('all_types')
                                : (repo?.template(f.templateId!)?.title ??
                                      f.templateId!);
                            return FilterMenuChip<String?>(
                              key: const Key('vault.template_filter'),
                              label: currentLabel,
                              selected: f.templateId != null,
                              currentValue: f.templateId,
                              options: [
                                (null, t('all_types')),
                                for (final e in entries) e,
                              ],
                              onSelected: (tid) => setF(
                                f.copyWith(
                                  templateId: tid,
                                  clearTemplate: tid == null,
                                ),
                              ),
                            );
                          },
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
        if (!(items.isEmpty && blank))
          PinnedHeaderSliver(
            child: ListMetaBar(
              countKey: const Key('vault.count'),
              countLabel: tp('items_count', items.length),
              sort: SortMenuButton<String>(
                buttonKey: const Key('vault.sort'),
                value: sort,
                options: [
                  for (final s in itemSorts) (s, _vaultSortLabel(s)),
                ],
                onSelected: ref.read(_vaultSortProvider.notifier).set,
              ),
              trailing: [
                if (!selecting && (items.isNotEmpty || phone))
                  _VaultToolsMenu(
                    hasItems: items.isNotEmpty,
                    showPalette: phone,
                    onSelect: widget.onSelectMode,
                    onCleanup: () => context.push('/vault/cleanup'),
                    onPalette: () => showCommandPalette(context, ref),
                  ),
              ],
            ),
          ),
        if (items.isEmpty)
          SliverFillRemaining(
            hasScrollBody: false,
            child: pendingLegacyEmpty
                ? EmptyState(
                    icon: Symbols.history_rounded,
                    title: t('legacy_empty_title'),
                    message: t('legacy_empty_desc'),
                    action: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        FilledButton.icon(
                          key: const Key('vault.empty_import_v1'),
                          onPressed: () => context.go('/settings/migration'),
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
                        ? Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              FilledButton.icon(
                                key: const Key('vault.empty_add'),
                                onPressed: widget.onAdd,
                                icon: const Icon(Symbols.add_rounded),
                                label: Text(t('add_item')),
                              ),
                              // New users: the intro film, until watched or dismissed.
                              if (f.vaultId == null) const FilmTourCard(),
                            ],
                          )
                        : null,
                  ),
          )
        else
          SliverPadding(
            padding: EdgeInsets.only(bottom: FloatingTabBar.listInset(context)),
            sliver: SliverList.builder(
              itemCount: items.length,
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
                if (phone && !selecting && repo?.canWrite(vi.vaultId) == true) {
                  tile = _Swipeable(
                    key: ValueKey('swipe.${vi.item.id}'),
                    hint: i == 0 && _wantsSwipeHint(phone, selecting),
                    onHintDone: _swipeHintDone,
                    favorite: vi.item.favorite,
                    onFavorite: () => ref
                        .read(lisoProvider)
                        .requireValue
                        .items
                        .setFavorite(vi.vaultId, vi.item.id, !vi.item.favorite),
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
/// the list updates. With [hint] the row plays the one-time swipe hint: it slides a little to
/// show the favorite action, then the trash action, then settles ([onHintDone] marks it shown).
class _Swipeable extends StatefulWidget {
  const _Swipeable({
    super.key,
    required this.favorite,
    required this.onFavorite,
    required this.onTrash,
    required this.child,
    this.hint = false,
    this.onHintDone,
  });
  final bool favorite;
  final Future<void> Function() onFavorite;
  final Future<void> Function() onTrash;
  final Widget child;
  final bool hint;
  final VoidCallback? onHintDone;

  @override
  State<_Swipeable> createState() => _SwipeableState();
}

class _SwipeableState extends State<_Swipeable>
    with SingleTickerProviderStateMixin {
  /// How far the hint slides the row (logical pixels).
  static const double _peek = 72;

  AnimationController? _hint;
  bool _hintScheduled = false;

  /// Row offset over the hint, as a fraction of [_peek]: wait for the list to settle, peek the
  /// favorite side (+), back, peek the trash side (-), back. Weights are milliseconds.
  static final Animatable<double> _path = TweenSequence<double>([
    TweenSequenceItem(tween: ConstantTween(0), weight: 350),
    TweenSequenceItem(
      tween: Tween(
        begin: 0.0,
        end: 1.0,
      ).chain(CurveTween(curve: Curves.easeOutCubic)),
      weight: 180,
    ),
    TweenSequenceItem(tween: ConstantTween(1), weight: 120),
    TweenSequenceItem(
      tween: Tween(
        begin: 1.0,
        end: 0.0,
      ).chain(CurveTween(curve: Curves.easeInOutCubic)),
      weight: 150,
    ),
    TweenSequenceItem(
      tween: Tween(
        begin: 0.0,
        end: -1.0,
      ).chain(CurveTween(curve: Curves.easeOutCubic)),
      weight: 180,
    ),
    TweenSequenceItem(tween: ConstantTween(-1), weight: 120),
    TweenSequenceItem(
      tween: Tween(
        begin: -1.0,
        end: 0.0,
      ).chain(CurveTween(curve: Curves.easeInOutCubic)),
      weight: 150,
    ),
  ]);

  @override
  void initState() {
    super.initState();
    if (widget.hint) _scheduleHint();
  }

  @override
  void didUpdateWidget(_Swipeable old) {
    super.didUpdateWidget(old);
    if (widget.hint && !old.hint) _scheduleHint();
  }

  void _scheduleHint() {
    if (_hintScheduled) return;
    _hintScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      widget.onHintDone?.call();
      // Reduced motion: no hint, but don't offer it again either.
      if (MediaQuery.disableAnimationsOf(context)) return;
      setState(() {
        _hint = AnimationController(
          vsync: this,
          duration: const Duration(milliseconds: 1250),
        )..forward();
      });
    });
  }

  @override
  void dispose() {
    _hint?.dispose();
    super.dispose();
  }

  Widget _bg(
    Color color,
    Color fg,
    IconData icon,
    String label,
    AlignmentGeometry align,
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

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final favoriteBg = _bg(
      scheme.primary,
      scheme.onPrimary,
      Symbols.star_rounded,
      widget.favorite ? t('unfavorite') : t('favorite'),
      AlignmentDirectional.centerStart,
    );
    final trashBg = _bg(
      scheme.error,
      scheme.onError,
      Symbols.delete_rounded,
      t('delete'),
      AlignmentDirectional.centerEnd,
    );
    final hint = _hint;
    Widget child = widget.child;
    if (hint != null) {
      // While the hint lives, the row gets an opaque surface (ink still draws on it) and slides
      // over the action backgrounds, like a real swipe.
      final rtl = Directionality.of(context) == TextDirection.rtl;
      final row = Material(
        color: Theme.of(context).scaffoldBackgroundColor,
        child: widget.child,
      );
      child = AnimatedBuilder(
        animation: hint,
        child: row,
        builder: (context, row) {
          final v = _path.evaluate(hint);
          return Stack(
            children: [
              if (v != 0)
                Positioned.fill(
                  child: ExcludeSemantics(child: v > 0 ? favoriteBg : trashBg),
                ),
              Transform.translate(
                offset: Offset((rtl ? -v : v) * _peek, 0),
                child: row,
              ),
            ],
          );
        },
      );
    }
    return Dismissible(
      key: widget.key!,
      background: favoriteBg,
      secondaryBackground: trashBg,
      dismissThresholds: const {
        DismissDirection.startToEnd: 0.3,
        DismissDirection.endToStart: 0.4,
      },
      confirmDismiss: (d) async {
        if (d == DismissDirection.startToEnd) {
          try {
            await widget.onFavorite();
          } on Object catch (e) {
            if (context.mounted) showError(context, e);
          }
        } else {
          await widget.onTrash();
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

String _vaultSortLabel(String s) => switch (s) {
  'modified' => t('sort_modified'),
  'created' => t('sort_created'),
  _ => t('sort_name'),
};

/// Overflow menu in Vault's [ListMetaBar] for list-level tools (Select, Smart Cleanup,
/// and Command Palette on phones) so the AppBar stays clean and identical across tabs.
class _VaultToolsMenu extends StatelessWidget {
  const _VaultToolsMenu({
    required this.hasItems,
    required this.showPalette,
    required this.onSelect,
    required this.onCleanup,
    required this.onPalette,
  });

  final bool hasItems;
  final bool showPalette;
  final VoidCallback onSelect;
  final VoidCallback onCleanup;
  final VoidCallback onPalette;

  @override
  Widget build(BuildContext context) => MenuAnchor(
    menuChildren: [
      if (hasItems) ...[
        MenuItemButton(
          key: const Key('vault.select'),
          leadingIcon: const Icon(Symbols.checklist_rounded, size: 20),
          onPressed: onSelect,
          child: Text(t('select')),
        ),
        MenuItemButton(
          key: const Key('vault.cleanup'),
          leadingIcon: const Icon(Symbols.fact_check_rounded, size: 20),
          onPressed: onCleanup,
          child: Text(t('smart_cleanup')),
        ),
      ],
      if (showPalette)
        MenuItemButton(
          key: const Key('vault.palette'),
          leadingIcon: const Icon(Symbols.search_rounded, size: 20),
          onPressed: onPalette,
          child: Text(t('command_palette')),
        ),
    ],
    builder: (context, ctl, _) => CompactBarIconButton(
      key: const Key('vault.more'),
      tooltip: t('more_options'),
      icon: Symbols.more_vert_rounded,
      onPressed: () => ctl.isOpen ? ctl.close() : ctl.open(),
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
    final avatar = ItemAvatar(
      template: repo?.templateFor(i),
      title: i.title,
      item: i,
      vaultId: item.vaultId,
    );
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
