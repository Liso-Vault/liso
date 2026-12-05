// SPDX-License-Identifier: AGPL-3.0-only
import 'dart:async';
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
import '../onboarding/onboarding_layout.dart';
import 'claim_pro_dialog.dart';
import 'legacy_cloud_service.dart';
import 'legacy_detect.dart';

enum _StepPhase {
  loadingLocal,
  needsLocalPhrase,
  chooseRemote,
  readyToImport,
  completed,
}

/// Step 6 of onboarding when upgrading from Liso 1.x: reads the local v1 vault automatically
/// (or offers Liso v1 Cloud / backup file import), previews counts, commits into the new v2
/// vault, and lands the user in a populated vault instead of an empty one.
class OnboardingMigrateScreen extends ConsumerStatefulWidget {
  const OnboardingMigrateScreen({super.key});

  @override
  ConsumerState<OnboardingMigrateScreen> createState() =>
      _OnboardingMigrateScreenState();
}

class _OnboardingMigrateScreenState
    extends ConsumerState<OnboardingMigrateScreen> {
  final _phraseCtl = TextEditingController();
  late _StepPhase _phase;
  LegacyInstall? _install;
  LegacyMigrationPlan? _plan;
  LegacyMigrationPreview? _importedPreview;
  bool _importedFromLocal = false;
  bool _busy = false;
  String? _usedV1Phrase;

  Liso get _liso => ref.read(lisoProvider).requireValue;

  @override
  void initState() {
    super.initState();
    final ob = ref.read(onboardingProvider);
    if (ob.v1PhraseHint != null && ob.v1PhraseHint!.isNotEmpty) {
      _phraseCtl.text = ob.v1PhraseHint!;
      _usedV1Phrase = ob.v1PhraseHint;
    }
    if (ob.legacyMode == OnboardingLegacyMode.inPlace) {
      _phase = _StepPhase.loadingLocal;
      unawaited(_loadInPlace());
    } else {
      _phase = _StepPhase.chooseRemote;
    }
  }

  @override
  void dispose() {
    _phraseCtl.dispose();
    super.dispose();
  }

  Future<void> _loadInPlace() async {
    try {
      final install = await ref.read(legacyInstallProvider.future);
      if (!mounted) return;
      if (!install.found) {
        setState(() => _phase = _StepPhase.chooseRemote);
        return;
      }
      _install = install;
      if (!install.hasPersistence) {
        setState(() => _phase = _StepPhase.needsLocalPhrase);
        return;
      }
      final config = ref.read(appConfigProvider);
      final vault = await readInstalledV1(
        install: install,
        staticKeyBase64: config.legacyHiveKey,
      );
      if (!mounted) return;
      final plan = _liso.legacy.plan(vault);
      setState(() {
        _plan = plan;
        _importedFromLocal = true;
        _phase = _StepPhase.readyToImport;
      });
    } on LegacyException {
      if (mounted) setState(() => _phase = _StepPhase.needsLocalPhrase);
    } on Object catch (e) {
      if (mounted) {
        showError(context, e);
        setState(() => _phase = _StepPhase.needsLocalPhrase);
      }
    }
  }

  Future<void> _unlockLocalWithPhrase() async {
    final install = _install;
    final phrase = LegacyCloudService.normalizeMnemonic(_phraseCtl.text);
    if (install == null || phrase.isEmpty) return;
    setState(() => _busy = true);
    try {
      final vault = await readInstalledV1WithPhrase(
        install: install,
        v1Mnemonic: phrase,
      );
      if (!mounted) return;
      final plan = _liso.legacy.plan(vault, v1Mnemonic: phrase);
      setState(() {
        _usedV1Phrase = phrase;
        _plan = plan;
        _importedFromLocal = true;
        _phase = _StepPhase.readyToImport;
      });
    } on Object catch (e) {
      if (mounted) showError(context, e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _fromCloud() async {
    final hint = _phraseCtl.text.trim();
    final phrase = await textInputDialog(
      context,
      title: t('v1_recovery_phrase'),
      label: t('v1_phrase_needed'),
      initial: hint,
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
    try {
      final manifest = await cloud.fetchRestoreManifest(words);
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

      final vault = await cloud.downloadAndDecryptVaultWithPhrase(
        object: selected,
        v1Mnemonic: words,
      );
      var attachments = const LegacyAttachmentMigrationResult(
        fileIds: {},
        migrated: 0,
        skipped: 0,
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
      final plan = _liso.legacy.plan(
        vault,
        attachmentFileIds: attachments.fileIds,
        v1Mnemonic: words,
      );
      setState(() {
        _usedV1Phrase = words;
        _plan = plan;
        _importedFromLocal = false;
        _phase = _StepPhase.readyToImport;
      });
    } on Object catch (e) {
      if (mounted) showError(context, e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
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
                    leading: const Icon(Symbols.cloud_download_rounded),
                    title: Text(t('v1_cloud_current_vault')),
                    onTap: () => Navigator.pop(c, manifest.vault),
                  ),
                for (var i = 0; i < manifest.backups.length; i++)
                  ListTile(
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

  Future<void> _fromFile() async {
    final f = await pickFileBytes();
    if (f == null || !mounted) return;
    setState(() => _busy = true);
    try {
      LegacyVault? vault;
      String? v1Mnemonic;
      switch (LegacyMigrationService.detect(f.bytes)) {
        case LegacyFileKind.plainVaultJson:
          vault = _liso.legacy.readPlainJson(f.bytes);
        case LegacyFileKind.encrypted:
          final phrase = await textInputDialog(
            context,
            title: t('v1_recovery_phrase'),
            label: t('v1_recovery_phrase_help'),
            initial: _phraseCtl.text.trim(),
            maxLines: 3,
            autocorrect: false,
            enableSuggestions: false,
            enableIMEPersonalizedLearning: false,
            monospace: true,
          );
          if (phrase == null || phrase.trim().isEmpty) return;
          v1Mnemonic = LegacyCloudService.normalizeMnemonic(phrase);
          vault = await readLisoFileWithPhrase(f.bytes, v1Mnemonic);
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
          vault = await readLisoFileWithKeystore(
            liso.bytes,
            utf8.decode(f.bytes),
            pw,
          );
        case LegacyFileKind.cipherToolText:
          showSnack(context, t('v1_cipher_text_hint'));
          return;
        case LegacyFileKind.unknown:
          showSnack(context, t('incorrect_file_format'), kind: SnackKind.error);
          return;
      }
      if (!mounted) return;
      final plan = _liso.legacy.plan(vault, v1Mnemonic: v1Mnemonic);
      setState(() {
        if (v1Mnemonic != null) _usedV1Phrase = v1Mnemonic;
        _plan = plan;
        _importedFromLocal = false;
        _phase = _StepPhase.readyToImport;
      });
    } on Object catch (e) {
      if (mounted) showError(context, e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// Set while the import commits, so "Skip for now" cannot finish onboarding mid-import.
  bool _committing = false;

  Future<void> _commitPlan() async {
    final plan = _plan;
    if (plan == null || _committing) return;
    setState(() => _committing = true);
    final LegacyMigrationPreview preview;
    try {
      preview = await commitLegacy(_liso, plan);
    } finally {
      if (mounted) setState(() => _committing = false);
    }
    final accountId = _liso.account?.accountId;
    if (_importedFromLocal && accountId != null) {
      ref.read(prefsProvider).markLegacyInPlaceImported(accountId);
      ref.read(legacyPromptRevisionProvider.notifier).bump();
    }
    if (!mounted) return;
    setState(() {
      _importedPreview = preview;
      _plan = null;
      _phase = _StepPhase.completed;
    });
  }

  Future<void> _claimPro() async {
    final cloud = ref.read(legacyCloudServiceProvider);
    if (!cloud.canClaimPro) {
      showSnack(context, t('v1_pro_sign_in_needed'));
      return;
    }
    FocusManager.instance.primaryFocus?.unfocus();
    final input = await showDialog<({String phrase, String gumroadKey})>(
      context: context,
      builder: (_) => ClaimProDialog(
        initialPhrase: _usedV1Phrase ?? _phraseCtl.text.trim(),
      ),
    );
    if (input == null || input.phrase.trim().isEmpty || !mounted) return;
    setState(() => _busy = true);
    try {
      final result = await cloud.claimProCarryOver(
        v1Mnemonic: input.phrase,
        gumroadLicenseKey: input.gumroadKey,
      );
      await _liso.entitlements();
      // Unlock Premium features now instead of after a restart.
      ref
        ..invalidate(cloudPlanProvider)
        ..invalidate(billingStatusProvider);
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
    } on Object catch (e) {
      if (mounted) showError(context, e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _finish() {
    _phraseCtl.clear();
    _usedV1Phrase = null;
    ref.read(onboardingProvider.notifier).finish();
  }

  @override
  Widget build(BuildContext context) {
    final ob = ref.watch(onboardingProvider);
    final cloud = ref.watch(legacyCloudServiceProvider);
    final isLocalMode = ob.legacyMode == OnboardingLegacyMode.inPlace;

    final String title;
    final String subtitle;
    final IconData icon;
    switch (_phase) {
      case _StepPhase.completed:
        icon = Symbols.check_circle_rounded;
        title = t('v1_migration_complete_title');
        subtitle = t(
          'imported_n',
          args: {'n': '${_importedPreview?.items ?? 0}'},
        );
      case _StepPhase.readyToImport:
        icon = Symbols.history_rounded;
        title = t('v1_vault_ready_title');
        subtitle = isLocalMode
            ? t('onboarding_migrate_subtitle_local')
            : t('onboarding_migrate_subtitle_remote');
      case _StepPhase.loadingLocal:
      case _StepPhase.needsLocalPhrase:
      case _StepPhase.chooseRemote:
        icon = Symbols.history_rounded;
        title = t('onboarding_migrate_title');
        subtitle = isLocalMode
            ? t('onboarding_migrate_subtitle_local')
            : t('onboarding_migrate_subtitle_remote');
    }

    final actions = <Widget>[
      if (_phase == _StepPhase.readyToImport && _plan != null) ...[
        BusyButton(
          key: const Key('onboarding.migrate.import'),
          label: t(
            'import_n_items_open_vault',
            args: {'n': formatCount(_plan!.preview.items)},
          ),
          icon: Symbols.download_done_rounded,
          onPressed: _commitPlan,
        ),
        TextButton(
          key: const Key('onboarding.migrate.skip'),
          onPressed: _committing ? null : _finish,
          child: Text(t('skip_for_now')),
        ),
      ] else if (_phase == _StepPhase.needsLocalPhrase) ...[
        BusyButton(
          key: const Key('onboarding.migrate.unlock_local'),
          label: t('unlock_v1_vault'),
          onPressed: _unlockLocalWithPhrase,
        ),
        TextButton(
          key: const Key('onboarding.migrate.skip'),
          onPressed: _finish,
          child: Text(t('skip_for_now')),
        ),
      ] else if (_phase == _StepPhase.completed) ...[
        if (cloud.canClaimPro)
          OutlinedButton.icon(
            key: const Key('onboarding.migrate.claim_pro'),
            icon: const Icon(Symbols.workspace_premium_rounded),
            onPressed: _busy ? null : _claimPro,
            label: Text(t('v1_pro_claim')),
          ),
        FilledButton(
          key: const Key('onboarding.migrate.open'),
          style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
          onPressed: _finish,
          child: Text(t('open_my_vault')),
        ),
      ] else ...[
        TextButton(
          key: const Key('onboarding.migrate.skip'),
          onPressed: _finish,
          child: Text(t('skip_for_now')),
        ),
      ],
    ];

    return AuthScaffold(
      step: 3,
      steps: 3,
      showBack: false,
      icon: icon,
      title: title,
      subtitle: subtitle,
      actions: actions,
      children: [
        if (_busy) ...[
          const LinearProgressIndicator(),
          const SizedBox(height: 16),
        ],
        switch (_phase) {
          _StepPhase.loadingLocal => Padding(
            padding: const EdgeInsets.symmetric(vertical: 32),
            child: Column(
              children: [
                const CircularProgressIndicator(),
                const SizedBox(height: 16),
                Text(t('reading_v1_vault')),
              ],
            ),
          ),
          _StepPhase.needsLocalPhrase => Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Callout(
                icon: Symbols.key_rounded,
                text: t('v1_phrase_unlock_desc'),
              ),
              const SizedBox(height: 16),
              TextField(
                key: const Key('onboarding.migrate.v1_phrase'),
                controller: _phraseCtl,
                autofocus: true,
                minLines: 3,
                maxLines: 4,
                keyboardType: TextInputType.multiline,
                textCapitalization: TextCapitalization.none,
                autocorrect: false,
                enableSuggestions: false,
                enableIMEPersonalizedLearning: false,
                style: const TextStyle(fontFamily: 'monospace', fontSize: 16),
                decoration: InputDecoration(
                  labelText: t('v1_recovery_phrase'),
                  alignLabelWithHint: true,
                ),
              ),
            ],
          ),
          _StepPhase.chooseRemote => Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              ChoiceCard(
                key: const Key('onboarding.migrate.cloud'),
                icon: Symbols.cloud_download_rounded,
                title: t('v1_cloud_restore'),
                description: t('v1_cloud_restore_desc'),
                onTap: _busy ? null : _fromCloud,
              ),
              const SizedBox(height: 12),
              ChoiceCard(
                key: const Key('onboarding.migrate.file'),
                icon: Symbols.file_open_rounded,
                title: t('import_v1_file'),
                description: t('import_v1_file_desc'),
                onTap: _busy ? null : _fromFile,
              ),
            ],
          ),
          _StepPhase.readyToImport => Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (_plan != null)
                Callout(
                  key: const Key('onboarding.migrate.preview'),
                  icon: Symbols.inventory_2_rounded,
                  title: t('v1_vault_ready_title'),
                  text: t(
                    'migration_preview',
                    args: {
                      'items': formatCount(_plan!.preview.items),
                      'trashed': '${_plan!.preview.trashed}',
                      'folders': '${_plan!.preview.folders}',
                      'templates': '${_plan!.preview.templates}',
                      'attachments': '${_plan!.preview.unresolvedAttachments}',
                      'unreadable': '${_plan!.preview.unreadableEntries}',
                    },
                  ),
                ),
              if (_importedFromLocal) ...[
                const SizedBox(height: 12),
                Callout(
                  icon: Symbols.verified_user_rounded,
                  text: t('v1_migration_files_kept_note'),
                ),
              ],
            ],
          ),
          _StepPhase.completed => Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (_importedFromLocal)
                Callout(
                  key: const Key('onboarding.migrate.kept_note'),
                  icon: Symbols.verified_user_rounded,
                  text: t('v1_migration_files_kept_note'),
                ),
              if (_importedPreview?.hasSeedItem ?? false) ...[
                const SizedBox(height: 12),
                Callout(
                  key: const Key('onboarding.migrate.seed_notice'),
                  icon: Symbols.wallet_rounded,
                  tone: CalloutTone.warning,
                  title: t('legacy_wallet_title'),
                  text: t('legacy_wallet_notice'),
                ),
              ],
            ],
          ),
        },
      ],
    );
  }
}
