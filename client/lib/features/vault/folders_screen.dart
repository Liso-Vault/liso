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

/// Folders per vault: create, rename, delete (items move to no folder).
class FoldersScreen extends ConsumerWidget {
  const FoldersScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.watch(vaultRevisionProvider);
    final liso = ref.watch(lisoOrNullProvider);
    final repo = ref.watch(vaultRepositoryProvider);
    final vaults = ref.watch(vaultsProvider);
    if (liso == null || repo == null) return const Scaffold();

    Future<void> run(Future<void> Function() f) async {
      try {
        await f();
      } on Object catch (e) {
        if (context.mounted) showError(context, e);
      }
    }

    return Scaffold(
      appBar: AppBar(title: Text(t('folders'))),
      body: PageBody(
        child: ListView(
          children: [
            for (final (v, name) in vaults) ...[
              SectionTitle(name.isEmpty ? t('vault') : name),
              for (final f in ref.watch(foldersProvider(v.vaultId)))
                ListTile(
                  leading: const Icon(Symbols.folder_rounded),
                  title: Text(f.nameValue),
                  trailing: !repo.canWrite(v.vaultId)
                      ? null
                      : Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            IconButton(
                              tooltip: t('rename'),
                              icon: const Icon(Symbols.edit_rounded),
                              onPressed: () => run(() async {
                                final n = await textInputDialog(
                                  context,
                                  title: t('rename'),
                                  label: t('name'),
                                  initial: f.nameValue,
                                  textCapitalization: TextCapitalization.words,
                                );
                                if (n != null && n.trim().isNotEmpty) {
                                  await liso.folders.update(
                                    v.vaultId,
                                    f.id,
                                    name: n.trim(),
                                  );
                                }
                              }),
                            ),
                            IconButton(
                              tooltip: t('delete'),
                              icon: const Icon(Symbols.delete_rounded),
                              onPressed: () => run(() async {
                                final ok = await confirmDialog(
                                  context,
                                  title: t('delete_folder'),
                                  message: t('delete_folder_desc'),
                                  confirmLabel: t('delete'),
                                  destructive: true,
                                );
                                if (ok) {
                                  await liso.folders.delete(v.vaultId, f.id);
                                }
                              }),
                            ),
                          ],
                        ),
                ),
              if (repo.canWrite(v.vaultId))
                ListTile(
                  key: Key('folders.add.${v.vaultId}'),
                  leading: const Icon(Symbols.create_new_folder_rounded),
                  title: Text(t('new_folder')),
                  onTap: () => run(() async {
                    final n = await textInputDialog(
                      context,
                      title: t('new_folder'),
                      label: t('name'),
                      textCapitalization: TextCapitalization.words,
                    );
                    if (n != null && n.trim().isNotEmpty) {
                      await liso.folders.create(v.vaultId, n.trim());
                    }
                  }),
                ),
            ],
          ],
        ),
      ),
    );
  }
}
