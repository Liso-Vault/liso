// SPDX-License-Identifier: AGPL-3.0-only
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:material_symbols_icons/symbols.dart';

import '../../l10n/l10n.dart';
import '../../state/providers.dart';
import '../../state/vault_repository.dart';
import '../../ui/dialogs.dart';
import '../../ui/icons.dart';
import '../../ui/snack.dart';
import '../../ui/widgets.dart';
import '../settings/settings_tiles.dart';
import 'vault_screen.dart' show itemSubtitle;
import '../../ui/insets.dart';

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
      appBar: SettingsAppBar(
        title: t('trash'),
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
                padding: EdgeInsets.only(
                  bottom: bottomInset(context, extra: 40),
                ),
                children: [
                  SettingsNote(t('trash_retention_desc'), top: 12),
                  SettingsSection(
                    topPadding: 0,
                    children: [
                      for (final vi in items)
                        SettingsRow(
                          tileKey: Key('trash.item.${vi.item.id}'),
                          icon: Symbols.delete_rounded,
                          leading: ItemAvatar(
                            template: repo?.templateFor(vi.item),
                            title: vi.item.title,
                            item: vi.item,
                            vaultId: vi.vaultId,
                            size: 40,
                          ),
                          title: vi.item.title.isEmpty
                              ? t('untitled')
                              : vi.item.title,
                          subtitle: itemSubtitle(repo, vi.item),
                          showChevron: false,
                          // Viewers of a shared vault cannot restore or delete its items.
                          trailing: !(repo?.canWrite(vi.vaultId) ?? false)
                              ? null
                              : Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    IconButton(
                                      tooltip: t('restore'),
                                      icon: const Icon(
                                        Symbols.restore_from_trash_rounded,
                                        size: 20,
                                      ),
                                      onPressed: () => _run(
                                        () => repo!.restore(
                                          vi.vaultId,
                                          vi.item.id,
                                        ),
                                      ),
                                    ),
                                    IconButton(
                                      tooltip: t('delete_permanently'),
                                      icon: Icon(
                                        Symbols.delete_forever_rounded,
                                        size: 20,
                                        color: Theme.of(context)
                                            .colorScheme
                                            .error,
                                      ),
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
                ],
              ),
            ),
    );
  }
}
