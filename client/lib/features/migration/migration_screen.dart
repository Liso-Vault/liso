// SPDX-License-Identifier: AGPL-3.0-only
import 'dart:convert';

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
import 'legacy_detect.dart';

/// Liso 1.x migration (PLAN §8.3): path 1 (in place, official builds) and path 3 (files:
/// `.liso` + v1 phrase or `.wallet.json` + password, plaintext `.json`). Counts are shown before
/// anything is written; the v1 phrase is kept only inside the "Liso v1 wallet (legacy)" item.
class MigrationScreen extends ConsumerStatefulWidget {
  const MigrationScreen({super.key});

  @override
  ConsumerState<MigrationScreen> createState() => _MigrationScreenState();
}

class _MigrationScreenState extends ConsumerState<MigrationScreen> {
  bool _committedInPlace = false;

  Liso get _liso => ref.read(lisoProvider).requireValue;

  Future<void> _previewAndCommit(
    LegacyVault vault, {
    String? v1Mnemonic,
  }) async {
    final plan = _liso.legacy.plan(vault, v1Mnemonic: v1Mnemonic);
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
    );
    if (phrase == null || phrase.trim().isEmpty) return;
    final words = phrase.trim().split(RegExp(r'\s+')).join(' ');
    await _previewAndCommit(
      await readLisoFileWithPhrase(f.bytes, words),
      v1Mnemonic: words,
    );
  }

  Future<void> _guard(Future<void> Function() f) async {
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
    return Scaffold(
      appBar: AppBar(title: Text(t('migrate_from_v1'))),
      body: PageBody(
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
            SectionTitle(t('files')),
            ListTile(
              key: const Key('migration.file'),
              leading: const Icon(Symbols.file_open_rounded),
              title: Text(t('import_v1_file')),
              subtitle: Text(t('import_v1_file_desc')),
              onTap: () => _guard(_fromFile),
            ),
          ],
        ),
      ),
    );
  }
}
