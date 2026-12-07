// SPDX-License-Identifier: AGPL-3.0-only
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:liso_contracts/liso_contracts.dart';
import 'package:liso_sdk/liso_sdk.dart';
import 'package:material_ui/material_ui.dart';
import 'package:material_symbols_icons/symbols.dart';

import '../../l10n/l10n.dart';
import '../../state/vault_repository.dart';
import '../../state/providers.dart';
import '../../ui/icons.dart';
import '../../ui/snack.dart';
import '../../ui/theme.dart';
import '../../ui/widgets.dart';
import '../cloud/cloud_plan.dart';
import '../health/guided_rotation.dart';

enum VaultEdit { folder, tags, title, merge, rotate }

typedef VaultKey = (String, String);

class VaultChangeProposal {
  const VaultChangeProposal({
    required this.kind,
    required this.vaultId,
    this.item,
    this.folder,
    this.tags,
    this.title,
    this.duplicates = const [],
    this.merged,
    required this.before,
    required this.after,
  });

  final VaultEdit kind;
  final String vaultId;
  final ItemRecord? item;
  final String? folder;
  final List<String>? tags;
  final String? title;
  final List<ItemRecord> duplicates;
  final ItemRecord? merged;
  final String before;
  final String after;

  Iterable<ItemRecord> get touched sync* {
    if (item case final record?) yield record;
    yield* duplicates;
  }
}

class VaultPlanResult {
  const VaultPlanResult(this.changes, this.folders, this.queue, this.skipped);

  final Map<VaultKey, (ItemRecord before, ItemRecord after)> changes;
  final List<(String, FolderRecord)> folders;
  final List<RotationTarget> queue;
  final int skipped;

  Future<int> undo(VaultRepository repo) =>
      repo.liso.engine.writeBatch((writes, deletes) {
        var skipped = 0;
        final restored = <VaultKey>{};
        for (final MapEntry(key: (vault, id), value: (before, after))
            in changes.entries) {
          if (!repo.canWrite(vault) ||
              !identical(repo.find(vault, id)?.item, after)) {
            skipped++;
            continue;
          }
          restored.add((vault, id));
          writes.add((
            vault,
            patchItem(before, {'updated_at': repo.liso.clock.nowMs()}),
          ));
        }
        for (final (vault, folder) in folders) {
          final liso = repo.liso;
          if (!repo.ready ||
              !repo.canWrite(vault) ||
              !repo.vaults().any((v) => v.$1.vaultId == vault) ||
              !identical(liso.folders.get(vault, folder.id), folder) ||
              liso.folders.list(vault).any((f) => f.parentId == folder.id) ||
              liso.files.list(vault).any((f) => f.folderId == folder.id) ||
              [false, true].any(
                (trashed) => liso.items
                    .list(vaultId: vault, folderId: folder.id, trashed: trashed)
                    .any((v) => !restored.contains((vault, v.item.id))),
              )) {
            skipped++;
            continue;
          }
          deletes.add((vault, folder.id));
        }
        if (skipped > 0) {
          writes.clear();
          deletes.clear();
        }
        return skipped;
      });
}

class VaultPlan {
  VaultPlan(Iterable<VaultChangeProposal> proposals)
    : proposals = List.unmodifiable(proposals);
  final List<VaultChangeProposal> proposals;

  Future<VaultPlanResult> apply(
    VaultRepository repo,
    Set<int> selection, {
    required bool canQueueRotation,
  }) => repo.liso.engine.writeBatch((writes, _) {
    final changes = <VaultKey, (ItemRecord, ItemRecord)>{};
    final folders = <(String, FolderRecord)>[];
    final queue = <RotationTarget>{};
    final reserved = <(String, String), FolderRecord>{};
    var skipped = 0;
    final allowed = repo.vaults().map((v) => v.$1.vaultId).toSet();
    final now = repo.liso.clock.nowMs();

    String folderId(String vault, String name) {
      final key = (vault, name.toLowerCase());
      return reserved.putIfAbsent(key, () {
        final existing = repo
            .folders(vault)
            .where(
              (f) => f.parentId == null && f.nameValue.toLowerCase() == key.$2,
            )
            .firstOrNull;
        if (existing != null) return existing;
        final folder = FolderRecord(
          schema: LisoRecordSchemas.folder,
          id: newUuidV7(clock: repo.liso.clock),
          nameValue: name,
          parentId: null,
          icon: null,
          color: null,
          createdAt: now,
          updatedAt: now,
        );
        folders.add((vault, folder));
        writes.add((vault, folder));
        return folder;
      }).id;
    }

    for (final (index, edit) in proposals.indexed) {
      if (!selection.contains(index)) continue;
      final vault = edit.vaultId;
      final item = edit.item;
      if (!allowed.contains(vault) ||
          !repo.canWrite(vault) ||
          edit.touched.any(
            (snapshot) =>
                snapshot.protected ||
                snapshot.trashedAt != null ||
                !identical(repo.find(vault, snapshot.id)?.item, snapshot),
          )) {
        skipped++;
        continue;
      }
      if (edit.kind == VaultEdit.rotate) {
        final target = (vault, item!.id, null);
        if (canQueueRotation && canRotate(repo, target)) {
          queue.add(target);
        } else {
          skipped++;
        }
        continue;
      }
      if (item == null) {
        folderId(vault, edit.folder!);
        continue;
      }
      final key = (vault, item.id);
      if ((edit.kind == VaultEdit.merge &&
              edit.touched.any((i) => changes.containsKey((vault, i.id)))) ||
          (changes[key]?.$2.trashedAt != null)) {
        skipped++;
        continue;
      }
      final current = changes[key]?.$2 ?? item;
      final next = patchItem(edit.merged ?? current, {
        if (edit.folder case final name?) 'folder_id': folderId(vault, name),
        'tags': ?edit.tags,
        'title': ?edit.title,
        'updated_at': now,
      });
      changes[key] = (item, next);
      for (final duplicate in edit.duplicates) {
        changes[(vault, duplicate.id)] = (
          duplicate,
          patchItem(duplicate, {'trashed_at': now, 'updated_at': now}),
        );
      }
    }
    for (final MapEntry(key: (vault, _), value: (_, after))
        in changes.entries) {
      writes.add((vault, after));
    }
    return VaultPlanResult(changes, folders, queue.toList(), skipped);
  });
}

Future<void> reviewVaultPlan(BuildContext context, VaultPlan plan) =>
    Navigator.of(
      context,
      rootNavigator: true,
    ).push<void>(MaterialPageRoute(builder: (_) => _PlanReview(plan)));

class _PlanReview extends ConsumerStatefulWidget {
  const _PlanReview(this.plan);
  final VaultPlan plan;

  @override
  ConsumerState<_PlanReview> createState() => _PlanReviewState();
}

class _PlanReviewState extends ConsumerState<_PlanReview> {
  final _selected = <int>{};
  VaultPlanResult? _result;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _selected.addAll(List.generate(widget.plan.proposals.length, (i) => i));
  }

  Future<void> _apply() async {
    final repo = ref.read(vaultRepositoryProvider);
    if (repo == null || _busy || _selected.isEmpty) return;
    setState(() => _busy = true);
    try {
      final result = await widget.plan.apply(
        repo,
        _selected,
        canQueueRotation: ref.read(premiumProvider),
      );
      if (mounted) setState(() => _result = result);
    } on Object {
      if (mounted) {
        showSnack(context, t('vault_review_conflict'), kind: SnackKind.error);
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _undo(VaultPlanResult result) async {
    final repo = ref.read(vaultRepositoryProvider);
    if (repo == null || _busy) return;
    setState(() => _busy = true);
    try {
      final skipped = await result.undo(repo);
      if (!mounted) return;
      showSnack(
        context,
        t(skipped == 0 ? 'save_successful' : 'vault_review_conflict'),
        kind: skipped == 0 ? SnackKind.success : SnackKind.error,
      );
      Navigator.of(context).pop();
    } on Object {
      if (mounted) {
        showSnack(context, t('vault_review_conflict'), kind: SnackKind.error);
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _toggleAll() {
    final total = widget.plan.proposals.length;
    setState(() {
      if (_selected.length == total) {
        _selected.clear();
      } else {
        _selected
          ..clear()
          ..addAll(List.generate(total, (i) => i));
      }
    });
  }

  void _toggleIndex(int index) {
    setState(() {
      if (!_selected.remove(index)) {
        _selected.add(index);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final route = ModalRoute.of(context);
    ref.listen(lisoStateProvider, (_, next) {
      if (next != LisoState.unlocked && route != null && route.isActive) {
        route.navigator?.removeRoute(route);
      }
    });
    if (ref.watch(lisoStateProvider) != LisoState.unlocked) {
      return const Scaffold();
    }
    final repo = ref.watch(vaultRepositoryProvider);
    final result = _result;
    final plan = widget.plan;
    final allSelected =
        plan.proposals.isNotEmpty && _selected.length == plan.proposals.length;
    final reduceMotion = MediaQuery.disableAnimationsOf(context);

    return Scaffold(
      appBar: AppBar(
        title: Text(t('vault_review')),
        actions: [
          if (result == null && plan.proposals.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: TextButton(
                onPressed: _busy ? null : _toggleAll,
                child: Text(t(allSelected ? 'clear' : 'select_all')),
              ),
            ),
        ],
      ),
      body: AnimatedSwitcher(
        duration: reduceMotion
            ? Duration.zero
            : const Duration(milliseconds: 280),
        switchInCurve: Curves.easeOutCubic,
        switchOutCurve: Curves.easeInCubic,
        child: result == null
            ? _ReviewBody(
                key: const ValueKey('review'),
                plan: plan,
                repo: repo,
                selected: _selected,
                busy: _busy,
                onToggle: _toggleIndex,
                onApply: _apply,
              )
            : _AppliedBody(
                key: const ValueKey('applied'),
                result: result,
                repo: repo,
                busy: _busy,
                onUndo: () => _undo(result),
                onDone: () => Navigator.of(context).pop(),
                onRotate: () => showGuidedRotation(context, result.queue),
              ),
      ),
    );
  }
}

class _ReviewBody extends StatelessWidget {
  const _ReviewBody({
    super.key,
    required this.plan,
    required this.repo,
    required this.selected,
    required this.busy,
    required this.onToggle,
    required this.onApply,
  });

  final VaultPlan plan;
  final VaultRepository? repo;
  final Set<int> selected;
  final bool busy;
  final ValueChanged<int> onToggle;
  final VoidCallback onApply;

  @override
  Widget build(BuildContext context) {
    if (plan.proposals.isEmpty) {
      return EmptyState(
        icon: Symbols.check_circle_rounded,
        title: t('organizer_no_changes'),
        action: FilledButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(t('done')),
        ),
      );
    }

    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final counts = <VaultEdit, int>{};
    for (final p in plan.proposals) {
      counts[p.kind] = (counts[p.kind] ?? 0) + 1;
    }

    return Column(
      children: [
        Expanded(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 680),
              child: CustomScrollView(
                slivers: [
                  SliverToBoxAdapter(
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
                      child: Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          _CountPill(
                            icon: Symbols.checklist_rounded,
                            label: '${selected.length} / ${plan.proposals.length}',
                            highlighted: selected.isNotEmpty,
                          ),
                          for (final kind in VaultEdit.values)
                            if ((counts[kind] ?? 0) > 0)
                              _CountPill(
                                icon: _editIcon(kind),
                                label: '${_editLabel(kind)} · ${counts[kind]}',
                              ),
                        ],
                      ),
                    ),
                  ),
                  SliverPadding(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 20),
                    sliver: SliverList.separated(
                      itemCount: plan.proposals.length,
                      separatorBuilder: (_, _) => const SizedBox(height: 10),
                      itemBuilder: (context, index) {
                        final edit = plan.proposals[index];
                        return _ProposalCard(
                          edit: edit,
                          repo: repo,
                          selected: selected.contains(index),
                          busy: busy,
                          onTap: () => onToggle(index),
                        );
                      },
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
        _StickyActionBar(
          child: SizedBox(
            width: double.infinity,
            child: FilledButton(
              onPressed: busy || selected.isEmpty ? null : onApply,
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (busy)
                    SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(
                        strokeWidth: 2.2,
                        color: scheme.onPrimary,
                      ),
                    )
                  else
                    const Icon(Symbols.check_rounded, size: 20),
                  const SizedBox(width: 8),
                  Flexible(
                    child: Text(
                      selected.isEmpty
                          ? t('vault_apply_selected')
                          : '${t('vault_apply_selected')} (${selected.length})',
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _ProposalCard extends StatelessWidget {
  const _ProposalCard({
    required this.edit,
    required this.repo,
    required this.selected,
    required this.busy,
    required this.onTap,
  });

  final VaultChangeProposal edit;
  final VaultRepository? repo;
  final bool selected;
  final bool busy;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final item = edit.item;
    final title = item != null
        ? (item.title.trim().isEmpty ? t('untitled') : item.title)
        : (edit.folder ?? '');
    final accent = _editAccent(edit.kind, scheme);

    return AnimatedOpacity(
      duration: const Duration(milliseconds: 160),
      opacity: selected ? 1.0 : 0.62,
      child: Material(
        color: scheme.surfaceContainer,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(20),
          side: BorderSide(
            color: selected
                ? scheme.primary.withValues(alpha: 0.45)
                : scheme.outlineVariant.withValues(alpha: 0.25),
            width: selected ? 1.5 : 1,
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: busy ? null : onTap,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(14, 14, 10, 14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    if (item != null)
                      ItemAvatar(
                        template: repo?.templateFor(item),
                        title: item.title,
                        item: item,
                        vaultId: edit.vaultId,
                        size: 40,
                      )
                    else
                      Container(
                        width: 40,
                        height: 40,
                        decoration: BoxDecoration(
                          color: accent.withValues(alpha: 0.14),
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: Icon(
                          Symbols.create_new_folder_rounded,
                          color: accent,
                          size: 22,
                        ),
                      ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.titleSmall?.copyWith(
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          const SizedBox(height: 4),
                          _KindBadge(kind: edit.kind),
                        ],
                      ),
                    ),
                    Checkbox(
                      value: selected,
                      onChanged: busy ? null : (_) => onTap(),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(6),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 10,
                  ),
                  decoration: BoxDecoration(
                    color: softFill(scheme),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: _ProposalDiff(edit: edit, repo: repo),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _ProposalDiff extends StatelessWidget {
  const _ProposalDiff({required this.edit, required this.repo});

  final VaultChangeProposal edit;
  final VaultRepository? repo;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final muted = theme.textTheme.bodySmall?.copyWith(
      color: scheme.onSurfaceVariant,
    );

    switch (edit.kind) {
      case VaultEdit.folder:
        if (edit.item == null) {
          return Row(
            children: [
              Icon(
                Symbols.add_rounded,
                size: 16,
                color: scheme.primary,
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  edit.folder ?? edit.after,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    fontWeight: FontWeight.w600,
                    color: scheme.onSurface,
                  ),
                ),
              ),
            ],
          );
        }
        final currentFolder = edit.item?.folderId == null
            ? null
            : repo
                  ?.folders(edit.vaultId)
                  .where((f) => f.id == edit.item!.folderId)
                  .firstOrNull
                  ?.nameValue;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (edit.folder case final nextFolder?)
              _DiffArrowRow(
                icon: Symbols.folder_rounded,
                before: currentFolder ?? t('none'),
                after: nextFolder,
                beforeMuted: currentFolder == null,
              ),
            if (edit.tags case final nextTags? when nextTags.isNotEmpty) ...[
              if (edit.folder != null) const SizedBox(height: 8),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Icon(
                    Symbols.sell_rounded,
                    size: 15,
                    color: scheme.onSurfaceVariant,
                  ),
                  for (final tag in nextTags)
                    _TagChip(label: tag, highlighted: true),
                ],
              ),
            ],
          ],
        );

      case VaultEdit.tags:
        final beforeTags = edit.item?.tags ?? const <String>[];
        final afterTags = edit.tags ?? const <String>[];
        final beforeSet = beforeTags.toSet();
        final afterSet = afterTags.toSet();
        final removed = beforeTags.where((t) => !afterSet.contains(t)).toList();
        return Wrap(
          spacing: 6,
          runSpacing: 6,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Icon(
              Symbols.sell_rounded,
              size: 15,
              color: scheme.onSurfaceVariant,
            ),
            if (afterTags.isEmpty && removed.isEmpty)
              Text(t('none'), style: muted)
            else ...[
              for (final tag in removed)
                _TagChip(label: tag, removed: true),
              for (final tag in afterTags)
                _TagChip(label: tag, highlighted: !beforeSet.contains(tag)),
            ],
          ],
        );

      case VaultEdit.title:
        return _DiffArrowRow(
          icon: Symbols.edit_rounded,
          before: edit.before,
          after: edit.after,
          strikeBefore: true,
        );

      case VaultEdit.merge:
        final accent = _editAccent(VaultEdit.merge, scheme);
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Wrap(
              spacing: 8,
              runSpacing: 6,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Icon(Symbols.call_merge_rounded, size: 16, color: accent),
                Text(
                  edit.item?.title ?? edit.after,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 3,
                  ),
                  decoration: BoxDecoration(
                    color: accent.withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Symbols.delete_outline_rounded,
                        size: 13,
                        color: accent,
                      ),
                      const SizedBox(width: 4),
                      Text(
                        '${t('move_to_trash')} (${edit.duplicates.length})',
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: accent,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            if (edit.duplicates.isNotEmpty) ...[
              const SizedBox(height: 6),
              Text(
                edit.duplicates
                    .map((d) => d.title.trim().isEmpty ? t('untitled') : d.title)
                    .join(' · '),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: muted,
              ),
            ],
          ],
        );

      case VaultEdit.rotate:
        return Row(
          children: [
            Icon(
              Symbols.lock_reset_rounded,
              size: 16,
              color: scheme.primary,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                t('guided_rotation'),
                style: theme.textTheme.bodyMedium?.copyWith(
                  fontWeight: FontWeight.w600,
                  color: scheme.onSurface,
                ),
              ),
            ),
          ],
        );
    }
  }
}

class _DiffArrowRow extends StatelessWidget {
  const _DiffArrowRow({
    required this.icon,
    required this.before,
    required this.after,
    this.beforeMuted = false,
    this.strikeBefore = false,
  });

  final IconData icon;
  final String before;
  final String after;
  final bool beforeMuted;
  final bool strikeBefore;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Wrap(
      spacing: 6,
      runSpacing: 6,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        Icon(icon, size: 15, color: scheme.onSurfaceVariant),
        Text(
          before,
          style: theme.textTheme.bodySmall?.copyWith(
            color: beforeMuted
                ? scheme.onSurfaceVariant.withValues(alpha: 0.7)
                : scheme.onSurfaceVariant,
            decoration: strikeBefore ? TextDecoration.lineThrough : null,
            decorationColor: scheme.onSurfaceVariant.withValues(alpha: 0.6),
          ),
        ),
        Icon(
          Symbols.arrow_forward_rounded,
          size: 14,
          color: scheme.primary,
        ),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
          decoration: BoxDecoration(
            color: scheme.primary.withValues(alpha: 0.14),
            borderRadius: BorderRadius.circular(8),
          ),
          child: Text(
            after,
            style: theme.textTheme.bodySmall?.copyWith(
              color: scheme.primary,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
      ],
    );
  }
}

class _AppliedBody extends StatelessWidget {
  const _AppliedBody({
    super.key,
    required this.result,
    required this.repo,
    required this.busy,
    required this.onUndo,
    required this.onDone,
    required this.onRotate,
  });

  final VaultPlanResult result;
  final VaultRepository? repo;
  final bool busy;
  final VoidCallback onUndo;
  final VoidCallback onDone;
  final VoidCallback onRotate;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final appliedCount = result.changes.length + result.folders.length;
    final hasUndo = appliedCount > 0;
    final hasQueue = result.queue.isNotEmpty;
    final hasConflict = result.skipped > 0;
    final allSkipped = appliedCount == 0 && !hasQueue && hasConflict;
    final reduceMotion = MediaQuery.disableAnimationsOf(context);

    final Color heroColor;
    final IconData heroIcon;
    if (allSkipped) {
      heroColor = scheme.error;
      heroIcon = Symbols.error_rounded;
    } else if (hasConflict) {
      heroColor = scheme.tertiary;
      heroIcon = Symbols.warning_rounded;
    } else {
      heroColor = scheme.primary;
      heroIcon = Symbols.check_circle_rounded;
    }

    return Column(
      children: [
        Expanded(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 680),
              child: ListView(
                padding: const EdgeInsets.fromLTRB(16, 28, 16, 24),
                children: [
                  Center(
                    child: TweenAnimationBuilder<double>(
                      tween: Tween(begin: reduceMotion ? 1.0 : 0.8, end: 1.0),
                      duration: reduceMotion
                          ? Duration.zero
                          : const Duration(milliseconds: 360),
                      curve: Curves.easeOutBack,
                      builder: (context, scale, child) =>
                          Transform.scale(scale: scale, child: child),
                      child: Container(
                        width: 88,
                        height: 88,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          gradient: LinearGradient(
                            colors: [
                              heroColor.withValues(alpha: 0.24),
                              heroColor.withValues(alpha: 0.06),
                            ],
                            begin: Alignment.topLeft,
                            end: Alignment.bottomRight,
                          ),
                        ),
                        child: Icon(
                          heroIcon,
                          size: 44,
                          color: heroColor,
                          fill: 1,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 20),
                  Text(
                    allSkipped ? t('vault_review') : t('save_successful'),
                    style: theme.textTheme.headlineSmall,
                    textAlign: TextAlign.center,
                  ),
                  const SizedBox(height: 6),
                  Text(
                    t('vault_review_applied', args: {'n': '$appliedCount'}),
                    style: theme.textTheme.bodyLarge?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                    textAlign: TextAlign.center,
                  ),
                  if (hasConflict) ...[
                    const SizedBox(height: 20),
                    Container(
                      padding: const EdgeInsets.all(14),
                      decoration: BoxDecoration(
                        color: scheme.errorContainer.withValues(alpha: 0.45),
                        borderRadius: BorderRadius.circular(16),
                        border: Border.all(
                          color: scheme.error.withValues(alpha: 0.25),
                        ),
                      ),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Icon(
                            Symbols.warning_rounded,
                            color: scheme.error,
                            size: 20,
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Text(
                              t('vault_review_conflict'),
                              style: theme.textTheme.bodyMedium?.copyWith(
                                color: scheme.onSurface,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                  if (result.folders.isNotEmpty) ...[
                    const SizedBox(height: 24),
                    _AppliedSectionCard(
                      icon: Symbols.create_new_folder_rounded,
                      title: t('folders'),
                      count: result.folders.length,
                      child: Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          for (final (_, folder) in result.folders)
                            _TagChip(
                              label: folder.nameValue,
                              icon: Symbols.folder_rounded,
                              highlighted: true,
                            ),
                        ],
                      ),
                    ),
                  ],
                  if (result.changes.isNotEmpty) ...[
                    const SizedBox(height: 16),
                    _AppliedSectionCard(
                      icon: Symbols.task_alt_rounded,
                      title: t('vault_review_applied', args: {
                        'n': '${result.changes.length}',
                      }),
                      count: result.changes.length,
                      padding: const EdgeInsets.symmetric(vertical: 6),
                      child: Column(
                        children: [
                          for (final MapEntry(
                                key: (vaultId, _),
                                value: (before, after),
                              )
                              in result.changes.entries)
                            _AppliedItemRow(
                              vaultId: vaultId,
                              before: before,
                              after: after,
                              repo: repo,
                            ),
                        ],
                      ),
                    ),
                  ],
                  if (hasQueue) ...[
                    const SizedBox(height: 16),
                    _AppliedSectionCard(
                      icon: Symbols.lock_reset_rounded,
                      title: t('guided_rotation'),
                      count: result.queue.length,
                      child: Text(
                        t('rotation_site_first'),
                        style: theme.textTheme.bodyMedium?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
        _StickyActionBar(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (hasQueue) ...[
                SizedBox(
                  width: double.infinity,
                  child: FilledButton.icon(
                    onPressed: busy ? null : onRotate,
                    icon: const Icon(Symbols.lock_reset_rounded, size: 20),
                    label: Text(
                      '${t('guided_rotation')} (${result.queue.length})',
                    ),
                  ),
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    if (hasUndo) ...[
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed: busy ? null : onUndo,
                          icon: _undoIcon(busy, scheme),
                          label: Text(t('undo')),
                        ),
                      ),
                      const SizedBox(width: 12),
                    ],
                    Expanded(
                      child: OutlinedButton(
                        onPressed: busy ? null : onDone,
                        child: Text(t('done')),
                      ),
                    ),
                  ],
                ),
              ] else
                Row(
                  children: [
                    if (hasUndo) ...[
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed: busy ? null : onUndo,
                          icon: _undoIcon(busy, scheme),
                          label: Text(t('undo')),
                        ),
                      ),
                      const SizedBox(width: 12),
                    ],
                    Expanded(
                      flex: hasUndo ? 2 : 1,
                      child: FilledButton.icon(
                        onPressed: busy ? null : onDone,
                        icon: const Icon(Symbols.check_rounded, size: 20),
                        label: Text(t('done')),
                      ),
                    ),
                  ],
                ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _undoIcon(bool busy, ColorScheme scheme) => busy
      ? SizedBox(
          width: 16,
          height: 16,
          child: CircularProgressIndicator(
            strokeWidth: 2,
            color: scheme.onSurfaceVariant,
          ),
        )
      : const Icon(Symbols.undo_rounded, size: 18);
}

class _AppliedSectionCard extends StatelessWidget {
  const _AppliedSectionCard({
    required this.icon,
    required this.title,
    required this.count,
    required this.child,
    this.padding = const EdgeInsets.fromLTRB(16, 4, 16, 16),
  });

  final IconData icon;
  final String title;
  final int count;
  final Widget child;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 10),
            child: Row(
              children: [
                Icon(icon, size: 18, color: scheme.primary),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    title,
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 3,
                  ),
                  decoration: BoxDecoration(
                    color: scheme.primary.withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Text(
                    '$count',
                    style: theme.textTheme.labelMedium?.copyWith(
                      color: scheme.primary,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ],
            ),
          ),
          Padding(padding: padding, child: child),
        ],
      ),
    );
  }
}

class _AppliedItemRow extends StatelessWidget {
  const _AppliedItemRow({
    required this.vaultId,
    required this.before,
    required this.after,
    required this.repo,
  });

  final String vaultId;
  final ItemRecord before;
  final ItemRecord after;
  final VaultRepository? repo;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final trashed = after.trashedAt != null && before.trashedAt == null;
    final folderChanged = after.folderId != before.folderId;
    final folderName = folderChanged && after.folderId != null
        ? repo
              ?.folders(vaultId)
              .where((f) => f.id == after.folderId)
              .firstOrNull
              ?.nameValue
        : null;
    final titleChanged = after.title != before.title;
    final tagsChanged =
        after.tags.length != before.tags.length ||
        !after.tags.toSet().containsAll(before.tags);

    final summaryParts = <String>[
      if (trashed) t('move_to_trash'),
      if (titleChanged) after.title,
      ?folderName,
      if (tagsChanged && after.tags.isNotEmpty) after.tags.join(', '),
    ];

    final displayTitle = after.title.trim().isEmpty
        ? t('untitled')
        : after.title;

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      child: Row(
        children: [
          ItemAvatar(
            template: repo?.templateFor(after),
            title: after.title,
            item: after,
            vaultId: vaultId,
            size: 36,
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  displayTitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    fontWeight: FontWeight.w600,
                    decoration: trashed ? TextDecoration.lineThrough : null,
                    color: trashed
                        ? scheme.onSurfaceVariant
                        : scheme.onSurface,
                  ),
                ),
                if (summaryParts.isNotEmpty) ...[
                  const SizedBox(height: 2),
                  Text(
                    summaryParts.join(' · '),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: trashed ? scheme.error : scheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(width: 8),
          Icon(
            trashed ? Symbols.delete_outline_rounded : Symbols.check_rounded,
            size: 18,
            color: trashed ? scheme.error : scheme.primary,
          ),
        ],
      ),
    );
  }
}

class _StickyActionBar extends StatelessWidget {
  const _StickyActionBar({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final bottom = MediaQuery.viewPaddingOf(context).bottom;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: scheme.surface,
        border: Border(
          top: BorderSide(
            color: scheme.outlineVariant.withValues(alpha: 0.22),
          ),
        ),
      ),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 680),
          child: Padding(
            padding: EdgeInsets.fromLTRB(16, 12, 16, bottom + 12),
            child: child,
          ),
        ),
      ),
    );
  }
}

class _CountPill extends StatelessWidget {
  const _CountPill({
    required this.icon,
    required this.label,
    this.highlighted = false,
  });

  final IconData icon;
  final String label;
  final bool highlighted;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: highlighted
            ? scheme.primary.withValues(alpha: 0.14)
            : softFill(scheme),
        borderRadius: BorderRadius.circular(999),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            icon,
            size: 15,
            color: highlighted ? scheme.primary : scheme.onSurfaceVariant,
          ),
          const SizedBox(width: 6),
          Text(
            label,
            style: theme.textTheme.labelMedium?.copyWith(
              color: highlighted ? scheme.primary : scheme.onSurfaceVariant,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }
}

class _KindBadge extends StatelessWidget {
  const _KindBadge({required this.kind});

  final VaultEdit kind;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final accent = _editAccent(kind, scheme);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(
        color: accent.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(999),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(_editIcon(kind), size: 13, color: accent),
          const SizedBox(width: 4),
          Text(
            _editLabel(kind),
            style: theme.textTheme.labelSmall?.copyWith(
              color: accent,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }
}

class _TagChip extends StatelessWidget {
  const _TagChip({
    required this.label,
    this.icon,
    this.highlighted = false,
    this.removed = false,
  });

  final String label;
  final IconData? icon;
  final bool highlighted;
  final bool removed;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final bg = removed
        ? scheme.error.withValues(alpha: 0.12)
        : highlighted
        ? scheme.primary.withValues(alpha: 0.14)
        : scheme.surfaceContainerHighest.withValues(alpha: 0.7);
    final fg = removed
        ? scheme.error
        : highlighted
        ? scheme.primary
        : scheme.onSurfaceVariant;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            Icon(icon, size: 13, color: fg),
            const SizedBox(width: 4),
          ],
          Text(
            label,
            style: theme.textTheme.labelSmall?.copyWith(
              color: fg,
              fontWeight: FontWeight.w600,
              decoration: removed ? TextDecoration.lineThrough : null,
            ),
          ),
        ],
      ),
    );
  }
}

IconData _editIcon(VaultEdit kind) => switch (kind) {
  VaultEdit.folder => Symbols.folder_rounded,
  VaultEdit.tags => Symbols.sell_rounded,
  VaultEdit.title => Symbols.edit_rounded,
  VaultEdit.merge => Symbols.call_merge_rounded,
  VaultEdit.rotate => Symbols.lock_reset_rounded,
};

String _editLabel(VaultEdit kind) => switch (kind) {
  VaultEdit.folder => t('folder'),
  VaultEdit.tags => t('tags'),
  VaultEdit.title => t('title'),
  VaultEdit.merge => t('cleanup_duplicates'),
  VaultEdit.rotate => t('guided_rotation'),
};

Color _editAccent(VaultEdit kind, ColorScheme scheme) => switch (kind) {
  VaultEdit.folder => scheme.primary,
  VaultEdit.tags => scheme.secondary,
  VaultEdit.title => scheme.primary,
  VaultEdit.merge => scheme.tertiary,
  VaultEdit.rotate => scheme.primary,
};
