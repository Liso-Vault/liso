// SPDX-License-Identifier: AGPL-3.0-only
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:material_symbols_icons/symbols.dart';

import '../../l10n/l10n.dart';
import '../../state/providers.dart';
import '../../ui/dialogs.dart';
import '../../ui/snack.dart';
import 'legacy_detect.dart';

/// Banner at the top of the vault list when Liso 1.x files are still present on this device:
/// - Before import: invites the user to import their v1 vault into the new Liso.
/// - After import: invites the user to remove the old v1 files once they've verified everything.
class LegacyMigrationBanner extends ConsumerWidget {
  const LegacyMigrationBanner({super.key});

  Future<void> _wipe(
    BuildContext context,
    WidgetRef ref,
    LegacyInstall install,
  ) async {
    final ok = await confirmDialog(
      context,
      title: t('remove_v1_data'),
      message: t('remove_v1_data_desc'),
      destructive: true,
      confirmLabel: t('delete'),
    );
    if (!ok) return;
    try {
      await wipeLegacyInstall(install);
      ref.read(prefsProvider).legacyMigrationDone = true;
      ref.invalidate(legacyInstallProvider);
      ref.read(legacyPromptRevisionProvider.notifier).bump();
      if (context.mounted) {
        showSnack(context, t('v1_data_removed'), kind: SnackKind.success);
      }
    } on Object catch (e) {
      if (context.mounted) showError(context, e);
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.watch(legacyPromptRevisionProvider);
    final install =
        ref.watch(legacyInstallProvider).value ?? LegacyInstall.none;
    final prefs = ref.watch(prefsProvider);
    final accountId = ref.watch(lisoProvider).value?.account?.accountId;
    final show =
        install.found &&
        !prefs.legacyMigrationDone &&
        !prefs.legacyPromptDismissedFor(accountId);
    final imported = prefs.legacyInPlaceImportedFor(accountId);
    final theme = Theme.of(context);
    final c = theme.colorScheme;
    final reduce = MediaQuery.disableAnimationsOf(context);
    return AnimatedSize(
      duration: reduce ? Duration.zero : const Duration(milliseconds: 220),
      curve: Curves.easeOutCubic,
      alignment: AlignmentDirectional.topCenter,
      child: !show
          ? const SizedBox(width: double.infinity)
          : Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
              child: Material(
                key: const Key('legacy_banner'),
                color: c.primary.withValues(alpha: 0.10),
                borderRadius: BorderRadius.circular(20),
                child: InkWell(
                  borderRadius: BorderRadius.circular(20),
                  onTap: () => imported
                      ? _wipe(context, ref, install)
                      : context.go('/settings/migration'),
                  child: Padding(
                    padding: const EdgeInsetsDirectional.fromSTEB(
                      16,
                      12,
                      4,
                      12,
                    ),
                    child: Row(
                      children: [
                        Icon(
                          imported
                              ? Symbols.task_alt_rounded
                              : Symbols.history_rounded,
                          color: c.primary,
                          weight: 600,
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                imported
                                    ? t('legacy_cleanup_banner_title')
                                    : t('legacy_banner_title'),
                                style: theme.textTheme.titleSmall,
                              ),
                              const SizedBox(height: 2),
                              Text(
                                imported
                                    ? t('legacy_cleanup_banner_desc')
                                    : t('legacy_banner_desc'),
                                style: theme.textTheme.bodySmall?.copyWith(
                                  color: c.onSurfaceVariant,
                                ),
                              ),
                              const SizedBox(height: 4),
                              Text(
                                imported
                                    ? t('remove_v1_data')
                                    : t('import_now'),
                                style: theme.textTheme.labelLarge?.copyWith(
                                  color: c.primary,
                                ),
                              ),
                            ],
                          ),
                        ),
                        IconButton(
                          key: const Key('legacy_banner.dismiss'),
                          tooltip: t('dismiss'),
                          icon: const Icon(Symbols.close_rounded),
                          onPressed: () {
                            if (accountId != null) {
                              prefs.dismissLegacyPrompt(accountId);
                              ref
                                  .read(legacyPromptRevisionProvider.notifier)
                                  .bump();
                            }
                          },
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
    );
  }
}
