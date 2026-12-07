// SPDX-License-Identifier: AGPL-3.0-only
import '../../l10n/l10n.dart';
import '../../state/vault_repository.dart';
import '../vault/smart_cleanup.dart';
import '../vault/vault_plan.dart';
import 'metadata_sanitizer.dart';

VaultPlan organizerPlan(
  VaultRepository repo,
  OrganizerSelection selection,
  List<dynamic> operations,
) {
  if (operations.length > 50) throw const FormatException('Too many proposals');
  final decisions = <VaultChangeProposal>[];
  final edited = <(int, String)>{};
  final createdFolders = <(String, String)>{};
  final matchingGroups = duplicateGroups(selection.records.values);

  Never invalid() => throw const FormatException('Invalid organizer proposal');

  String label(Object? value) {
    if (value is! String ||
        value.trim().isEmpty ||
        value.length > 80 ||
        unsafeText(value, selection.secrets, allowEmail: false)) {
      invalid();
    }
    return value.trim();
  }

  for (final raw in operations) {
    if (raw is! Map<String, Object?> ||
        raw['item'] is! int ||
        raw['op'] is! String) {
      invalid();
    }
    final id = raw['item']! as int;
    final entry = selection.records[id];
    if (entry == null) invalid();
    final item = entry.item;
    final vault = entry.vaultId;
    final op = raw['op']! as String;
    final extra = switch (op) {
      'create_folder' || 'assign_folder' || 'rename_title' => 'name',
      'add_tags' || 'remove_tags' => 'tags',
      'suggest_duplicate_merge' => 'duplicates',
      'queue_password_rotation' => null,
      _ => invalid(),
    };
    if (raw.length != (extra == null ? 2 : 3) ||
        (extra != null && !raw.containsKey(extra))) {
      invalid();
    }
    switch (op) {
      case 'create_folder':
        final name = label(raw['name']);
        if (!createdFolders.add((vault, name.toLowerCase()))) invalid();
        decisions.add(
          VaultChangeProposal(
            kind: VaultEdit.folder,
            vaultId: vault,
            folder: name,
            before: t('folder'),
            after: name,
          ),
        );
      case 'assign_folder':
        final name = label(raw['name']);
        if (!edited.add((id, op))) invalid();
        decisions.add(
          VaultChangeProposal(
            kind: VaultEdit.folder,
            vaultId: vault,
            item: item,
            folder: name,
            before:
                repo
                    .folders(vault)
                    .where((f) => f.id == item.folderId)
                    .firstOrNull
                    ?.nameValue ??
                t('folder'),
            after: name,
          ),
        );
      case 'add_tags':
      case 'remove_tags':
        final list = raw['tags'];
        if (list is! List ||
            list.isEmpty ||
            list.length > 12 ||
            !edited.add((id, 'tags'))) {
          invalid();
        }
        final proposed = list.map(label);
        final tags = item.tags.toSet();
        if (op == 'add_tags') {
          tags.addAll(proposed);
        } else {
          tags.removeAll(proposed);
        }
        if (tags.length > 50) invalid();
        decisions.add(
          VaultChangeProposal(
            kind: VaultEdit.tags,
            vaultId: vault,
            item: item,
            tags: tags.toList(),
            before: item.tags.join(', '),
            after: tags.join(', '),
          ),
        );
      case 'rename_title':
        final name = label(raw['name']);
        if (!edited.add((id, op))) invalid();
        decisions.add(
          VaultChangeProposal(
            kind: VaultEdit.title,
            vaultId: vault,
            item: item,
            title: name,
            before: item.title,
            after: name,
          ),
        );
      case 'suggest_duplicate_merge':
        final refs = raw['duplicates'];
        if (refs is! List ||
            refs.isEmpty ||
            refs.length > 20 ||
            refs.any(
              (ref) =>
                  ref is! int ||
                  ref == id ||
                  selection.records[ref]?.vaultId != vault,
            ) ||
            refs.toSet().length != refs.length ||
            !edited.add((id, op))) {
          invalid();
        }
        final group = [
          item,
          for (final ref in refs) selection.records[ref]!.item,
        ];
        if (!matchingGroups.any(
          (g) => group.every((i) => g.any((v) => identical(v.item, i))),
        )) {
          invalid();
        }
        final merge = mergeProposal(vault, group);
        if (merge == null) invalid();
        decisions.add(merge);
      case 'queue_password_rotation':
        if (!edited.add((id, op))) invalid();
        decisions.add(
          VaultChangeProposal(
            kind: VaultEdit.rotate,
            vaultId: vault,
            item: item,
            before: item.title,
            after: t('guided_rotation'),
          ),
        );
    }
  }
  return VaultPlan(decisions);
}
