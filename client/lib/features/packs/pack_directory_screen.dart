// SPDX-License-Identifier: AGPL-3.0-only
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:liso_contracts/liso_contracts.dart';
import 'package:liso_packs/liso_packs.dart';
import 'package:material_ui/material_ui.dart';
import 'package:material_symbols_icons/symbols.dart';

import '../../core/file_io.dart';
import '../../core/packs_cache.dart';
import '../../core/packs_loader.dart';
import '../../l10n/l10n.dart';
import '../../state/providers.dart';
import '../../state/vault_repository.dart';
import '../../ui/adaptive_sheet.dart';
import '../../ui/dialogs.dart';
import '../../ui/humane_time.dart' show formatCount;
import '../../ui/snack.dart';
import '../../ui/widgets.dart';
import '../settings/settings_tiles.dart';
import 'blueprint_applier.dart';
import 'gallery_client.dart';
import '../../ui/insets.dart';
import '../../ui/edge_fade.dart';
import '../../core/crypto_features.dart';

/// Loaded content packs ("everything you add is a pack"): manage bundled first-party packs,
/// browse and filter the community pack gallery, preview/install packs by URL with domain-safety
/// warnings, and check local pack bundles with the same rules as `pack-check`.
class PackDirectoryScreen extends ConsumerStatefulWidget {
  const PackDirectoryScreen({
    super.key,
    this.galleryUrl = defaultPackGalleryUrl,
    this.galleryClient,
  });

  /// Initial URL of the gallery index (`packs.json`). Can be changed at runtime.
  final String galleryUrl;

  /// Optional client override (primarily for tests or custom transports).
  final PackGalleryClient? galleryClient;

  @override
  ConsumerState<PackDirectoryScreen> createState() =>
      _PackDirectoryScreenState();
}

class _PackDirectoryScreenState extends ConsumerState<PackDirectoryScreen> {
  late Set<String> _disabled = ref.read(prefsProvider).disabledPacks;
  late String _galleryUrl = widget.galleryUrl;
  late final PackGalleryClient _client =
      widget.galleryClient ?? HttpPackGalleryClient();
  final TextEditingController _searchCtrl = TextEditingController();

  String _query = '';
  GalleryTrustTier? _trustFilter;
  String? _categoryFilter;

  bool _loadingGallery = false;
  String? _galleryError;
  List<GalleryPackEntry> _galleryPacks = const [];
  final Set<String> _installedCommunityIds = {};
  final Set<String> _appliedBlueprintIds = {};
  final Set<String> _applyingBlueprintIds = {};

  static const _appliedBlueprintsMetaKey = 'packs.applied_blueprints';

  @override
  void initState() {
    super.initState();
    for (final p in ref.read(packsProvider).packs) {
      if (p.trust != PackTrust.firstParty) {
        _installedCommunityIds.add(p.id);
      }
    }
    _loadAppliedBlueprints();
    _loadGallery();
  }

  Future<void> _loadAppliedBlueprints() async {
    final liso = ref.read(lisoOrNullProvider);
    if (liso == null) return;
    try {
      final raw = await liso.config.store.getMeta(_appliedBlueprintsMetaKey);
      if (raw == null || raw.isEmpty || !mounted) return;
      final decoded = jsonDecode(raw);
      if (decoded is List) {
        setState(() {
          for (final id in decoded) {
            if (id is String && id.isNotEmpty) _appliedBlueprintIds.add(id);
          }
        });
      }
    } on Object {
      // Ignore malformed meta; user can still apply blueprints normally.
    }
  }

  bool _isPackInstalled(String packId) {
    if (_installedCommunityIds.contains(packId)) return true;
    return ref.read(packsProvider).packs.any((p) => p.id == packId);
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadGallery() async {
    final uri = parseSafePackUri(_galleryUrl);
    if (uri == null) {
      setState(() {
        _loadingGallery = false;
        _galleryError = t('pack_invalid_url');
      });
      return;
    }
    setState(() {
      _loadingGallery = true;
      _galleryError = null;
    });
    try {
      final index = await _client.fetchIndex(uri);
      if (!mounted) return;
      setState(() {
        _galleryPacks = index.packs;
        _loadingGallery = false;
      });
    } on Object {
      if (!mounted) return;
      setState(() {
        _loadingGallery = false;
        _galleryError = t('pack_gallery_load_failed');
      });
    }
  }

  void _toggle(String id, bool on) {
    setState(
      () => _disabled = on ? ({..._disabled}..remove(id)) : {..._disabled, id},
    );
    ref.read(prefsProvider).disabledPacks = _disabled;
    showSnack(context, t('pack_change_next_launch'));
  }

  Future<void> _check() async {
    final f = await pickFileBytes(extensions: const ['json']);
    if (f == null || !mounted) return;
    PackCheckResult r;
    try {
      r = PackValidator.check(decodePackBundle(utf8.decode(f.bytes)));
    } on Object {
      showSnack(context, t('incorrect_file_format'), kind: SnackKind.error);
      return;
    }
    if (!mounted) return;
    await showAdaptiveSheet<void>(
      context,
      title: r.ok ? t('pack_check_passed') : t('pack_check_failed'),
      builder: (_) => ListView(
        shrinkWrap: true,
        children: [
          ListTile(
            title: Text(r.packTitle ?? r.packId ?? '-'),
            subtitle: Text(r.packId ?? ''),
          ),
          for (final i in [...r.errors, ...r.warnings])
            ListTile(
              leading: Icon(
                r.errors.contains(i)
                    ? Symbols.error_rounded
                    : Symbols.warning_rounded,
              ),
              title: Text(i.code),
              subtitle: Text(
                [i.message, if (i.file != null) i.file!].join('\n'),
              ),
            ),
        ],
      ),
    );
  }

  Future<void> _configureGallerySource() async {
    final updated = await showAdaptiveSheet<String>(
      context,
      title: t('pack_gallery_source'),
      builder: (c) => _UrlPromptBody(
        initialValue: _galleryUrl,
        inputKey: const Key('gallery_source_input'),
        confirmKey: const Key('gallery_source_save'),
        confirmLabel: t('confirm'),
        icon: Symbols.public_rounded,
      ),
    );
    if (updated == null || !mounted) return;
    if (parseSafePackUri(updated) == null) {
      showSnack(context, t('pack_invalid_url'), kind: SnackKind.error);
      return;
    }
    setState(() => _galleryUrl = updated);
    await _loadGallery();
  }

  Future<void> _installFromUrlDialog() async {
    final urlText = await showAdaptiveSheet<String>(
      context,
      title: t('pack_install_from_url'),
      builder: (c) => _UrlPromptBody(
        initialValue: '',
        inputKey: const Key('install_url_input'),
        confirmKey: const Key('install_url_preview'),
        confirmLabel: t('preview'),
        icon: Symbols.link_rounded,
      ),
    );
    if (urlText == null || !mounted) return;
    final uri = parseSafePackUri(urlText);
    if (uri == null) {
      showSnack(context, t('pack_invalid_url'), kind: SnackKind.error);
      return;
    }
    await _previewAndInstallFromBundleUri(
      uri,
      trustTier: GalleryTrustTier.community,
    );
  }

  Future<void> _previewAndInstallFromBundleUri(
    Uri uri, {
    required GalleryTrustTier trustTier,
    GalleryPackEntry? galleryEntry,
  }) async {
    List<PackFile> files;
    PackCheckResult check;
    try {
      final raw = await _client.fetchPackBundle(uri);
      files = decodePackBundle(raw);
      check = PackValidator.check(files, trust: trustTier.packTrust);
    } on Object {
      if (!mounted) return;
      showSnack(context, t('incorrect_file_format'), kind: SnackKind.error);
      return;
    }
    if (!mounted) return;
    final hasDomainRules =
        (galleryEntry?.hasDomainRules ?? false) ||
        (check.documents['domains']?.isNotEmpty ?? false) ||
        files.any((f) => f.path.startsWith('dev.liso/domains/'));
    final requiresDomainAck =
        trustTier != GalleryTrustTier.firstParty && hasDomainRules;
    final installed = await _showPreviewSheet(
      title: galleryEntry?.title ?? check.packTitle ?? check.packId ?? '-',
      packId: galleryEntry?.id ?? check.packId ?? '-',
      version: galleryEntry?.version ?? check.pluginVersion ?? '0.0.0',
      summary: galleryEntry?.summary ?? '',
      author: galleryEntry?.author,
      license: galleryEntry?.license,
      sha256: galleryEntry?.sha256,
      signature: galleryEntry?.signature,
      trustTier: trustTier,
      checkResult: check,
      requiresDomainAck: requiresDomainAck,
      canInstall: check.ok && check.packId != null,
    );
    if (installed != true || !mounted) return;
    try {
      final registry = ref.read(packsProvider);
      final loaded = registry.loadFiles(files, trust: trustTier.packTrust);
      try {
        await saveCommunityPackBundle(loaded.id, encodePackBundle(files));
      } on Object {
        // Best-effort local bundle cache (no-op in web or unit tests without path_provider).
      }
      await _persistInstalledPack(
        packId: loaded.id,
        version: loaded.version,
        source: galleryEntry != null ? PackSource.gallery : PackSource.url,
        sourceUrl: uri.toString(),
        commitSha: galleryEntry?.commit,
      );
      if (!mounted) return;
      setState(() => _installedCommunityIds.add(loaded.id));
      showSnack(context, t('pack_installed'));
    } on Object {
      if (mounted) {
        showSnack(context, t('pack_check_failed'), kind: SnackKind.error);
      }
    }
  }

  Future<void> _persistInstalledPack({
    required String packId,
    required String version,
    required PackSource source,
    String? sourceUrl,
    String? commitSha,
  }) async {
    final liso = ref.read(lisoOrNullProvider);
    if (liso == null || !liso.isUnlocked) return;
    final now = liso.clock.nowMs();
    final existing = liso.engine
        .payloads<InstalledPackRecord>(liso.personalVaultId)
        .where((p) => p.packId == packId)
        .firstOrNull;
    final record = InstalledPackRecord(
      schema: LisoRecordSchemas.installedPack,
      packId: packId,
      version: version,
      commitSha: commitSha,
      source: source,
      sourceUrl: sourceUrl,
      enabled: true,
      userModifiedTemplates: existing?.userModifiedTemplates ?? const [],
      installedAt: existing?.installedAt ?? now,
      updatedAt: now,
    );
    await liso.engine.put(
      liso.personalVaultId,
      record,
      recordId: 'pack.$packId',
    );
  }

  final Set<String> _uninstallingIds = {};

  Future<void> _uninstallCommunityPack(String packId, String title) async {
    if (_uninstallingIds.contains(packId)) return;
    final ok = await confirmDialog(
      context,
      title: title,
      message: t('pack_uninstall_desc'),
      confirmLabel: t('pack_uninstall'),
      destructive: true,
    );
    if (!ok || !mounted || !_uninstallingIds.add(packId)) return;
    setState(() {});
    try {
      await _removeCommunityPack(packId);
    } finally {
      if (mounted) setState(() => _uninstallingIds.remove(packId));
    }
  }

  Future<void> _removeCommunityPack(String packId) async {
    ref.read(packsProvider).unload(packId);
    try {
      await deleteCommunityPackBundle(packId);
    } on Object {
      // Best-effort cache cleanup.
    }
    final liso = ref.read(lisoOrNullProvider);
    if (liso != null && liso.isUnlocked) {
      try {
        await liso.engine.delete(liso.personalVaultId, 'pack.$packId');
      } on Object {
        // best effort if not previously persisted
      }
    }
    if (!mounted) return;
    setState(() => _installedCommunityIds.remove(packId));
  }

  Future<void> _applyBlueprint(Map<String, Object?> bp) async {
    final liso = ref.read(lisoOrNullProvider);
    if (liso == null || !liso.isUnlocked) return;
    final summary = summarizeBlueprint(bp);
    if (_appliedBlueprintIds.contains(summary.id) ||
        _applyingBlueprintIds.contains(summary.id)) {
      return;
    }
    final ok = await confirmDialog(
      context,
      title: summary.title,
      message: t(
        'import_preview',
        args: {
          'items': formatCount(summary.itemCount),
          'folders': formatCount(summary.folderCount),
          'skipped': '0',
        },
      ),
      confirmLabel: t('pack_install'),
    );
    if (!ok || !mounted) return;
    setState(() => _applyingBlueprintIds.add(summary.id));
    try {
      final vaultId =
          ref.read(vaultRepositoryProvider)?.defaultVaultId() ??
          liso.personalVaultId;
      final res = await applyPackBlueprint(liso, bp, vaultId: vaultId);
      if (!mounted) return;
      _appliedBlueprintIds.add(summary.id);
      await liso.config.store.putMeta(
        _appliedBlueprintsMetaKey,
        jsonEncode(_appliedBlueprintIds.toList()),
      );
      if (!mounted) return;
      ref.read(vaultRevisionProvider.notifier).bump();
      showSnack(
        context,
        t(
          'imported_n',
          args: {'n': '${res.itemsCreated + res.foldersCreated}'},
        ),
        kind: SnackKind.success,
      );
    } finally {
      if (mounted) {
        setState(() => _applyingBlueprintIds.remove(summary.id));
      }
    }
  }

  Future<void> _previewGalleryEntry(GalleryPackEntry entry) async {
    final bundleUrl = entry.bundleUrl;
    if (bundleUrl != null) {
      final uri = parseSafePackUri(bundleUrl);
      if (uri != null) {
        await _previewAndInstallFromBundleUri(
          uri,
          trustTier: entry.trustTier,
          galleryEntry: entry,
        );
        return;
      }
    }
    final requiresDomainAck = entry.isNonFirstParty && entry.hasDomainRules;
    final alreadyInstalled = _isPackInstalled(entry.id);
    await _showPreviewSheet(
      title: entry.title,
      packId: entry.id,
      version: entry.version,
      summary: entry.summary,
      author: entry.author,
      license: entry.license,
      sha256: entry.sha256,
      signature: entry.signature,
      trustTier: entry.trustTier,
      checkResult: null,
      requiresDomainAck: requiresDomainAck,
      // Entries without a downloadable bundleUrl can only be previewed, not installed.
      canInstall: false,
      isInstalled: alreadyInstalled,
    );
  }

  Future<bool?> _showPreviewSheet({
    required String title,
    required String packId,
    required String version,
    required String summary,
    required String? author,
    required String? license,
    required String? sha256,
    required String? signature,
    required GalleryTrustTier trustTier,
    required PackCheckResult? checkResult,
    required bool requiresDomainAck,
    required bool canInstall,
    bool isInstalled = false,
  }) {
    var domainAck = !requiresDomainAck;
    return showAdaptiveSheet<bool>(
      context,
      title: title,
      builder: (c) => StatefulBuilder(
        builder: (c, setModalState) {
          final scheme = Theme.of(c).colorScheme;
          final metaParts = [
            packId,
            version,
            if (author != null && author.isNotEmpty) author,
            if (license != null && license.isNotEmpty) license,
          ];
          return SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(24, 8, 24, 24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [_TrustBadge(tier: trustTier)],
                ),
                if (summary.isNotEmpty) ...[
                  const SizedBox(height: 12),
                  Text(summary),
                ],
                const SizedBox(height: 8),
                Text(
                  metaParts.join(' · '),
                  style: Theme.of(c).textTheme.bodySmall
                      ?.copyWith(color: scheme.onSurfaceVariant),
                ),
                if (sha256 != null && sha256.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  Text(
                    t(
                      'pack_sha256',
                      args: {
                        'hash': sha256.substring(
                          0,
                          sha256.length > 16 ? 16 : sha256.length,
                        ),
                      },
                    ),
                    style: Theme.of(c).textTheme.bodySmall?.copyWith(
                      fontFamily: 'monospace',
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ],
                if (signature != null && signature.isNotEmpty) ...[
                  const SizedBox(height: 4),
                  Row(
                    children: [
                      Icon(
                        Symbols.verified_rounded,
                        size: 16,
                        color: scheme.primary,
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          t('pack_signed_ed25519'),
                          style: Theme.of(c).textTheme.bodySmall
                              ?.copyWith(color: scheme.primary),
                        ),
                      ),
                    ],
                  ),
                ],
                if (requiresDomainAck) ...[
                  const SizedBox(height: 16),
                  Material(
                    key: const Key('domain_equivalence_warning'),
                    color: scheme.errorContainer,
                    borderRadius: BorderRadius.circular(12),
                    child: Padding(
                      padding: const EdgeInsets.all(12),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Icon(
                                Symbols.warning_rounded,
                                color: scheme.onErrorContainer,
                                size: 20,
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  t('pack_domain_warning_title'),
                                  style: Theme.of(c).textTheme.titleSmall
                                      ?.copyWith(
                                        color: scheme.onErrorContainer,
                                        fontWeight: FontWeight.w700,
                                      ),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 8),
                          Text(
                            t('pack_domain_warning_body'),
                            style: Theme.of(c).textTheme.bodySmall
                                ?.copyWith(color: scheme.onErrorContainer),
                          ),
                          const SizedBox(height: 4),
                          CheckboxListTile(
                            key: const Key('domain_warning_ack_checkbox'),
                            value: domainAck,
                            contentPadding: EdgeInsets.zero,
                            controlAffinity: ListTileControlAffinity.leading,
                            title: Text(
                              t('pack_domain_warning_ack'),
                              style: Theme.of(c).textTheme.bodySmall
                                  ?.copyWith(color: scheme.onErrorContainer),
                            ),
                            onChanged: (v) =>
                                setModalState(() => domainAck = v ?? false),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
                if (checkResult != null) ...[
                  const SizedBox(height: 12),
                  for (final issue in [
                    ...checkResult.errors,
                    ...checkResult.warnings,
                  ])
                    ListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      leading: Icon(
                        checkResult.errors.contains(issue)
                            ? Symbols.error_rounded
                            : Symbols.warning_rounded,
                        size: 20,
                      ),
                      title: Text(issue.code),
                      subtitle: Text(
                        [
                          issue.message,
                          if (issue.file != null) issue.file!,
                        ].join('\n'),
                      ),
                    ),
                ],
                const SizedBox(height: 16),
                Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    TextButton(
                      onPressed: () => Navigator.of(c).pop(false),
                      child: Text(t('close')),
                    ),
                    if (isInstalled) ...[
                      const SizedBox(width: 8),
                      FilledButton(
                        key: const Key('pack_confirm_install_btn'),
                        onPressed: null,
                        child: Text(t('pack_installed')),
                      ),
                    ] else if (canInstall) ...[
                      const SizedBox(width: 8),
                      FilledButton(
                        key: const Key('pack_confirm_install_btn'),
                        onPressed: domainAck
                            ? () => Navigator.of(c).pop(true)
                            : null,
                        child: Text(t('pack_install')),
                      ),
                    ],
                  ],
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  Future<void> _exportSetupAsPack() async {
    final liso = ref.read(lisoOrNullProvider);
    if (liso == null || !liso.isUnlocked) return;
    final folders = liso.folders.list(liso.personalVaultId);
    final customTemplates = liso.engine
        .payloads<TemplateRecord>(liso.personalVaultId)
        .toList();
    final bundle = buildUserSetupPackBundle(
      folderNames: [for (final f in folders) f.nameValue],
      customTemplates: customTemplates,
    );
    final bytes = utf8.encode(
      '${const JsonEncoder.withIndent('  ').convert(bundle)}\n',
    );
    if (await saveBytes(
          'liso-setup.lisopack.json',
          bytes,
          mime: 'application/json',
        ) &&
        mounted) {
      showSnack(context, t('export_successful'), kind: SnackKind.success);
    }
  }

  bool _matchesQuery(String haystack) {
    if (_query.isEmpty) return true;
    return haystack.toLowerCase().contains(_query.toLowerCase());
  }

  List<String> _availableCategories(List<LoadedPack> loadedPacks) {
    final cats = <String>{};
    for (final p in _galleryPacks) {
      cats.addAll(p.effectiveCategories);
    }
    for (final p in loadedPacks) {
      if (p.templates.isNotEmpty) cats.add('templates');
      if (p.domains.isNotEmpty) cats.add('domains');
      if (p.audits.isNotEmpty) cats.add('audits');
      if (p.importers.isNotEmpty) cats.add('importers');
      if (p.themes.isNotEmpty) cats.add('themes');
      if (p.policies.isNotEmpty) cats.add('policies');
    }
    final sorted = cats.toList()..sort();
    return sorted;
  }

  List<String> _loadedPackCategories(LoadedPack p) => [
    if (p.templates.isNotEmpty) 'templates',
    if (p.domains.isNotEmpty) 'domains',
    if (p.audits.isNotEmpty) 'audits',
    if (p.importers.isNotEmpty) 'importers',
    if (p.themes.isNotEmpty) 'themes',
    if (p.policies.isNotEmpty) 'policies',
  ];

  GalleryTrustTier _tierForPackTrust(PackTrust trust) => switch (trust) {
    PackTrust.firstParty => GalleryTrustTier.firstParty,
    PackTrust.reviewed => GalleryTrustTier.reviewed,
    PackTrust.thirdParty => GalleryTrustTier.community,
  };

  @override
  Widget build(BuildContext context) {
    final packs = ref.watch(packsProvider).packs;
    final loadedIds = {for (final p in packs) p.id};
    final categories = _availableCategories(packs);

    final filteredLoaded = packs.where((p) {
      final tier = _tierForPackTrust(p.trust);
      if (_trustFilter != null && tier != _trustFilter) return false;
      if (_categoryFilter != null &&
          !_loadedPackCategories(p).contains(_categoryFilter)) {
        return false;
      }
      return _matchesQuery('${p.title} ${p.summary} ${p.id}');
    }).toList();

    final filteredGallery = _galleryPacks.where((e) {
      if (!cryptoFeaturesAvailable && e.id == web3KitPackId) return false;
      if (e.bundled && loadedIds.contains(e.id)) return false;
      if (_trustFilter != null && e.trustTier != _trustFilter) return false;
      if (_categoryFilter != null &&
          !e.effectiveCategories.contains(_categoryFilter)) {
        return false;
      }
      return _matchesQuery(
        '${e.title} ${e.summary} ${e.id} ${e.author ?? ''} ${e.effectiveCategories.join(' ')}',
      );
    }).toList();

    return Scaffold(
      appBar: SettingsAppBar(
        title: t('pack_directory'),
        actions: [
          IconButton(
            key: const Key('pack_export_setup_btn'),
            tooltip: t('share_setup_as_pack'),
            icon: const Icon(Symbols.ios_share_rounded),
            onPressed: _exportSetupAsPack,
          ),
          IconButton(
            key: const Key('install_from_url_btn'),
            tooltip: t('pack_install_from_url'),
            icon: const Icon(Symbols.link_rounded),
            onPressed: _installFromUrlDialog,
          ),
          IconButton(
            key: const Key('gallery_source_btn'),
            tooltip: t('pack_gallery_source'),
            icon: const Icon(Symbols.tune_rounded),
            onPressed: _configureGallerySource,
          ),
          IconButton(
            key: const Key('gallery_refresh_btn'),
            tooltip: t('retry'),
            icon: const Icon(Symbols.refresh_rounded),
            onPressed: _loadGallery,
          ),
        ],
      ),
      floatingActionButton: GradientFab(
        onPressed: _check,
        icon: const Icon(Symbols.fact_check_rounded),
        label: Text(t('check_pack')),
      ),
      body: PageBody(
        child: FutureBuilder<List<String>>(
          future: bundledPackNames(),
          builder: (context, snap) {
            final names = snap.data ?? const <String>[];
            final disabledBundled = [
              for (final n in names)
                if (!loadedIds.contains('dev.liso.$n') &&
                    (cryptoFeaturesAvailable || n != web3KitPackName) &&
                    (_trustFilter == null ||
                        _trustFilter == GalleryTrustTier.firstParty) &&
                    _categoryFilter == null &&
                    _matchesQuery('dev.liso.$n $n'))
                  n,
            ];
            final blueprints = ref.watch(packsProvider).blueprints;
            final visibleBlueprints = [
              for (final bp in blueprints)
                if (_matchesQuery(
                  '${summarizeBlueprint(bp).title} '
                  '${summarizeBlueprint(bp).description} '
                  '${summarizeBlueprint(bp).id}',
                ))
                  bp,
            ];
            return ListView(
              padding: EdgeInsets.only(bottom: bottomInset(context, extra: 88)),
              children: [
                SettingsNote(t('pack_directory_desc'), top: 12),
                SettingsBlock(
                  child: TextField(
                    key: const Key('pack_search_field'),
                    controller: _searchCtrl,
                    autocorrect: false,
                    textInputAction: TextInputAction.search,
                    decoration: InputDecoration(
                      hintText: t('pack_search_hint'),
                      prefixIcon: const Icon(Symbols.search_rounded),
                      suffixIcon: _query.isEmpty
                          ? null
                          : IconButton(
                              icon: const Icon(Symbols.close_rounded),
                              onPressed: () {
                                _searchCtrl.clear();
                                setState(() => _query = '');
                              },
                            ),
                    ).pill(context),
                    onChanged: (v) => setState(() => _query = v.trim()),
                  ),
                ),
                EdgeFade(
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    padding: const EdgeInsets.symmetric(horizontal: 20),
                    child: Row(
                      children: [
                        FilterChip(
                          key: const Key('trust_filter_all'),
                          label: Text(t('all')),
                          selected: _trustFilter == null,
                          onSelected: (_) =>
                              setState(() => _trustFilter = null),
                        ),
                        const SizedBox(width: 8),
                        for (final tier in GalleryTrustTier.values) ...[
                          FilterChip(
                            key: Key('trust_filter_${tier.name}'),
                            label: Text(t(tier.l10nKey)),
                            selected: _trustFilter == tier,
                            onSelected: (selected) => setState(
                              () => _trustFilter = selected ? tier : null,
                            ),
                          ),
                          const SizedBox(width: 8),
                        ],
                      ],
                    ),
                  ),
                ),
                if (categories.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  EdgeFade(
                    child: SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      padding: const EdgeInsets.symmetric(horizontal: 20),
                      child: Row(
                        children: [
                          FilterChip(
                            key: const Key('category_filter_all'),
                            label: Text(t('all')),
                            selected: _categoryFilter == null,
                            onSelected: (_) =>
                                setState(() => _categoryFilter = null),
                          ),
                          const SizedBox(width: 8),
                          for (final cat in categories) ...[
                            FilterChip(
                              key: Key('category_filter_$cat'),
                              label: Text(cat),
                              selected: _categoryFilter == cat,
                              onSelected: (selected) => setState(
                                () => _categoryFilter = selected ? cat : null,
                              ),
                            ),
                            const SizedBox(width: 8),
                          ],
                        ],
                      ),
                    ),
                  ),
                ],
                SettingsSectionHeader(t('pack_bundled_section')),
                SettingsSection(
                  topPadding: 0,
                  children: [
                    for (final p in filteredLoaded)
                      _PackTile(
                        icon: Symbols.extension_rounded,
                        title: p.title,
                        badge: _TrustBadge(tier: _tierForPackTrust(p.trust)),
                        subtitle: '${p.summary}\n${p.id} · ${p.version}',
                        trailing: corePackIds.contains(p.id)
                            ? Tooltip(
                                message: t('core_pack'),
                                child: Icon(
                                  Symbols.lock_rounded,
                                  size: 20,
                                  color: SettingsAccent.slate(context),
                                ),
                              )
                            : _installedCommunityIds.contains(p.id)
                            ? TextButton(
                                onPressed: _uninstallingIds.contains(p.id)
                                    ? null
                                    : () => _uninstallCommunityPack(
                                        p.id,
                                        p.title,
                                      ),
                                child: Text(t('pack_uninstall')),
                              )
                            : Switch.adaptive(
                                value: !_disabled.contains(p.id),
                                onChanged: (v) => _toggle(p.id, v),
                              ),
                      ),
                    for (final n in disabledBundled)
                      _PackTile(
                        icon: Symbols.extension_off_rounded,
                        badgeColor: SettingsAccent.slate(context),
                        title: n,
                        subtitle: t('pack_disabled'),
                        trailing: Switch.adaptive(
                          value: !_disabled.contains('dev.liso.$n'),
                          onChanged: (v) => _toggle('dev.liso.$n', v),
                        ),
                      ),
                  ],
                ),
                if (blueprints.isNotEmpty &&
                    (ref.watch(lisoOrNullProvider)?.isUnlocked ?? false)) ...[
                  SettingsSectionHeader(t('templates')),
                  SettingsSection(
                    topPadding: 0,
                    children: [
                      for (final bp in visibleBlueprints)
                        Builder(
                          builder: (context) {
                            final s = summarizeBlueprint(bp);
                            final isApplied = _appliedBlueprintIds.contains(
                              s.id,
                            );
                            final isApplying = _applyingBlueprintIds.contains(
                              s.id,
                            );
                            return _PackTile(
                              tileKey: Key('blueprint_${s.id}'),
                              icon: Symbols.account_tree_rounded,
                              badgeColor: SettingsAccent.violet(context),
                              title: s.title,
                              subtitle:
                                  '${s.description}\n${s.folderCount} ${t('folders')} · ${tp('items_count', s.itemCount)}',
                              trailing: FilledButton.tonal(
                                key: Key('apply_blueprint_${s.id}'),
                                onPressed: (isApplied || isApplying)
                                    ? null
                                    : () => _applyBlueprint(bp),
                                child: Text(
                                  isApplied
                                      ? t('pack_installed')
                                      : t('pack_install'),
                                ),
                              ),
                            );
                          },
                        ),
                    ],
                  ),
                ],
                SettingsSectionHeader(t('pack_gallery_section')),
                if (_loadingGallery)
                  const Padding(
                    padding: EdgeInsets.symmetric(horizontal: 20, vertical: 12),
                    child: LinearProgressIndicator(),
                  ),
                if (_galleryError != null && !_loadingGallery)
                  SettingsCallout(
                    icon: Symbols.cloud_off_rounded,
                    title: _galleryError!,
                    color: SettingsAccent.slate(context),
                    action: TextButton(
                      onPressed: _loadGallery,
                      child: Text(t('retry')),
                    ),
                  ),
                if (!_loadingGallery &&
                    _galleryError == null &&
                    filteredGallery.isEmpty)
                  SettingsNote(t('pack_gallery_empty')),
                SettingsSection(
                  topPadding: 0,
                  children: [
                    for (final entry in filteredGallery)
                      _PackTile(
                        tileKey: Key('gallery_pack_${entry.id}'),
                        icon: entry.hasDomainRules && entry.isNonFirstParty
                            ? Symbols.shield_rounded
                            : Symbols.extension_rounded,
                        badgeColor:
                            entry.hasDomainRules && entry.isNonFirstParty
                            ? SettingsAccent.amber(context)
                            : null,
                        title: entry.title,
                        badge: _TrustBadge(tier: entry.trustTier),
                        subtitle:
                            '${entry.summary}\n'
                            '${[entry.id, entry.version, if (entry.author != null) entry.author!].join(' · ')}',
                        trailing:
                            (_installedCommunityIds.contains(entry.id) ||
                                ref
                                    .watch(packsProvider)
                                    .packs
                                    .any((p) => p.id == entry.id))
                            ? Chip(label: Text(t('pack_installed')))
                            : OutlinedButton(
                                key: Key('preview_pack_${entry.id}'),
                                onPressed: () => _previewGalleryEntry(entry),
                                child: Text(t('preview')),
                              ),
                        onTap: () => _previewGalleryEntry(entry),
                      ),
                  ],
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}

/// A pack row in the settings style: [SettingsRow]'s badge, spacing and type, plus an optional
/// trust badge beside the title and a three-line subtitle (summary, then id/version).
class _PackTile extends StatelessWidget {
  const _PackTile({
    this.tileKey,
    required this.icon,
    required this.title,
    required this.subtitle,
    this.badge,
    this.badgeColor,
    this.trailing,
    this.onTap,
  });

  final Key? tileKey;
  final IconData icon;
  final String title;
  final String subtitle;
  final Widget? badge;
  final Color? badgeColor;
  final Widget? trailing;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final titleText = Text(
      title,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: theme.textTheme.titleMedium?.copyWith(
        fontSize: 15.5,
        fontWeight: FontWeight.w600,
        letterSpacing: -0.15,
        color: scheme.onSurface,
      ),
    );
    return ListTile(
      key: tileKey,
      contentPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 6),
      horizontalTitleGap: 14,
      minVerticalPadding: 8,
      leading: SettingsIconBadge(icon: icon, color: badgeColor),
      title: badge == null
          ? titleText
          : Row(
              children: [
                Flexible(child: titleText),
                const SizedBox(width: 8),
                badge!,
              ],
            ),
      subtitle: Padding(
        padding: const EdgeInsets.only(top: 2),
        child: Text(
          subtitle,
          maxLines: 3,
          overflow: TextOverflow.ellipsis,
          style: theme.textTheme.bodySmall?.copyWith(
            fontSize: 13.5,
            color: scheme.onSurfaceVariant,
            height: 1.3,
          ),
        ),
      ),
      isThreeLine: subtitle.contains('\n'),
      trailing: trailing,
      onTap: onTap,
    );
  }
}

class _UrlPromptBody extends StatefulWidget {
  const _UrlPromptBody({
    required this.initialValue,
    required this.inputKey,
    required this.confirmKey,
    required this.confirmLabel,
    required this.icon,
  });

  final String initialValue;
  final Key inputKey;
  final Key confirmKey;
  final String confirmLabel;
  final IconData icon;

  @override
  State<_UrlPromptBody> createState() => _UrlPromptBodyState();
}

class _UrlPromptBodyState extends State<_UrlPromptBody> {
  late final TextEditingController _ctrl = TextEditingController(
    text: widget.initialValue,
  );

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(24, 8, 24, 24),
    child: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        TextField(
          key: widget.inputKey,
          controller: _ctrl,
          autofocus: true,
          keyboardType: TextInputType.url,
          autocorrect: false,
          enableSuggestions: false,
          textCapitalization: TextCapitalization.none,
          textInputAction: TextInputAction.done,
          onSubmitted: (v) => Navigator.of(context).pop(v.trim()),
          decoration: InputDecoration(
            labelText: t('field_url'),
            prefixIcon: Icon(widget.icon),
          ),
        ),
        const SizedBox(height: 16),
        Row(
          mainAxisAlignment: MainAxisAlignment.end,
          children: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: Text(t('cancel')),
            ),
            const SizedBox(width: 8),
            FilledButton(
              key: widget.confirmKey,
              onPressed: () => Navigator.of(context).pop(_ctrl.text.trim()),
              child: Text(widget.confirmLabel),
            ),
          ],
        ),
      ],
    ),
  );
}

class _TrustBadge extends StatelessWidget {
  const _TrustBadge({required this.tier});

  final GalleryTrustTier tier;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final (Color bg, Color fg, IconData icon) = switch (tier) {
      GalleryTrustTier.firstParty => (
        scheme.primaryContainer,
        scheme.onPrimaryContainer,
        Symbols.verified_rounded,
      ),
      GalleryTrustTier.reviewed => (
        scheme.secondaryContainer,
        scheme.onSecondaryContainer,
        Symbols.verified_user_rounded,
      ),
      GalleryTrustTier.community => (
        scheme.tertiaryContainer,
        scheme.onTertiaryContainer,
        Symbols.public_rounded,
      ),
    };
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(999),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 14, color: fg),
          const SizedBox(width: 4),
          Text(
            t(tier.l10nKey),
            style: Theme.of(context).textTheme.labelSmall
                ?.copyWith(color: fg, fontWeight: FontWeight.w600),
          ),
        ],
      ),
    );
  }
}

/// Builds a valid `.lisopack.json` bundle (`{files: [{path, b64}]}`) representing the user's
/// folder layout and custom templates. Validated against `PackValidator.check`.
Map<String, Object?> buildUserSetupPackBundle({
  required List<String> folderNames,
  required List<TemplateRecord> customTemplates,
}) {
  Map<String, Object?> fileEntry(String path, Map<String, Object?> jsonObj) {
    final raw = utf8.encode(
      '${const JsonEncoder.withIndent('  ').convert(jsonObj)}\n',
    );
    return {'path': path, 'b64': base64Encode(raw)};
  }

  final cleanFolders = [
    for (final n in folderNames)
      if (n.trim().isNotEmpty) {'name': n.trim()},
  ];

  final files = <Map<String, Object?>>[
    fileEntry('plugin.json', {
      r'$schema': 'https://agent-plugins.org/schemas/1.0.0/plugin.schema.json',
      'name': 'liso-user-setup',
      'version': '1.0.0',
      'description': 'Exported folders and custom templates from Liso.',
      'author': {'name': 'Liso User'},
      'license': 'CC0-1.0',
      'keywords': ['liso', 'liso-pack', 'setup'],
      'extensions': {
        'dev.liso': {'pack': 'dev.liso/pack.json', 'minAppVersion': '2.0.0'},
      },
    }),
    fileEntry('dev.liso/pack.json', {
      'format': 'liso.pack',
      'version': 1,
      'id': 'community.user.setup',
      'title': 'My Liso Setup',
      'summary': 'Exported folders and custom templates from Liso.',
      'icon': 'dashboard-customize',
      'kinds': {
        'blueprints': 1,
        if (customTemplates.isNotEmpty) 'templates': customTemplates.length,
      },
    }),
    fileEntry('dev.liso/blueprints/setup.json', {
      'id': 'community.setup.default',
      'version': 1,
      'title': 'My Vault Structure',
      'description': 'Folders exported from Liso.',
      'icon': 'folder',
      'folders': cleanFolders.isEmpty
          ? [
              {'name': 'General'},
            ]
          : cleanFolders,
    }),
    for (var idx = 0; idx < customTemplates.length; idx++)
      fileEntry(
        'dev.liso/templates/template-$idx.json',
        customTemplates[idx].definition.toJson(),
      ),
  ];

  return {'files': files};
}
