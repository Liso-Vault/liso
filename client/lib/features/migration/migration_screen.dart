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
import '../../ui/snack.dart';
import '../../ui/widgets.dart';
import 'legacy_cloud_service.dart';
import 'legacy_detect.dart';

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
  bool _committedInPlace = false;
  bool _busy = false;

  Liso get _liso => ref.read(lisoProvider).requireValue;

  Future<void> _previewAndCommit(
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
    if (!mounted) return;
    final ok = await confirmDialog(
      context,
      title: t('migrate_from_v1'),
      message: t(
        'migration_preview',
        args: {
          'items': '${p.items}',
          'trashed': '${p.trashed}',
          'folders': '${p.folders}',
          'templates': '${p.templates}',
          'attachments': '${p.unresolvedAttachments}',
          'unreadable': '${p.unreadableEntries}',
        },
      ),
      confirmLabel: t('import'),
    );
    if (!ok) return;
    await commitLegacy(_liso, plan);
    if (!mounted) return;
    showSnack(
      context,
      t('imported_n', args: {'n': '${p.items}'}),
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
  }

  Future<void> _inPlace(LegacyInstall install) async {
    final config = ref.read(appConfigProvider);
    LegacyVault vault;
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
      vault = await readInstalledV1WithPhrase(
        install: install,
        v1Mnemonic: phrase.trim(),
      );
    }
    await _previewAndCommit(vault);
    if (mounted) setState(() => _committedInPlace = true);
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

  Future<LegacyCloudObject?> _pickCloudVault(
    LegacyRestoreManifest manifest,
  ) => showDialog<LegacyCloudObject>(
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
      builder: (_) => const _ClaimProDialog(),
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

  Future<void> _guard(Future<void> Function() f) async {
    if (_busy) return;
    try {
      await f();
    } on Object catch (e) {
      if (mounted) showError(context, e);
    }
  }

  @override
  Widget build(BuildContext context) {
    final install =
        ref.watch(legacyInstallProvider).value ?? LegacyInstall.none;
    final cloud = ref.watch(legacyCloudServiceProvider);
    return Scaffold(
      appBar: AppBar(title: Text(t('migrate_from_v1'))),
      body: PageBody(
        child: Column(
          children: [
            if (_busy) const LinearProgressIndicator(),
            Expanded(
              child: ListView(
                padding: const EdgeInsets.all(8),
                children: [
                  Padding(
                    padding: const EdgeInsets.all(8),
                    child: Text(t('migration_intro')),
                  ),
                  if (install.found) ...[
                    SectionTitle(t('this_device')),
                    ListTile(
                      leading: const Icon(Symbols.phone_iphone_rounded),
                      title: Text(t('import_v1_this_device')),
                      subtitle: Text(t('import_v1_this_device_desc')),
                      onTap: () => _guard(() => _inPlace(install)),
                    ),
                    if (_committedInPlace)
                      ListTile(
                        leading: const Icon(Symbols.delete_sweep_rounded),
                        title: Text(t('remove_v1_data')),
                        subtitle: Text(t('remove_v1_data_hint')),
                        onTap: () => _guard(() => _wipe(install)),
                      ),
                  ],
                  SectionTitle(t('v1_cloud_section')),
                  ListTile(
                    key: const Key('migration.cloud_restore'),
                    leading: const Icon(Symbols.cloud_download_rounded),
                    title: Text(t('v1_cloud_restore')),
                    subtitle: Text(t('v1_cloud_restore_desc')),
                    enabled: !_busy,
                    onTap: () => _guard(_fromCloud),
                  ),
                  SectionTitle(t('files')),
                  ListTile(
                    key: const Key('migration.file'),
                    leading: const Icon(Symbols.file_open_rounded),
                    title: Text(t('import_v1_file')),
                    subtitle: Text(t('import_v1_file_desc')),
                    enabled: !_busy,
                    onTap: () => _guard(_fromFile),
                  ),
                  SectionTitle(t('v1_pro_section')),
                  ListTile(
                    key: const Key('migration.pro_claim'),
                    leading: const Icon(Symbols.workspace_premium_rounded),
                    title: Text(t('v1_pro_claim')),
                    subtitle: Text(
                      cloud.canClaimPro
                          ? t('v1_pro_claim_desc')
                          : t('v1_pro_sign_in_needed'),
                    ),
                    enabled: !_busy,
                    onTap: () => _guard(_claimPro),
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

/// Dialog for Path 4 (v1 Pro / Lifetime carry-over): v1 recovery phrase + optional Gumroad key.
class _ClaimProDialog extends StatefulWidget {
  const _ClaimProDialog();

  @override
  State<_ClaimProDialog> createState() => _ClaimProDialogState();
}

class _ClaimProDialogState extends State<_ClaimProDialog> {
  final TextEditingController _phrase = TextEditingController();
  final TextEditingController _gumroad = TextEditingController();

  @override
  void dispose() {
    _phrase.dispose();
    _gumroad.dispose();
    super.dispose();
  }

  void _submit() {
    Navigator.pop(context, (
      phrase: _phrase.text,
      gumroadKey: _gumroad.text,
    ));
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(t('v1_pro_claim')),
    content: SingleChildScrollView(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextField(
            key: const Key('migration.pro_claim.phrase'),
            controller: _phrase,
            autofocus: true,
            maxLines: 3,
            keyboardType: TextInputType.multiline,
            textCapitalization: TextCapitalization.none,
            autocorrect: false,
            enableSuggestions: false,
            enableIMEPersonalizedLearning: false,
            textInputAction: TextInputAction.next,
            style: const TextStyle(fontFamily: 'monospace'),
            decoration: InputDecoration(
              labelText: t('v1_recovery_phrase'),
              helperText: t('v1_phrase_needed'),
            ),
          ),
          const SizedBox(height: 16),
          TextField(
            key: const Key('migration.pro_claim.gumroad'),
            controller: _gumroad,
            textCapitalization: TextCapitalization.characters,
            autocorrect: false,
            enableSuggestions: false,
            enableIMEPersonalizedLearning: false,
            textInputAction: TextInputAction.done,
            style: const TextStyle(fontFamily: 'monospace'),
            decoration: InputDecoration(
              labelText: t('v1_pro_gumroad_key'),
              helperText: t('v1_pro_gumroad_hint'),
            ),
            onSubmitted: (_) => _submit(),
          ),
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: Text(t('cancel')),
      ),
      FilledButton(
        key: const Key('migration.pro_claim.submit'),
        onPressed: _submit,
        child: Text(t('v1_pro_claim_action')),
      ),
    ],
  );
}
