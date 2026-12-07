// SPDX-License-Identifier: AGPL-3.0-only
import 'dart:convert';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:liso_contracts/liso_contracts.dart';
import 'package:liso_packs/liso_packs.dart';
import 'package:liso_sdk/liso_sdk.dart';
import 'package:material_ui/material_ui.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../../l10n/l10n.dart';
import '../../state/providers.dart';
import '../../ui/adaptive_sheet.dart';
import '../../ui/dialogs.dart';
import '../../ui/humane_time.dart';
import '../../ui/snack.dart';
import '../../ui/theme.dart';
import '../../ui/widgets.dart';
import 'field_views.dart';

/// Interactive conflict resolver for `ItemRecord.conflicts` (RECORDS.md §5).
class ConflictResolutionSection extends ConsumerStatefulWidget {
  const ConflictResolutionSection({
    super.key,
    required this.vaultId,
    required this.item,
    required this.template,
    required this.writable,
  });

  final String vaultId;
  final ItemRecord item;
  final Template? template;
  final bool writable;

  @override
  ConsumerState<ConflictResolutionSection> createState() =>
      _ConflictResolutionSectionState();
}

class _ConflictResolutionSectionState
    extends ConsumerState<ConflictResolutionSection> {
  /// Revealed conflicts by field path, not list position: resolving one shifts the rest up,
  /// and a position-keyed set would show the next conflict unmasked.
  final Set<String> _revealed = <String>{};
  bool _resolving = false;

  String _describePath(List<String> path) {
    if (path.isEmpty) return t('item');
    if (path[0] == 'title') return t('title');
    if (path[0] == 'notes') return t('notes');
    if (path[0] == 'folder_id') return t('folder');
    if (path[0] == 'favorite') return t('favorite');
    if (path[0] == 'protected') return t('protected');
    if (path[0] == 'fields' && path.length >= 2) {
      final fid = path[1];
      final f = widget.item.fields.where((x) => x.id == fid).firstOrNull;
      if (f != null) return fieldLabel(f, widget.template);
      return widget.template?.field(fid)?.label ?? fid;
    }
    if (path[0] == 'urls' && path.length >= 2) return path[1];
    return path.join(' › ');
  }

  bool _isSensitivePath(List<String> path) {
    if (path.length >= 2 && path[0] == 'fields') {
      final fid = path[1];
      final f = widget.item.fields.where((x) => x.id == fid).firstOrNull;
      if (f != null) return f.sensitive;
      return widget.template?.field(fid)?.sensitive ?? false;
    }
    return false;
  }

  String _formatValue(Object? v, {required bool sensitive}) {
    if (v == null) return '—';
    final raw = v is String ? v : jsonEncode(v);
    if (raw.isEmpty) return '—';
    if (sensitive) return '•' * raw.length.clamp(6, 12);
    return raw.length > 120 ? '${raw.substring(0, 120)}…' : raw;
  }

  Future<void> _resolve(
    BuildContext context,
    int index, {
    required bool useRemote,
  }) async {
    // The SDK resolves by index; a double tap would resolve the next conflict too.
    if (_resolving) return;
    setState(() => _resolving = true);
    try {
      await ref
          .read(lisoProvider)
          .requireValue
          .items
          .resolveConflict(
            widget.vaultId,
            widget.item.id,
            index,
            useRemote: useRemote,
          );
      if (context.mounted) {
        showSnack(context, t('save_successful'), kind: SnackKind.success);
      }
    } on Object catch (e) {
      if (context.mounted) showError(context, e);
    } finally {
      if (mounted) {
        setState(() {
          _resolving = false;
          _revealed.clear();
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final conflicts = widget.item.conflicts;
    if (conflicts == null || conflicts.isEmpty) return const SizedBox.shrink();
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final (idx, c) in conflicts.indexed)
          Builder(
            builder: (context) {
              final isSensitive = _isSensitivePath(c.path);
              final pathKey = c.path.join('\u0000');
              final shown = _revealed.contains(pathKey);
              return Card(
                key: Key('item.conflict.$idx'),
                color: scheme.errorContainer,
                margin: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                child: Padding(
                  padding: const EdgeInsets.all(14),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Icon(
                            Symbols.merge_type_rounded,
                            color: scheme.onErrorContainer,
                            size: 20,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              '${t('sync_conflict_banner')} · ${_describePath(c.path)}',
                              style: theme.textTheme.titleSmall?.copyWith(
                                color: scheme.onErrorContainer,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                          if (isSensitive)
                            IconButton(
                              key: Key('item.conflict.$idx.toggle_reveal'),
                              tooltip: shown ? t('hide') : t('show'),
                              icon: Icon(
                                shown
                                    ? Symbols.visibility_off_rounded
                                    : Symbols.visibility_rounded,
                                color: scheme.onErrorContainer,
                                size: 20,
                              ),
                              onPressed: () => setState(() {
                                if (shown) {
                                  _revealed.remove(pathKey);
                                } else {
                                  _revealed.add(pathKey);
                                }
                              }),
                            ),
                        ],
                      ),
                      const SizedBox(height: 6),
                      Text(
                        t('sync_conflict_desc'),
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: scheme.onErrorContainer,
                        ),
                      ),
                      const SizedBox(height: 10),
                      _ConflictValueRow(
                        label: t('conflict_yours'),
                        value: _formatValue(
                          c.local,
                          sensitive: isSensitive && !shown,
                        ),
                        fg: scheme.onErrorContainer,
                      ),
                      const SizedBox(height: 4),
                      _ConflictValueRow(
                        label: t('conflict_theirs'),
                        value: _formatValue(
                          c.remote,
                          sensitive: isSensitive && !shown,
                        ),
                        fg: scheme.onErrorContainer,
                      ),
                      if (widget.writable) ...[
                        const SizedBox(height: 10),
                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: [
                            FilledButton.tonal(
                              key: Key('item.conflict.$idx.keep_mine'),
                              onPressed: _resolving
                                  ? null
                                  : () => _resolve(
                                      context,
                                      idx,
                                      useRemote: false,
                                    ),
                              child: Text(t('keep_mine')),
                            ),
                            OutlinedButton(
                              key: Key('item.conflict.$idx.use_theirs'),
                              onPressed: _resolving
                                  ? null
                                  : () =>
                                        _resolve(context, idx, useRemote: true),
                              child: Text(t('use_theirs')),
                            ),
                          ],
                        ),
                      ],
                    ],
                  ),
                ),
              );
            },
          ),
      ],
    );
  }
}

class _ConflictValueRow extends StatelessWidget {
  const _ConflictValueRow({
    required this.label,
    required this.value,
    required this.fg,
  });
  final String label;
  final String value;
  final Color fg;

  @override
  Widget build(BuildContext context) => Text.rich(
    TextSpan(
      style: Theme.of(context).textTheme.bodySmall?.copyWith(color: fg),
      children: [
        TextSpan(
          text: '$label: ',
          style: const TextStyle(fontWeight: FontWeight.w700),
        ),
        TextSpan(text: value),
      ],
    ),
  );
}

/// Shows the server-stored encrypted revision timeline for an item, with one-tap Restore.
Future<void> showItemHistorySheet(
  BuildContext context,
  WidgetRef ref, {
  required String vaultId,
  required String itemId,
  required bool writable,
}) => showAdaptiveSheet<void>(
  context,
  title: t('version_history'),
  builder: (c) =>
      _ItemHistoryBody(vaultId: vaultId, itemId: itemId, writable: writable),
);

class _ItemHistoryBody extends ConsumerStatefulWidget {
  const _ItemHistoryBody({
    required this.vaultId,
    required this.itemId,
    required this.writable,
  });
  final String vaultId;
  final String itemId;
  final bool writable;

  @override
  ConsumerState<_ItemHistoryBody> createState() => _ItemHistoryBodyState();
}

class _ItemHistoryBodyState extends ConsumerState<_ItemHistoryBody> {
  late Future<List<ItemRevision>> _future;

  @override
  void initState() {
    super.initState();
    _future = ref
        .read(lisoProvider)
        .requireValue
        .items
        .revisions(widget.vaultId, widget.itemId);
  }

  Future<void> _restore(ItemRevision rev) async {
    final snap = rev.item;
    if (snap == null) return;
    final ok = await confirmDialog(
      context,
      title: t('restore_version'),
      message: t('restore_version_confirm', args: {'n': '${rev.rev}'}),
      confirmLabel: t('restore_version'),
    );
    if (!ok || !mounted) return;
    try {
      await ref
          .read(lisoProvider)
          .requireValue
          .items
          .restoreRevision(widget.vaultId, widget.itemId, snap);
      if (!mounted) return;
      Navigator.of(context).pop();
      showSnack(context, t('version_restored'), kind: SnackKind.success);
    } on Object catch (e) {
      if (mounted) showError(context, e);
    }
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<List<ItemRevision>>(
    future: _future,
    builder: (context, snap) {
      if (snap.connectionState == ConnectionState.waiting) {
        return const Padding(
          padding: EdgeInsets.all(24),
          child: Center(child: CircularProgressIndicator()),
        );
      }
      if (snap.hasError) {
        return Padding(
          padding: const EdgeInsets.all(24),
          child: EmptyState(
            icon: Symbols.cloud_off_rounded,
            title: t('failed_to_load'),
            message: describeError(snap.error!),
          ),
        );
      }
      final list = snap.data ?? const <ItemRevision>[];
      if (list.isEmpty) {
        return Padding(
          padding: const EdgeInsets.all(24),
          child: EmptyState(
            icon: Symbols.history_rounded,
            title: t('no_version_history'),
          ),
        );
      }
      return ListView.separated(
        shrinkWrap: true,
        padding: const EdgeInsets.only(bottom: 24),
        itemCount: list.length,
        separatorBuilder: (_, _) =>
            const Divider(height: 1, indent: 16, endIndent: 16),
        itemBuilder: (context, i) {
          final r = list[i];
          final title = r.deleted
              ? t('deleted_revision')
              : (r.item?.title.isNotEmpty == true
                    ? r.item!.title
                    : t('untitled'));
          final sub = [
            t('revision_n', args: {'n': '${r.rev}'}),
            humaneDateTime(r.createdAt),
            if (r.updatedByDevice.isNotEmpty)
              r.updatedByDevice.length > 8
                  ? '${r.updatedByDevice.substring(0, 8)}…'
                  : r.updatedByDevice,
          ].join(' · ');
          final localItem = ref
              .read(lisoOrNullProvider)
              ?.items
              .get(widget.vaultId, widget.itemId);
          final canRestore =
              widget.writable &&
              !r.deleted &&
              r.item != null &&
              (i > 0 || localItem?.updatedAt != r.item!.updatedAt);
          return ListTile(
            leading: Icon(
              r.deleted ? Symbols.delete_rounded : Symbols.history_rounded,
            ),
            title: Text(title),
            subtitle: Text(sub),
            trailing: canRestore
                ? FilledButton.tonal(
                    key: Key('history.restore.${r.rev}'),
                    onPressed: () => _restore(r),
                    child: Text(t('restore_version')),
                  )
                : null,
          );
        },
      );
    },
  );
}

/// High-contrast, color-coded, numbered character grid for typing secrets onto TVs, consoles or
/// another device without squinting.
Future<void> showLargeTypeDialog(
  BuildContext context, {
  required String label,
  required String value,
}) => showResponsiveDialog<void>(
  context,
  builder: (c, isSheet) {
    final theme = Theme.of(c);
    final scheme = theme.colorScheme;
    final chars = value.runes.map(String.fromCharCode).toList();
    Color charColor(String ch) {
      if (RegExp(r'^[0-9]$').hasMatch(ch)) return scheme.primary;
      if (RegExp(r'^[A-Za-z]$').hasMatch(ch)) return scheme.onSurface;
      return scheme.tertiary;
    }

    return AdaptiveDialogSurface(
      isSheet: isSheet,
      dialogMaxWidth: 520,
      title: Text(label),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxHeight: 420),
        child: SingleChildScrollView(
          child: Wrap(
            key: const Key('large_type.grid'),
            spacing: 6,
            runSpacing: 10,
            children: [
              for (final (i, ch) in chars.indexed)
                Container(
                  width: 34,
                  padding: const EdgeInsets.symmetric(vertical: 6),
                  decoration: BoxDecoration(
                    color: scheme.surfaceContainerHighest.withValues(
                      alpha: 0.6,
                    ),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        ch == ' ' ? '␣' : ch,
                        style: TextStyle(
                          fontFamily: kIsWeb ? uiFontFamily : 'monospace',
                          fontSize: 22,
                          fontWeight: FontWeight.w700,
                          color: charColor(ch),
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        '${i + 1}',
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: scheme.onSurfaceVariant,
                          fontSize: 10,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                    ],
                  ),
                ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(c), child: Text(t('close'))),
      ],
    );
  },
);

String _escapeWifi(String s) => s
    .replaceAll(r'\', r'\\')
    .replaceAll(';', r'\;')
    .replaceAll(',', r'\,')
    .replaceAll(':', r'\:')
    .replaceAll('"', r'\"');

/// Returns a standard `WIFI:T:...;S:...;P:...;;` QR payload when [item] looks like a Wi-Fi
/// network (template `liso.wifi` / `liso.v1.wirelessRouter` or has an `ssid` field).
String? wifiQrPayload(ItemRecord item) {
  final isWifi =
      item.template.templateId == 'liso.wifi' ||
      item.template.templateId == 'liso.v1.wirelessRouter';
  String? ssid;
  String? password;
  String? security;
  for (final f in item.fields) {
    final v = fieldValue(f);
    if (v is! String || v.isEmpty) continue;
    final id = f.id.toLowerCase();
    if (id == 'ssid' || id == 'network_name' || id == 'network') {
      ssid ??= v;
    } else if (f.type == 'password' || id == 'password' || id == 'passphrase') {
      password ??= v;
    } else if (id == 'security' || id == 'encryption') {
      security ??= v;
    }
  }
  if (!isWifi && ssid == null) return null;
  final name = (ssid != null && ssid.isNotEmpty) ? ssid : item.title;
  if (name.trim().isEmpty) return null;
  final secUpper = (security ?? '').toUpperCase();
  final auth = secUpper.contains('WEP')
      ? 'WEP'
      : (password == null ||
            password.isEmpty ||
            secUpper.contains('NONE') ||
            secUpper.contains('OPEN'))
      ? 'nopass'
      : 'WPA';
  final passPart = auth == 'nopass' ? '' : 'P:${_escapeWifi(password!)};';
  return 'WIFI:T:$auth;S:${_escapeWifi(name)};$passPart;';
}

/// Shows a scannable Wi-Fi join QR code dialog for a Wi-Fi item.
Future<void> showWifiQrDialog(BuildContext context, ItemRecord item) async {
  final payload = wifiQrPayload(item);
  if (payload == null) return;
  await showResponsiveDialog<void>(
    context,
    builder: (c, isSheet) => AdaptiveDialogSurface(
      isSheet: isSheet,
      title: Text(t('wifi_qr')),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(t('wifi_qr_desc')),
            const SizedBox(height: 16),
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(16),
              ),
              child: QrImageView(
                key: const Key('item.wifi_qr'),
                data: payload,
                size: 220,
                backgroundColor: Colors.white,
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(c), child: Text(t('done'))),
      ],
    ),
  );
}

/// Best password-change URL for an item using `packs/core-domains` (`password-change.json` or
/// `/.well-known/change-password`), or null when the item has no website URL.
Uri? bestPasswordChangeUrl(ItemRecord item, PackRegistry packs) {
  final urls = <String>[
    ...item.urls.map((u) => u.url),
    for (final f in item.fields)
      if (f.type == 'url')
        if (fieldValue(f) case final String v when v.isNotEmpty) v,
  ];
  for (final u in urls) {
    final target = packs.domains.passwordChangeUrl(u);
    if (target != null) {
      final parsed = Uri.tryParse(target);
      if (parsed != null &&
          (parsed.scheme == 'https' || parsed.scheme == 'http')) {
        return parsed;
      }
    }
  }
  return null;
}
