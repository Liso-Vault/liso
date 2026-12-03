// SPDX-License-Identifier: AGPL-3.0-only
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:liso_crypto/liso_crypto.dart'
    show DetectedFormat, detectFormatBytes;
import 'package:liso_legacy_v1/liso_legacy_v1.dart' show LegacyFileKind;
import 'package:liso_sdk/liso_sdk.dart';
import 'package:material_ui/material_ui.dart';
import 'package:material_symbols_icons/symbols.dart';

import '../../core/file_io.dart';
import '../../l10n/l10n.dart';
import '../../state/providers.dart';
import '../../state/vault_repository.dart';
import '../../ui/brand_logo.dart';
import '../../ui/dialogs.dart';
import '../../ui/segmented.dart';
import '../../ui/snack.dart';
import '../../ui/theme.dart' show softFill;
import '../../ui/widgets.dart';
import 'import_sources.dart';

/// Pack-driven importers (Bitwarden, 1Password, Apple, Chrome, Firefox, LastPass, NordPass,
/// KeePass, Dashlane, Proton Pass, CSV/JSON) and `.liso` backups. Shows counts before the
/// write.
class ImportScreen extends ConsumerStatefulWidget {
  const ImportScreen({super.key});

  @override
  ConsumerState<ImportScreen> createState() => _ImportScreenState();
}

class _ImportScreenState extends ConsumerState<ImportScreen> {
  String? _vaultId;
  ImportGroup _group = ImportGroup.managers;

  String _effectiveVaultId(Liso liso) {
    final vaults = ref.read(vaultsProvider);
    if (_vaultId != null && vaults.any((v) => v.$1.vaultId == _vaultId)) {
      return _vaultId!;
    }
    return ref.read(vaultRepositoryProvider)?.defaultVaultId() ??
        liso.personalVaultId;
  }

  Future<void> _importFrom(String? importerId) async {
    final liso = ref.read(lisoProvider).requireValue;
    final targetVaultId = _effectiveVaultId(liso);
    final f = await pickFileBytes();
    if (f == null || !mounted) return;
    // Detect binary KeePass .kdbx (magic 0x03 0xD9 0xA2 0x9A) and guide user to XML/CSV export.
    if (f.bytes.length >= 4 &&
        f.bytes[0] == 0x03 &&
        f.bytes[1] == 0xD9 &&
        f.bytes[2] == 0xA2 &&
        f.bytes[3] == 0x9A) {
      showSnack(
        context,
        'KeePass binary .kdbx files are not read directly. Export as KeePass 2.x XML (.xml) or CSV (.csv) and import that file.',
        kind: SnackKind.error,
      );
      return;
    }
    final text = utf8.decode(f.bytes, allowMalformed: true);
    // Detect password-protected Bitwarden JSON export and guide user to unencrypted JSON.
    final trimmedStart = text.trimLeft();
    if (trimmedStart.startsWith('{') &&
        trimmedStart.contains('"encrypted": true') &&
        trimmedStart.contains('"encKeyValidation_DO_NOT_EDIT"')) {
      showSnack(
        context,
        'Password-protected Bitwarden JSON is not supported directly. Export as unencrypted Bitwarden JSON and import that file.',
        kind: SnackKind.error,
      );
      return;
    }
    if (importerId == null) {
      if (text.contains('<KeePassFile')) {
        final preview = liso.exchange.previewKeePassXml(text);
        if (!mounted) return;
        final ok = await confirmDialog(
          context,
          title: t('import_items'),
          message: t(
            'import_preview',
            args: {
              'items': '${preview.itemCount}',
              'folders': '${preview.folderCount}',
              'skipped': '0',
            },
          ),
          confirmLabel: t('import'),
        );
        if (!ok || !mounted) return;
        final res = await liso.exchange.importKeePassXml(
          text,
          vaultId: targetVaultId,
        );
        if (mounted) {
          ref.read(vaultRevisionProvider.notifier).bump();
          showSnack(
            context,
            t('imported_n', args: {'n': '${res.imported}'}),
            kind: SnackKind.success,
          );
        }
        return;
      }
      if (ExchangeService.isCxfJson(text)) {
        final preview = liso.exchange.previewCxf(text);
        if (!mounted) return;
        final ok = await confirmDialog(
          context,
          title: t('import_items'),
          message: t(
            'import_preview',
            args: {
              'items': '${preview.itemCount}',
              'folders': '${preview.folderCount}',
              'skipped': '0',
            },
          ),
          confirmLabel: t('import'),
        );
        if (!ok || !mounted) return;
        final res = await liso.exchange.importCxf(
          text,
          vaultId: targetVaultId,
        );
        if (mounted) {
          ref.read(vaultRevisionProvider.notifier).bump();
          showSnack(
            context,
            t('imported_n', args: {'n': '${res.imported}'}),
            kind: SnackKind.success,
          );
        }
        return;
      }
    }
    final id = importerId ?? liso.importers.detect(text);
    if (id == null) {
      showSnack(context, t('importer_not_detected'), kind: SnackKind.error);
      return;
    }
    final plan = liso.importers.plan(id, text, vaultId: targetVaultId);
    final ok = await confirmDialog(
      context,
      title: t('import_items'),
      message: t(
        'import_preview',
        args: {
          'items': '${plan.items.length}',
          'folders': '${plan.folders.length}',
          'skipped': '${plan.skipped}',
        },
      ),
      confirmLabel: t('import'),
    );
    if (!ok) return;
    final n = await liso.importers.commit(plan, vaultId: targetVaultId);
    if (mounted) {
      ref.read(vaultRevisionProvider.notifier).bump();
      showSnack(
        context,
        t('imported_n', args: {'n': '$n'}),
        kind: SnackKind.success,
      );
    }
  }

  Future<void> _importLiso() async {
    final liso = ref.read(lisoProvider).requireValue;
    final f = await pickFileBytes();
    if (f == null || !mounted) return;
    // v1 and v2 backups share the `.liso` extension; v2 files start with the LISO2E header.
    if (detectFormatBytes(f.bytes) != DetectedFormat.liso2e) {
      if (LegacyMigrationService.detect(f.bytes) == LegacyFileKind.unknown) {
        showSnack(context, t('incorrect_file_format'), kind: SnackKind.error);
      } else {
        showSnack(context, t('v1_file_use_migration'));
        context.go('/settings/migration');
      }
      return;
    }
    final pass = await textInputDialog(
      context,
      title: t('backup_passphrase'),
      obscure: true,
    );
    if (pass == null || pass.isEmpty) return;
    final bundle = await ExportService.readEncryptedAsync(f.bytes, pass);
    if (!mounted) return;
    final ok = await confirmDialog(
      context,
      title: t('restore_backup'),
      message: t(
        'restore_backup_preview',
        args: {'n': '${bundle.recordCount}'},
      ),
      confirmLabel: t('restore'),
    );
    if (!ok) return;
    final n = await liso.exports.restore(
      bundle,
      vaultId: _effectiveVaultId(liso),
    );
    if (mounted) {
      ref.read(vaultRevisionProvider.notifier).bump();
      showSnack(
        context,
        t('imported_n', args: {'n': '$n'}),
        kind: SnackKind.success,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final liso = ref.watch(lisoOrNullProvider);
    if (liso == null || !liso.isUnlocked) return const Scaffold();
    final vaults = ref.watch(vaultsProvider);
    final sources = [
      for (final (id, title) in liso.importers.available)
        ImportSource.from(id, title),
    ];
    final groups = [
      for (final g in ImportGroup.values)
        if (sources.any((s) => s.group == g)) g,
    ];
    final group = groups.contains(_group)
        ? _group
        : (groups.isEmpty ? _group : groups.first);
    final shown = [
      for (final s in sources)
        if (s.group == group) s,
    ];
    return Scaffold(
      appBar: AppBar(title: Text(t('import_items'))),
      body: PageBody(
        maxWidth: 960,
        child: LayoutBuilder(
          builder: (context, box) {
            final w = box.maxWidth - 32;
            final actionCols = w >= 600 ? 3 : 1;
            final tileCols = (w / 180).floor().clamp(2, 5);
            return ListView(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
              children: [
                if (vaults.length > 1)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 16),
                    child: DropdownButtonFormField<String>(
                      initialValue:
                          vaults.any((v) => v.$1.vaultId == _vaultId)
                          ? _vaultId
                          : vaults.first.$1.vaultId,
                      decoration: InputDecoration(
                        labelText: t('destination_vault'),
                      ),
                      items: [
                        for (final (v, n) in vaults)
                          DropdownMenuItem(value: v.vaultId, child: Text(n)),
                      ],
                      onChanged: (v) => setState(() => _vaultId = v),
                    ),
                  ),
                _Grid(
                  columns: actionCols,
                  children: [
                    _ActionCard(
                      key: const Key('import.auto_detect'),
                      icon: Symbols.auto_awesome_rounded,
                      title: t('import_auto_detect'),
                      subtitle: t('import_auto_detect_desc'),
                      onTap: () => _guard(() => _importFrom(null)),
                    ),
                    _ActionCard(
                      key: const Key('import.restore_backup'),
                      icon: Symbols.restore_rounded,
                      title: t('restore_backup'),
                      subtitle: t('restore_backup_desc'),
                      onTap: () => _guard(_importLiso),
                    ),
                    _ActionCard(
                      key: const Key('import.migrate_v1'),
                      icon: Symbols.history_rounded,
                      title: t('migrate_from_v1'),
                      subtitle: t('migrate_from_v1_desc'),
                      onTap: () => context.go('/settings/migration'),
                    ),
                  ],
                ),
                if (sources.isNotEmpty) ...[
                  Padding(
                    padding: const EdgeInsets.fromLTRB(4, 28, 4, 12),
                    child: Text(
                      t('importers'),
                      style: Theme.of(context).textTheme.titleMedium
                          ?.copyWith(fontWeight: FontWeight.w700),
                    ),
                  ),
                  if (groups.length > 1)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 16),
                      child: Segmented<ImportGroup>(
                        segments: {for (final g in groups) g: _groupLabel(g)},
                        value: group,
                        onChanged: (g) => setState(() => _group = g),
                      ),
                    ),
                  _Grid(
                    columns: tileCols,
                    children: [
                      for (final s in shown)
                        _SourceTile(
                          key: Key('import.${s.id}'),
                          source: s,
                          onTap: () => _guard(() => _importFrom(s.id)),
                        ),
                    ],
                  ),
                ],
              ],
            );
          },
        ),
      ),
    );
  }

  static String _groupLabel(ImportGroup g) => switch (g) {
    ImportGroup.managers => t('import_group_managers'),
    ImportGroup.browsers => t('import_group_browsers'),
    ImportGroup.files => t('import_group_files'),
  };

  Future<void> _guard(Future<void> Function() f) async {
    try {
      await f();
    } on Object catch (e) {
      if (mounted) showError(context, e);
    }
  }
}

/// Rows of [columns] equal-width cells with equal heights per row.
class _Grid extends StatelessWidget {
  const _Grid({required this.columns, required this.children});

  final int columns;
  final List<Widget> children;

  static const double _gap = 12;

  @override
  Widget build(BuildContext context) {
    final rows = <Widget>[];
    for (var i = 0; i < children.length; i += columns) {
      final cells = <Widget>[];
      for (var j = 0; j < columns; j++) {
        if (j > 0) cells.add(const SizedBox(width: _gap));
        final k = i + j;
        cells.add(
          Expanded(child: k < children.length ? children[k] : const SizedBox()),
        );
      }
      if (rows.isNotEmpty) rows.add(const SizedBox(height: _gap));
      rows.add(
        IntrinsicHeight(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: cells,
          ),
        ),
      );
    }
    return Column(children: rows);
  }
}

/// Soft rounded surface with an ink ripple, shared by the action cards and source tiles.
class _SoftTile extends StatelessWidget {
  const _SoftTile({required this.onTap, required this.child});

  final VoidCallback onTap;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final radius = BorderRadius.circular(20);
    return Material(
      color: softFill(Theme.of(context).colorScheme),
      borderRadius: radius,
      clipBehavior: Clip.antiAlias,
      child: InkWell(onTap: onTap, child: child),
    );
  }
}

class _ActionCard extends StatelessWidget {
  const _ActionCard({
    super.key,
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.onTap,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return _SoftTile(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              width: 40,
              height: 40,
              decoration: BoxDecoration(
                color: scheme.primary.withValues(alpha: 0.14),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Icon(icon, size: 22, color: scheme.primary),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    subtitle,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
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

class _SourceTile extends StatelessWidget {
  const _SourceTile({super.key, required this.source, required this.onTap});

  final ImportSource source;
  final VoidCallback onTap;

  static const double _badge = 48;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final dark = theme.brightness == Brightness.dark;
    final Widget badge;
    if (source.logo != null && source.color != null) {
      // Tint and mark use the brand colour unless it vanishes on the surface (near-black
      // brands in dark mode); then fall back to the on-surface colour.
      final c = legibleBrandColor(
        source.color!,
        scheme.surface,
        scheme.onSurface,
      );
      badge = Container(
        width: _badge,
        height: _badge,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: c.withValues(alpha: dark ? 0.18 : 0.10),
          borderRadius: BorderRadius.circular(_badge * 0.3),
        ),
        child: BrandLogo(slug: source.logo!, color: c, size: 26),
      );
    } else if (source.group == ImportGroup.files) {
      badge = Container(
        width: _badge,
        height: _badge,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: scheme.primary.withValues(alpha: 0.14),
          borderRadius: BorderRadius.circular(_badge * 0.3),
        ),
        child: Icon(
          Symbols.table_rows_rounded,
          size: 24,
          color: scheme.primary,
        ),
      );
    } else {
      badge = Monogram(source.name, size: _badge);
    }
    return Semantics(
      button: true,
      label: [source.name, source.format].where((s) => s.isNotEmpty).join(', '),
      excludeSemantics: true,
      child: _SoftTile(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 16, 14, 14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              badge,
              const SizedBox(height: 12),
              Text(
                source.name,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.titleSmall?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
              ),
              if (source.format.isNotEmpty) ...[
                const SizedBox(height: 2),
                Text(
                  source.format,
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                    letterSpacing: 0.4,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
