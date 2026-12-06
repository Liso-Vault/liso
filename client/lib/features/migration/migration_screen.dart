// SPDX-License-Identifier: AGPL-3.0-only
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:liso_legacy_v1/liso_legacy_v1.dart';
import 'package:liso_sdk/liso_sdk.dart';
import 'package:material_ui/material_ui.dart';
import 'package:material_symbols_icons/symbols.dart';

import '../../core/file_io.dart';
import '../../l10n/l10n.dart';
import '../../state/providers.dart';
import '../../ui/dialogs.dart';
import '../../ui/humane_time.dart' show formatCount;
import '../../ui/snack.dart';
import '../../ui/widgets.dart';
import '../cloud/cloud_plan.dart' show cloudPlanProvider;
import '../cloud/billing.dart' show billingStatusProvider;
import '../settings/settings_tiles.dart';
import 'claim_pro_dialog.dart';
import 'legacy_cloud_service.dart';
import 'legacy_detect.dart';
import '../../ui/insets.dart';

/// Liso 1.x migration (PLAN §8.3):
/// - Path 1: in place (official builds),
/// - Path 2: Liso v1 Cloud restore (EIP-191 challenge + presigned Storj manifest),
/// - Path 3: offline files (`.liso` + v1 phrase or `.wallet.json` + password, plaintext `.json`),
/// - Path 4: v1 Pro / Lifetime carry-over (RevenueCat or Gumroad via EIP-191 challenge).
///
/// Counts are shown before anything is written; the v1 phrase is kept only inside the
/// protected "Liso v1 wallet (legacy)" item (PLAN §8.5).
class MigrationScreen extends ConsumerStatefulWidget {
  const MigrationScreen({super.key});

  @override
  ConsumerState<MigrationScreen> createState() => _MigrationScreenState();
}

class _MigrationScreenState extends ConsumerState<MigrationScreen> {
  bool _busy = false;

  Liso get _liso => ref.read(lisoProvider).requireValue;

  Future<bool> _previewAndCommit(
    LegacyVault vault, {
    String? v1Mnemonic,
    Map<String, String> attachmentFileIds = const {},
  }) async {
    final plan = _liso.legacy.plan(
      vault,
      attachmentFileIds: attachmentFileIds,
      v1Mnemonic: v1Mnemonic,
    );
    final p = plan.preview;
    if (!mounted) return false;
    final ok = await confirmDialog(
      context,
      title: t('migrate_from_v1'),
      message: t(
        'migration_preview',
        args: {
          'items': formatCount(p.items),
          'trashed': '${p.trashed}',
          'folders': '${p.folders}',
          'templates': '${p.templates}',
          'attachments': '${p.unresolvedAttachments}',
          'unreadable': '${p.unreadableEntries}',
        },
      ),
      confirmLabel: t('import'),
    );
    if (!ok) return false;
    await commitLegacy(_liso, plan);
    if (!mounted) return true;
    showSnack(
      context,
      t('imported_n', args: {'n': formatCount(p.items)}),
      kind: SnackKind.success,
    );
    if (p.hasSeedItem) {
      await showDialog<void>(
        context: context,
        builder: (c) => AlertDialog(
          title: Text(t('legacy_wallet_title')),
          content: Text(t('legacy_wallet_notice')),
          actions: [
            FilledButton(
              onPressed: () => Navigator.pop(c),
              child: Text(t('okay')),
            ),
          ],
        ),
      );
    }
    return true;
  }

  Future<void> _inPlace(LegacyInstall install) async {
    final prefs = ref.read(prefsProvider);
    final accountId = _liso.account?.accountId;
    if (prefs.legacyInPlaceImportedFor(accountId)) {
      final again = await confirmDialog(
        context,
        title: t('import_v1_this_device'),
        message: t('v1_reimport_warning'),
        confirmLabel: t('import_again'),
      );
      if (!again || !mounted) return;
    }
    final config = ref.read(appConfigProvider);
    LegacyVault vault;
    String? fallbackPhrase;
    try {
      if (!install.hasPersistence) {
        throw const LegacyFormatException('no Persistence box');
      }
      vault = await readInstalledV1(
        install: install,
        staticKeyBase64: config.legacyHiveKey,
      );
    } on LegacyException {
      if (!mounted) return;
      final phrase = await textInputDialog(
        context,
        title: t('v1_recovery_phrase'),
        label: t('v1_phrase_needed'),
        maxLines: 3,
        autocorrect: false,
        enableSuggestions: false,
        enableIMEPersonalizedLearning: false,
        monospace: true,
      );
      if (phrase == null || phrase.trim().isEmpty) return;
      fallbackPhrase = LegacyCloudService.normalizeMnemonic(phrase);
      vault = await readInstalledV1WithPhrase(
        install: install,
        v1Mnemonic: fallbackPhrase,
      );
    }
    final committed = await _previewAndCommit(
      vault,
      v1Mnemonic: fallbackPhrase,
    );
    if (committed && accountId != null) {
      prefs.markLegacyInPlaceImported(accountId);
      ref.read(legacyPromptRevisionProvider.notifier).bump();
    }
  }

  Future<void> _wipe(LegacyInstall install) async {
    final ok = await confirmDialog(
      context,
      title: t('remove_v1_data'),
      message: t('remove_v1_data_desc'),
      destructive: true,
      confirmLabel: t('delete'),
    );
    if (!ok) return;
    await wipeLegacyInstall(install);
    ref.read(prefsProvider).legacyMigrationDone = true;
    ref.invalidate(legacyInstallProvider);
    ref.read(legacyPromptRevisionProvider.notifier).bump();
    if (mounted) {
      showSnack(context, t('v1_data_removed'), kind: SnackKind.success);
    }
  }

  /// Path 2: restore v1 encrypted vault & files from Liso Cloud using the v1 recovery phrase.
  Future<void> _fromCloud() async {
    final phrase = await textInputDialog(
      context,
      title: t('v1_recovery_phrase'),
      label: t('v1_phrase_needed'),
      confirmLabel: t('restore'),
      maxLines: 3,
      autocorrect: false,
      enableSuggestions: false,
      enableIMEPersonalizedLearning: false,
      monospace: true,
    );
    if (phrase == null || phrase.trim().isEmpty || !mounted) return;
    final words = LegacyCloudService.normalizeMnemonic(phrase);
    final cloud = ref.read(legacyCloudServiceProvider);

    setState(() => _busy = true);
    LegacyRestoreManifest manifest;
    try {
      manifest = await cloud.fetchRestoreManifest(words);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
    if (!mounted) return;

    if (!manifest.hasAnyVault) {
      showSnack(context, t('v1_cloud_restore_empty'));
      return;
    }

    final candidates = manifest.vaultCandidates;
    final selected = candidates.length == 1
        ? candidates.first
        : await _pickCloudVault(manifest);
    if (selected == null || !mounted) return;

    setState(() => _busy = true);
    LegacyVault vault;
    LegacyAttachmentMigrationResult attachments =
        const LegacyAttachmentMigrationResult(
          fileIds: {},
          migrated: 0,
          skipped: 0,
        );
    try {
      vault = await cloud.downloadAndDecryptVaultWithPhrase(
        object: selected,
        v1Mnemonic: words,
      );
      if (manifest.files.isNotEmpty && vault.attachmentRefs.isNotEmpty) {
        final keys = LegacyV1Keys.fromMnemonic(words);
        final Uint8List cipherKey;
        try {
          cipherKey = keys.cipherKey;
        } finally {
          keys.dispose();
        }
        attachments = await cloud.migrateAttachments(
          liso: _liso,
          vault: vault,
          manifest: manifest,
          cipherKey: cipherKey,
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
    if (!mounted) return;

    if (attachments.migrated > 0 || attachments.skipped > 0) {
      showSnack(
        context,
        t(
          'v1_cloud_attachments_migrated',
          args: {
            'migrated': '${attachments.migrated}',
            'skipped': '${attachments.skipped}',
          },
        ),
      );
    }

    await _previewAndCommit(
      vault,
      v1Mnemonic: words,
      attachmentFileIds: attachments.fileIds,
    );
  }

  Future<LegacyCloudObject?> _pickCloudVault(LegacyRestoreManifest manifest) =>
      showDialog<LegacyCloudObject>(
        context: context,
        builder: (c) => AlertDialog(
          title: Text(t('v1_cloud_pick_source')),
          content: SizedBox(
            width: double.maxFinite,
            child: ListView(
              shrinkWrap: true,
              children: [
                if (manifest.vault != null)
                  ListTile(
                    key: const Key('migration.cloud_source.vault'),
                    leading: const Icon(Symbols.cloud_download_rounded),
                    title: Text(t('v1_cloud_current_vault')),
                    onTap: () => Navigator.pop(c, manifest.vault),
                  ),
                for (var i = 0; i < manifest.backups.length; i++)
                  ListTile(
                    key: Key('migration.cloud_source.backup.$i'),
                    leading: const Icon(Symbols.history_rounded),
                    title: Text(
                      t(
                        'v1_cloud_backup_item',
                        args: {'name': manifest.backups[i].displayName},
                      ),
                    ),
                    onTap: () => Navigator.pop(c, manifest.backups[i]),
                  ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(c),
              child: Text(t('cancel')),
            ),
          ],
        ),
      );

  /// Path 4: carry over a v1 Pro / Lifetime purchase (RevenueCat or Gumroad) to this account.
  Future<void> _claimPro() async {
    final cloud = ref.read(legacyCloudServiceProvider);
    if (!cloud.canClaimPro) {
      showSnack(context, t('v1_pro_sign_in_needed'));
      return;
    }
    final input = await showDialog<({String phrase, String gumroadKey})>(
      context: context,
      builder: (_) => const ClaimProDialog(),
    );
    if (input == null || input.phrase.trim().isEmpty || !mounted) return;

    setState(() => _busy = true);
    LegacyClaimResult result;
    try {
      result = await cloud.claimProCarryOver(
        v1Mnemonic: input.phrase,
        gumroadLicenseKey: input.gumroadKey,
      );
      await _liso.entitlements();
      // Unlock Premium features now instead of after a restart.
      ref
        ..invalidate(cloudPlanProvider)
        ..invalidate(billingStatusProvider);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
    if (!mounted) return;

    showSnack(
      context,
      result.alreadyClaimed
          ? t('v1_pro_already_claimed', args: {'plan': result.plan})
          : t(
              'v1_pro_claimed',
              args: {'plan': result.plan, 'source': result.source},
            ),
      kind: SnackKind.success,
    );
  }

  Future<void> _fromFile() async {
    final f = await pickFileBytes();
    if (f == null || !mounted) return;
    switch (LegacyMigrationService.detect(f.bytes)) {
      case LegacyFileKind.plainVaultJson:
        await _previewAndCommit(_liso.legacy.readPlainJson(f.bytes));
      case LegacyFileKind.encrypted:
        await _encryptedFile(f);
      case LegacyFileKind.keystore:
        showSnack(context, t('v1_keystore_pick_liso'));
        final liso = await pickFileBytes();
        if (liso == null || !mounted) return;
        final pw = await textInputDialog(
          context,
          title: t('wallet_password'),
          obscure: true,
        );
        if (pw == null || pw.isEmpty) return;
        await _previewAndCommit(
          await readLisoFileWithKeystore(liso.bytes, utf8.decode(f.bytes), pw),
        );
      case LegacyFileKind.cipherToolText:
        showSnack(context, t('v1_cipher_text_hint'));
      case LegacyFileKind.unknown:
        showSnack(context, t('incorrect_file_format'), kind: SnackKind.error);
    }
  }

  Future<void> _encryptedFile(PickedFile f) async {
    final phrase = await textInputDialog(
      context,
      title: t('v1_recovery_phrase'),
      label: t('v1_recovery_phrase_help'),
      maxLines: 3,
      autocorrect: false,
      enableSuggestions: false,
      enableIMEPersonalizedLearning: false,
      monospace: true,
    );
    if (phrase == null || phrase.trim().isEmpty) return;
    final words = phrase.trim().split(RegExp(r'\s+')).join(' ');
    await _previewAndCommit(
      await readLisoFileWithPhrase(f.bytes, words),
      v1Mnemonic: words,
    );
  }

  /// True while any action started from a row runs (file reads, confirm dialogs and the
  /// local commit included), not only the cloud calls that set [_busy].
  bool _running = false;

  Future<void> _guard(Future<void> Function() f) async {
    if (_busy || _running) return;
    setState(() => _running = true);
    try {
      await f();
    } on Object catch (e) {
      if (mounted) showError(context, e);
    } finally {
      if (mounted) setState(() => _running = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    ref.watch(legacyPromptRevisionProvider);
    final install =
        ref.watch(legacyInstallProvider).value ?? LegacyInstall.none;
    final accountId = ref.watch(lisoProvider).value?.account?.accountId;
    final importedInPlace = ref
        .watch(prefsProvider)
        .legacyInPlaceImportedFor(accountId);
    final cloud = ref.watch(legacyCloudServiceProvider);
    // SettingsRow has no `enabled`: rows dim and stop taking taps while a restore runs.
    final busy = _busy || _running;
    Widget gated(Widget row) => Opacity(opacity: busy ? 0.5 : 1, child: row);
    return Scaffold(
      appBar: SettingsAppBar(title: t('migrate_from_v1')),
      body: PageBody(
        child: Column(
          children: [
            if (busy) const LinearProgressIndicator(),
            Expanded(
              child: ListView(
                padding: EdgeInsets.only(
                  bottom: bottomInset(context, extra: 40),
                ),
                children: [
                  SettingsNote(t('migration_intro'), top: 12),
                  if (install.found)
                    SettingsSection(
                      title: t('this_device'),
                      children: [
                        SettingsRow(
                          tileKey: const Key('migration.in_place'),
                          icon: Symbols.phone_iphone_rounded,
                          title: t('import_v1_this_device'),
                          subtitle: t('import_v1_this_device_desc'),
                          showChevron: false,
                          onTap: busy
                              ? null
                              : () => _guard(() => _inPlace(install)),
                        ),
                        if (importedInPlace)
                          SettingsRow(
                            tileKey: const Key('migration.wipe_v1'),
                            icon: Symbols.delete_sweep_rounded,
                            title: t('remove_v1_data'),
                            subtitle: t('remove_v1_data_hint'),
                            badgeColor: SettingsAccent.rose(context),
                            titleColor: Theme.of(context).colorScheme.error,
                            showChevron: false,
                            onTap: busy
                                ? null
                                : () => _guard(() => _wipe(install)),
                          ),
                      ],
                    ),
                  SettingsSection(
                    title: t('v1_cloud_section'),
                    children: [
                      gated(
                        SettingsRow(
                          tileKey: const Key('migration.cloud_restore'),
                          icon: Symbols.cloud_download_rounded,
                          title: t('v1_cloud_restore'),
                          subtitle: t('v1_cloud_restore_desc'),
                          badgeColor: SettingsAccent.blue(context),
                          showChevron: false,
                          onTap: busy ? null : () => _guard(_fromCloud),
                        ),
                      ),
                    ],
                  ),
                  SettingsSection(
                    title: t('files'),
                    children: [
                      gated(
                        SettingsRow(
                          tileKey: const Key('migration.file'),
                          icon: Symbols.file_open_rounded,
                          title: t('import_v1_file'),
                          subtitle: t('import_v1_file_desc'),
                          showChevron: false,
                          onTap: busy ? null : () => _guard(_fromFile),
                        ),
                      ),
                    ],
                  ),
                  SettingsSection(
                    title: t('v1_pro_section'),
                    children: [
                      gated(
                        SettingsRow(
                          tileKey: const Key('migration.pro_claim'),
                          icon: Symbols.workspace_premium_rounded,
                          title: t('v1_pro_claim'),
                          subtitle: cloud.canClaimPro
                              ? t(
                                  showGumroadKeyField
                                      ? 'v1_pro_claim_desc'
                                      : 'v1_pro_claim_desc_apple',
                                )
                              : t('v1_pro_sign_in_needed'),
                          badgeColor: SettingsAccent.amber(context),
                          showChevron: false,
                          onTap: busy ? null : () => _guard(_claimPro),
                        ),
                      ),
                    ],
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
