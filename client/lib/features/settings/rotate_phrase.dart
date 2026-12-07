// SPDX-License-Identifier: AGPL-3.0-only
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:material_symbols_icons/symbols.dart';

import '../../app/deferred_load.dart';
import '../../core/emergency_kit.dart' deferred as kit;
import '../../core/file_io.dart';
import '../../core/secure_platform.dart';
import '../../l10n/l10n.dart';
import '../../state/providers.dart';
import '../../ui/adaptive_sheet.dart';
import '../../ui/dialogs.dart';
import '../../ui/snack.dart';
import '../../ui/theme.dart';
import '../onboarding/create_account_screens.dart'
    show BackupPhraseScreen, PhraseGrid, promptSetMasterPassword;

/// Initial recovery phrase backup flow for deferred onboarding:
/// - If the phrase from the current creation session is still in memory, opens
///   [BackupPhraseScreen] immediately (works offline, no rotation needed).
/// - Otherwise re-authenticates and rotates the never-viewed recovery slot with
///   `preserveQuickUnlock: true` so passwordless accounts keep their local unlock slot.
/// Returns true when the user confirmed their backup.
Future<bool> backupRecoveryPhraseFlow(
  BuildContext context,
  WidgetRef ref,
) async {
  final liso = ref.read(lisoProvider).requireValue;
  var phrase = ref.read(sessionBackupPhraseProvider);
  if (phrase == null || phrase.isEmpty) {
    if (!await reauthenticate(
          context,
          ref,
          reason: t('backup_recovery_phrase'),
          level: ReauthLevel.password,
        ) ||
        !context.mounted) {
      return false;
    }
    final rotated = await runWithProgress(
      context,
      t('preparing_recovery_phrase'),
      () => liso.rotateRecoveryPhrase(preserveQuickUnlock: true),
    );
    phrase = rotated;
    // Keep the newly rotated phrase in RAM for this unlocked session so backing out
    // before confirmation and retrying does not rotate again and invalidate a phrase
    // the user already wrote down or saved as an Emergency Kit PDF.
    ref.read(sessionBackupPhraseProvider.notifier).set(rotated);
    if (!context.mounted) return false;
  }
  final confirmed = await BackgroundLockSuppressor.run(
    () => Navigator.of(context, rootNavigator: true).push<bool>(
      MaterialPageRoute<bool>(
        builder: (_) => BackupPhraseScreen(phrase: phrase!),
      ),
    ),
  );
  if (confirmed == true && context.mounted) {
    showSnack(context, t('recovery_phrase_backed_up'), kind: SnackKind.success);
    return true;
  }
  return false;
}

/// Replaces the recovery phrase and shows the new one once: confirm, re-authenticate,
/// rotate, show. Returns true when a new phrase was made and shown. Used by Settings → Security.
Future<bool> rotateRecoveryPhraseFlow(
  BuildContext context,
  WidgetRef ref,
) async {
  final liso = ref.read(lisoProvider).requireValue;
  final ok = await confirmDialog(
    context,
    title: t('rotate_recovery_phrase'),
    message: t('rotate_recovery_phrase_desc'),
    confirmLabel: t('continue'),
  );
  if (!ok || !context.mounted) return false;
  if (!await reauthenticate(
        context,
        ref,
        reason: t('rotate_recovery_phrase'),
        level: ReauthLevel.password,
      ) ||
      !context.mounted) {
    return false;
  }
  final pending = ref.read(phraseUnconfirmedProvider.notifier);
  // Passwordless accounts must preserve their local unlock slot when rotating, otherwise
  // they would have no way to unlock after the next lock.
  final preserve = !liso.hasPassword;
  return BackgroundLockSuppressor.run(() async {
    final hadQuickUnlock = liso.quickUnlockConfigured;
    final phrase = await runWithProgress(
      context,
      t('rotating_recovery_phrase'),
      () => liso.rotateRecoveryPhrase(preserveQuickUnlock: preserve),
    );
    if (!context.mounted) return false;

    Future<void> saveKitPdf() async {
      if (!await loadDeferred(context, kit.loadLibrary) || !context.mounted) {
        return;
      }
      final bytes = await kit.buildEmergencyKit(
        phrase: phrase,
        lisoId: liso.lisoId,
        server: liso.account?.serverUrl ?? t('local_only'),
        createdAt: DateTime.now(),
      );
      if (await saveBytes(
            'Liso-Emergency-Kit.pdf',
            bytes,
            mime: 'application/pdf',
          ) &&
          context.mounted) {
        showSnack(context, t('save_successful'), kind: SnackKind.success);
      }
    }

    await showResponsiveDialog<void>(
      context,
      barrierDismissible: false,
      builder: (c, isSheet) => AdaptiveDialogSurface(
        isSheet: isSheet,
        dialogWidth: 480,
        showTopPaddingWhenSheet: true,
        title: Text(t('new_recovery_phrase')),
        content: SingleChildScrollView(
          child: PhraseGrid(words: phrase.split(' ')),
        ),
        actions: [
          OutlinedButton.icon(
            key: const Key('security.rotate_save_kit'),
            onPressed: saveKitPdf,
            icon: const Icon(Symbols.picture_as_pdf_rounded),
            label: Text(t('save_emergency_kit')),
          ),
          FilledButton(
            key: const Key('security.rotate_done'),
            onPressed: () => Navigator.pop(c),
            child: Text(t('i_have_written_down_my_seed')),
          ),
        ],
      ),
    );
    pending.confirm();
    if (context.mounted && hadQuickUnlock && !preserve) {
      showSnack(context, t('quick_unlock_reset_after_change'));
    }
    return true;
  });
}

/// Progressive vault protection banner on the vault screen:
/// - Stage 0 (0 items, unbacked phrase or no master password): calm setup checklist card.
/// - Stage 1 (≥1 item, unbacked phrase): prominent backup reminder banner.
/// - Stage 2 (phrase backed up, no master password, ≥5 items, not dismissed): optional
///   dismissible suggestion to add a master password.
class PhraseUnconfirmedBanner extends ConsumerStatefulWidget {
  const PhraseUnconfirmedBanner({super.key});

  @override
  ConsumerState<PhraseUnconfirmedBanner> createState() =>
      _PhraseUnconfirmedBannerState();
}

class _PhraseUnconfirmedBannerState
    extends ConsumerState<PhraseUnconfirmedBanner> {
  bool _busy = false;

  Future<void> _backup() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await backupRecoveryPhraseFlow(context, ref);
    } on Object catch (e) {
      if (mounted) showError(context, e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _setPassword() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await promptSetMasterPassword(context, ref);
    } on Object catch (e) {
      if (mounted) showError(context, e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final liso = ref.watch(lisoOrNullProvider);
    ref.watch(vaultRevisionProvider);
    final pending = ref.watch(phraseUnconfirmedProvider);
    final onboarding = ref.watch(onboardingProvider).inProgress;
    final mpDismissed = ref.watch(masterPasswordPromptDismissedProvider);
    if (liso == null || !liso.isUnlocked || onboarding) {
      return const SizedBox(width: double.infinity);
    }
    final hasPassword = liso.hasPassword;
    final itemCount = liso.items.list().length;
    var fileCount = 0;
    for (final v in liso.engine.vaults) {
      fileCount += liso.files.list(v.vaultId).length;
    }
    final savedCount = itemCount + fileCount;
    final theme = Theme.of(context);
    final c = theme.colorScheme;

    // Stage 1: User has real secrets (items or files) saved and has not backed up yet.
    if (pending && savedCount > 0) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
        child: Material(
          key: const Key('phrase_unconfirmed_banner'),
          color: c.tertiaryContainer,
          borderRadius: BorderRadius.circular(20),
          child: InkWell(
            borderRadius: BorderRadius.circular(20),
            onTap: _busy ? null : _backup,
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Row(
                children: [
                  Icon(Symbols.key_rounded, color: c.onTertiaryContainer),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          t('backup_phrase_banner_title'),
                          style: TextStyle(
                            color: c.onTertiaryContainer,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          tp('backup_phrase_banner_desc', savedCount),
                          style: TextStyle(color: c.onTertiaryContainer),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  if (_busy)
                    const SizedBox.square(
                      dimension: 20,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  else
                    Icon(
                      Symbols.chevron_right_rounded,
                      color: c.onTertiaryContainer,
                    ),
                ],
              ),
            ),
          ),
        ),
      );
    }

    // Stage 0: Empty vault — calm setup checklist card instead of a scary warning.
    final showPasswordStep = !hasPassword && !mpDismissed;
    if (savedCount == 0 && (pending || showPasswordStep)) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
        child: Material(
          key: const Key('vault_setup_card'),
          color: softFill(c).withValues(alpha: softFill(c).a * 1.4),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(20),
            side: BorderSide(color: c.outlineVariant.withValues(alpha: 0.45)),
          ),
          clipBehavior: Clip.antiAlias,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 12, 10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(Symbols.shield_lock_rounded, size: 20, color: c.primary),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        t('finish_securing_vault'),
                        style: theme.textTheme.titleSmall?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    if (!pending && showPasswordStep)
                      IconButton(
                        key: const Key('vault_setup.dismiss'),
                        tooltip: t('dismiss'),
                        visualDensity: VisualDensity.compact,
                        icon: Icon(
                          Symbols.close_rounded,
                          size: 18,
                          color: c.onSurfaceVariant,
                        ),
                        onPressed: () => ref
                            .read(masterPasswordPromptDismissedProvider.notifier)
                            .dismiss(),
                      ),
                  ],
                ),
                const SizedBox(height: 8),
                if (pending)
                  _SetupRow(
                    tileKey: const Key('phrase_unconfirmed_banner'),
                    icon: Symbols.key_rounded,
                    title: t('backup_recovery_phrase'),
                    subtitle: t('backup_recovery_phrase_short_desc'),
                    busy: _busy,
                    onTap: _backup,
                  ),
                if (showPasswordStep)
                  _SetupRow(
                    tileKey: const Key('vault_setup.add_password'),
                    icon: Symbols.password_rounded,
                    title: t('add_master_password_optional'),
                    subtitle: t('add_master_password_short_desc'),
                    busy: _busy,
                    onTap: _setPassword,
                  ),
              ],
            ),
          ),
        ),
      );
    }

    // Stage 2: Phrase backed up, still passwordless, meaningful vault (≥5 saved entries) -> soft optional nudge.
    if (!pending && !hasPassword && savedCount >= 5 && !mpDismissed) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
        child: Material(
          key: const Key('add_password_banner'),
          color: softFill(c).withValues(alpha: softFill(c).a * 1.4),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(20),
            side: BorderSide(color: c.outlineVariant.withValues(alpha: 0.45)),
          ),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: _busy ? null : _setPassword,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 14, 8, 14),
              child: Row(
                children: [
                  Icon(Symbols.password_rounded, color: c.primary),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          t('add_master_password_banner_title'),
                          style: theme.textTheme.titleSmall?.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          t('add_master_password_banner_desc'),
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: c.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    key: const Key('add_password_banner.dismiss'),
                    tooltip: t('dismiss'),
                    icon: Icon(
                      Symbols.close_rounded,
                      size: 18,
                      color: c.onSurfaceVariant,
                    ),
                    onPressed: () => ref
                        .read(masterPasswordPromptDismissedProvider.notifier)
                        .dismiss(),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    }

    return const SizedBox(width: double.infinity);
  }
}

class _SetupRow extends StatelessWidget {
  const _SetupRow({
    required this.tileKey,
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.busy,
    required this.onTap,
  });

  final Key tileKey;
  final IconData icon;
  final String title;
  final String subtitle;
  final bool busy;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final c = theme.colorScheme;
    return InkWell(
      key: tileKey,
      borderRadius: BorderRadius.circular(12),
      onTap: busy ? null : onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 4),
        child: Row(
          children: [
            Icon(icon, size: 18, color: c.onSurfaceVariant),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  Text(
                    subtitle,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: c.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
            Icon(
              Symbols.chevron_right_rounded,
              size: 18,
              color: c.onSurfaceVariant,
            ),
          ],
        ),
      ),
    );
  }
}
