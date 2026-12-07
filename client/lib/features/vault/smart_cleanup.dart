// SPDX-License-Identifier: AGPL-3.0-only
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:liso_contracts/liso_contracts.dart';
import 'package:liso_packs/liso_packs.dart';
import 'package:liso_sdk/liso_sdk.dart';
import 'package:material_ui/material_ui.dart';
import 'package:material_symbols_icons/symbols.dart';

import '../../l10n/l10n.dart';
import '../../state/providers.dart';
import '../../state/vault_repository.dart';
import '../../ui/insets.dart';
import 'vault_plan.dart';

Iterable<Uri> itemWebUrls(ItemRecord item) sync* {
  for (final value in [
    ...item.urls.map((u) => u.url),
    for (final f in item.fields)
      if (f.type == 'url' && fieldValue(f) is String) fieldValue(f)! as String,
  ]) {
    final uri = Uri.tryParse(value);
    if (uri != null &&
        uri.userInfo.isEmpty &&
        uri.hasAuthority &&
        (uri.scheme == 'https' || uri.scheme == 'http')) {
      yield uri;
    }
  }
}

Set<String> itemDomains(ItemRecord item) => {
  for (final uri in itemWebUrls(item)) ?Psl.registrableDomain(uri.host),
};

String itemUsername(ItemRecord item) =>
    item.fields
        .where((f) => f.type == 'username' || f.id == 'username')
        .map(fieldValue)
        .whereType<String>()
        .firstOrNull ??
    '';

VaultPlan autoOrganize(VaultRepository repo, DomainMatcher matcher) {
  return VaultPlan(
    repo
        .items(const ItemFilter())
        .where((v) => repo.canWrite(v.vaultId))
        .expand((v) {
          final item = v.item;
          if (item.protected ||
              (item.folderId != null && item.tags.isNotEmpty) ||
              !item.fields.any((f) => f.type == 'password')) {
            return <VaultChangeProposal>[];
          }
          final categories = itemDomains(item)
              .map(matcher.domainCategoryFor)
              .nonNulls
              .toList();
          if (categories.isEmpty ||
              categories.any((c) => c.folder != categories.first.folder)) {
            return <VaultChangeProposal>[];
          }
          final rule = categories.first;
          final folder = item.folderId == null ? rule.folder : null;
          final tags = item.tags.isEmpty && rule.tags.isNotEmpty
              ? rule.tags
              : null;
          if (folder == null && tags == null) {
            return <VaultChangeProposal>[];
          }
          return [
            VaultChangeProposal(
              kind: VaultEdit.folder,
              vaultId: v.vaultId,
              item: item,
              folder: folder,
              tags: tags,
              before: [
                if (folder != null) t('folder'),
                if (tags != null) t('tags'),
              ].join(' · '),
              after: [?folder, ...?tags].join(' · '),
            ),
          ];
        }),
  );
}

bool _empty(Object? value) =>
    value == null || value == '' || (value is List && value.isEmpty);

/// Builds a merge only if every conflicting value can be preserved. Files and
/// identity-bound passkeys stay in their original records.
ItemRecord? mergeDuplicates(ItemRecord primary, List<ItemRecord> duplicates) {
  final fields = {for (final f in primary.fields) f.id: f};
  final apps = primary.appIds.toSet();
  final seenUrls = {
    for (final u in primary.urls) jsonEncode(u.toJson()): u.toJson(),
  };
  final notes = <String>{if (primary.notes.isNotEmpty) primary.notes};
  final tags = primary.tags.toSet();
  final history = {
    for (final h in primary.passwordHistory) jsonEncode(h.toJson()): h.toJson(),
  };
  var favorite = primary.favorite;
  for (final item in [primary, ...duplicates]) {
    if (item.template.packId != primary.template.packId ||
        item.template.templateId != primary.template.templateId ||
        item.attachments.isNotEmpty ||
        item.legacy != null ||
        (item.conflicts?.isNotEmpty ?? false) ||
        item.fields.any(
          (f) =>
              (f.type == 'passkey' || f.type == 'file') &&
              !_empty(fieldValue(f)),
        )) {
      return null;
    }
  }
  for (final item in duplicates) {
    if (item.notes.isNotEmpty) notes.add(item.notes);
    favorite |= item.favorite;
    tags.addAll(item.tags);
    apps.addAll(item.appIds);
    for (final url in item.urls) {
      seenUrls[jsonEncode(url.toJson())] = url.toJson();
    }
    for (final h in item.passwordHistory) {
      history[jsonEncode(h.toJson())] = h.toJson();
    }
    for (final f in item.fields) {
      final current = fields[f.id];
      if (current == null) {
        fields[f.id] = f;
        continue;
      }
      if (current.type != f.type) return null;
      final value = fieldValue(f);
      final existing = fieldValue(current);
      if (_empty(value) || jsonEncode(existing) == jsonEncode(value)) continue;
      if (_empty(existing)) {
        fields[f.id] = f;
      } else if (f.type == 'password' && value is String) {
        final previous = PasswordHistoryEntry(
          value: value,
          fieldId: f.id,
          changedAt: item.updatedAt,
        ).toJson();
        history[jsonEncode(previous)] = previous;
      } else {
        return null;
      }
    }
  }
  if (history.length > maxPasswordHistory) return null;
  final combinedNotes = notes.join('\n\n');
  return patchItem(primary, {
    'fields': fields.values.map((f) => f.toJson()).toList(),
    'urls': seenUrls.values.toList(),
    'notes': combinedNotes,
    'tags': tags.toList(),
    'app_ids': apps.toList(),
    'favorite': favorite,
    'password_history': history.values.toList()
      ..sort(
        (a, b) => (b['changed_at'] as int).compareTo(a['changed_at'] as int),
      ),
  });
}

List<List<VaultItem>> duplicateGroups(Iterable<VaultItem> items) {
  final groups = <(String, String, String, String), List<VaultItem>>{};
  final used = <VaultKey>{};
  final result = <List<VaultItem>>[];
  for (final entry in items) {
    final item = entry.item;
    if (item.protected || item.trashedAt != null) continue;
    final username = itemUsername(item).trim().toLowerCase();
    final title = item.title.trim().toLowerCase();
    final domains = itemDomains(item);
    for (final key in <(String, String, String, String)>[
      if (username.isNotEmpty && domains.length == 1)
        (entry.vaultId, item.template.templateId, domains.single, username),
      if (title.isNotEmpty)
        for (final f in item.fields.whereType<ItemFieldPassword>().take(1))
          if (f.value.isNotEmpty)
            (entry.vaultId, item.template.templateId, '\u0000$title', f.value),
    ]) {
      groups.putIfAbsent(key, () => []).add(entry);
    }
  }
  for (final entries in groups.values) {
    final remaining = entries
        .where((v) => !used.contains((v.vaultId, v.item.id)))
        .toList();
    if (remaining.length < 2) continue;
    remaining.sort((a, b) => b.item.updatedAt.compareTo(a.item.updatedAt));
    used.addAll(remaining.map((v) => (v.vaultId, v.item.id)));
    result.add(remaining);
  }
  return result;
}

VaultChangeProposal? mergeProposal(String vault, List<ItemRecord> group) {
  if (group.length < 2 ||
      group.map((i) => i.id).toSet().length != group.length) {
    return null;
  }
  final merged = mergeDuplicates(group.first, group.sublist(1));
  if (merged == null) return null;
  return VaultChangeProposal(
    kind: VaultEdit.merge,
    vaultId: vault,
    item: group.first,
    merged: merged,
    duplicates: group.sublist(1),
    before: group.map((i) => i.title).join(' · '),
    after: '${group.first.title} · ${t('move_to_trash')} (${group.length - 1})',
  );
}

class SmartCleanupScreen extends ConsumerWidget {
  const SmartCleanupScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final repo = ref.watch(vaultRepositoryProvider);
    ref.watch(vaultRevisionProvider);
    final matcher = ref.watch(packsProvider).domains;
    if (repo == null || !repo.ready) return const Scaffold();
    final auto = autoOrganize(repo, matcher);
    final items = repo
        .items(const ItemFilter())
        .where((v) => !v.item.protected);
    final groups = duplicateGroups(items);
    final duplicates = VaultPlan([
      for (final group in groups)
        if (repo.canWrite(group.first.vaultId))
          ?mergeProposal(
            group.first.vaultId,
            group.map((v) => v.item).toList(),
          ),
    ]);
    final cutoff = DateTime.now()
        .subtract(const Duration(days: 730))
        .millisecondsSinceEpoch;
    final hygiene = [
      for (final v in items)
        if (v.item.title.trim().isEmpty ||
            (v.item.notes.isEmpty &&
                v.item.fields.every((f) => _empty(fieldValue(f)))) ||
            itemWebUrls(v.item).any(
              (u) =>
                  u.scheme == 'http' &&
                  matcher.hasPasswordChangePage(u.toString()),
            ) ||
            (v.item.updatedAt < cutoff &&
                v.item.fields.any((f) => f.type == 'password')))
          v,
    ];
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    Widget countBadge(int count) => Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: count > 0
            ? scheme.primaryContainer
            : scheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(999),
      ),
      child: Text(
        '$count',
        style: theme.textTheme.labelMedium?.copyWith(
          color: count > 0
              ? scheme.onPrimaryContainer
              : scheme.onSurfaceVariant,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
    return Scaffold(
      appBar: AppBar(title: Text(t('smart_cleanup'))),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 680),
            child: ListView(
              padding: EdgeInsets.fromLTRB(
                16,
                16,
                16,
                bottomInset(context, extra: 32),
              ),
              children: [
                for (final (key, icon, plan) in [
                  ('cleanup_organize', Symbols.folder_rounded, auto),
                  (
                    'cleanup_duplicates',
                    Symbols.content_copy_rounded,
                    duplicates,
                  ),
                ]) ...[
                  Card(
                    child: ListTile(
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 8,
                      ),
                      leading: Icon(icon),
                      title: Text(t(key)),
                      trailing: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          countBadge(plan.proposals.length),
                          if (plan.proposals.isNotEmpty) ...[
                            const SizedBox(width: 4),
                            const Icon(Symbols.chevron_right_rounded),
                          ],
                        ],
                      ),
                      enabled: plan.proposals.isNotEmpty,
                      onTap: () => reviewVaultPlan(context, plan),
                    ),
                  ),
                  const SizedBox(height: 12),
                ],
                Card(
                  child: hygiene.isEmpty
                      ? ListTile(
                          contentPadding: const EdgeInsets.symmetric(
                            horizontal: 16,
                            vertical: 8,
                          ),
                          leading: const Icon(Symbols.fact_check_rounded),
                          title: Text(t('cleanup_hygiene')),
                          trailing: countBadge(0),
                          enabled: false,
                        )
                      : ExpansionTile(
                          shape: const Border(),
                          collapsedShape: const Border(),
                          tilePadding: const EdgeInsets.symmetric(
                            horizontal: 16,
                            vertical: 8,
                          ),
                          childrenPadding: const EdgeInsets.only(bottom: 8),
                          leading: const Icon(Symbols.fact_check_rounded),
                          title: Text(t('cleanup_hygiene')),
                          trailing: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              countBadge(hygiene.length),
                              const SizedBox(width: 4),
                              const Icon(Symbols.expand_more_rounded),
                            ],
                          ),
                          children: [
                            for (var i = 0; i < hygiene.length; i++) ...[
                              if (i > 0)
                                const Divider(
                                  height: 1,
                                  indent: 16,
                                  endIndent: 16,
                                ),
                              ListTile(
                                contentPadding: const EdgeInsets.symmetric(
                                  horizontal: 20,
                                  vertical: 2,
                                ),
                                title: Text(
                                  hygiene[i].item.title.isEmpty
                                      ? t('untitled')
                                      : hygiene[i].item.title,
                                ),
                                trailing: const Icon(
                                  Symbols.chevron_right_rounded,
                                  size: 20,
                                ),
                                onTap: () => context.push(
                                  '/vault/item/${hygiene[i].vaultId}/${hygiene[i].item.id}',
                                ),
                              ),
                            ],
                          ],
                        ),
                ),
                if (groups.length > duplicates.proposals.length) ...[
                  const SizedBox(height: 16),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 4),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Icon(
                          Symbols.info_rounded,
                          size: 18,
                          color: scheme.onSurfaceVariant,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            t('cleanup_conflicts'),
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: scheme.onSurfaceVariant,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
