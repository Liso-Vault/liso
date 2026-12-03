// SPDX-License-Identifier: AGPL-3.0-only
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:material_symbols_icons/symbols.dart';

import '../../l10n/l10n.dart';
import '../../state/providers.dart';
import '../../state/vault_repository.dart';
import '../../ui/dialogs.dart';
import '../../ui/snack.dart';
import '../../ui/widgets.dart';
import 'vault_screen.dart' show itemSubtitle;

/// Trashed items: restore, delete forever, empty. Items older than 30 days are purged on open.
class TrashScreen extends ConsumerStatefulWidget {
  const TrashScreen({super.key});

  @override
  ConsumerState<TrashScreen> createState() => _TrashScreenState();
}

class _TrashScreenState extends ConsumerState<TrashScreen> {
  @override
  void initState() {
    super.initState();
    Future.microtask(() async {
      final liso = ref.read(lisoOrNullProvider);
      if (liso != null && liso.isUnlocked && !liso.travelMode.isEnabled) {
        try {
          await liso.items.purgeTrash();
        } on Object {
          // best effort
        }
      }
    });
  }

  Future<void> _run(Future<void> Function() f) async {
    try {
      await f();
    } on Object catch (e) {
      if (mounted) showError(context, e);
    }
  }

  @override
  Widget build(BuildContext context) {
    ref.watch(vaultRevisionProvider);
    final repo = ref.watch(vaultRepositoryProvider);
    final items = ref.watch(itemsProvider(const ItemFilter(trashed: true)));
    return Scaffold(
      appBar: AppBar(
        title: Text(t('trash')),
        actions: [
          if (items.isNotEmpty)
            TextButton(
              key: const Key('trash.empty'),
              onPressed: () => _run(() async {
                final ok = await confirmDialog(
                  context,
                  title: t('empty_trash'),
                  message: t('empty_trash_desc'),
                  confirmLabel: t('empty_trash'),
                  destructive: true,
                );
                if (ok) await repo!.emptyTrash();
              }),
              child: Text(t('empty_trash')),
            ),
        ],
      ),
      body: items.isEmpty
          ? EmptyState(
              icon: Symbols.delete_rounded,
              title: t('trash_empty'),
              message: t('trash_retention_desc'),
            )
          : PageBody(
              child: ListView(
                children: [
                  Padding(
                    padding: const EdgeInsets.all(16),
                    child: Text(
                      t('trash_retention_desc'),
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ),
                  for (final vi in items)
                    ListTile(
                      key: Key('trash.item.${vi.item.id}'),
                      title: Text(
                        vi.item.title.isEmpty ? t('untitled') : vi.item.title,
                      ),
                      subtitle: Text(itemSubtitle(repo, vi.item)),
                      trailing: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          IconButton(
                            tooltip: t('restore'),
                            icon: const Icon(
                              Symbols.restore_from_trash_rounded,
                            ),
                            onPressed: () => _run(
                              () => repo!.restore(vi.vaultId, vi.item.id),
                            ),
                          ),
                          IconButton(
                            tooltip: t('delete_permanently'),
                            icon: const Icon(Symbols.delete_forever_rounded),
                            onPressed: () => _run(() async {
                              final ok = await confirmDialog(
                                context,
                                title: t('delete_permanently'),
                                message: t('delete_permanently_desc'),
                                confirmLabel: t('delete'),
                                destructive: true,
                              );
                              if (ok) {
                                await repo!.deletePermanently(
                                  vi.vaultId,
                                  vi.item.id,
                                );
                              }
                            }),
                          ),
                        ],
                      ),
                    ),
                ],
              ),
            ),
    );
  }
}
