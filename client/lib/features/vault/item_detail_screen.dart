// SPDX-License-Identifier: AGPL-3.0-only
import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:liso_contracts/liso_contracts.dart';
import 'package:liso_packs/liso_packs.dart';
import 'package:liso_sdk/liso_sdk.dart' show fieldValue, layoutFieldTypes;
import 'package:material_ui/material_ui.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../l10n/l10n.dart';
import '../../state/providers.dart';
import '../../state/vault_repository.dart';
import '../../ui/adaptive_sheet.dart';
import '../../ui/dialogs.dart';
import '../../ui/humane_time.dart';
import '../../ui/icons.dart';
import '../../ui/snack.dart';
import '../../ui/widgets.dart';
import '../files/files_screen.dart';
import '../files/preview/markdown_view.dart';
import '../sends/sends_screen.dart' show showCreateSendDialog;
import '../web3/web3_item_section.dart';
import 'field_views.dart';
import 'item_extras.dart';
import 'vault_state.dart';
import '../../ui/insets.dart';
import '../../core/crypto_features.dart';

class ItemDetailScreen extends StatelessWidget {
  const ItemDetailScreen({
    super.key,
    required this.vaultId,
    required this.itemId,
  });
  final String vaultId;
  final String itemId;

  @override
  Widget build(BuildContext context) => ForgetRevealOnClose(
    itemId: itemId,
    child: ItemDetailView(vaultId: vaultId, itemId: itemId),
  );
}

/// Item detail, used full-screen on phones and as the third pane on wide screens.
class ItemDetailView extends ConsumerWidget {
  const ItemDetailView({
    super.key,
    required this.vaultId,
    required this.itemId,
    this.embedded = false,
  });

  final String vaultId;
  final String itemId;
  final bool embedded;

  Future<void> _trash(BuildContext context, WidgetRef ref) async {
    await ref.read(vaultRepositoryProvider)!.trash(vaultId, itemId);
    if (!context.mounted) return;
    showSnack(context, t('moved_to_trash'));
    if (embedded) {
      ref.read(selectedItemProvider.notifier).select(null);
    } else {
      context.go('/vault');
    }
  }

  Future<void> _moveToVault(BuildContext context, WidgetRef ref) async {
    final vaults = ref
        .read(vaultsProvider)
        .where((v) => v.$1.vaultId != vaultId)
        .toList();
    if (vaults.isEmpty) {
      showSnack(context, t('no_other_vaults'));
      return;
    }
    final target = await showAdaptiveSheet<String>(
      context,
      title: t('move_to_vault'),
      builder: (c) => ListView(
        shrinkWrap: true,
        children: [
          for (final (v, name) in vaults)
            ListTile(
              leading: const Icon(Symbols.lock_rounded),
              title: Text(name),
              onTap: () => Navigator.pop(c, v.vaultId),
            ),
        ],
      ),
    );
    if (target == null) return;
    final moved = await ref
        .read(lisoProvider)
        .requireValue
        .items
        .moveToVault(vaultId, itemId, target);
    if (!context.mounted) return;
    if (embedded) {
      ref.read(selectedItemProvider.notifier).select((target, moved.id));
    } else {
      context.go('/vault/item/$target/${moved.id}');
    }
  }

  Future<void> _moveToFolder(BuildContext context, WidgetRef ref) async {
    final folders = ref.read(foldersProvider(vaultId));
    final picked = await showAdaptiveSheet<(String?,)>(
      context,
      title: t('move_to_folder'),
      builder: (c) => ListView(
        shrinkWrap: true,
        children: [
          ListTile(
            leading: const Icon(Symbols.folder_off_rounded),
            title: Text(t('none')),
            onTap: () => Navigator.pop(c, (null,)),
          ),
          for (final f in folders)
            ListTile(
              leading: const Icon(Symbols.folder_rounded),
              title: Text(f.nameValue),
              onTap: () => Navigator.pop(c, (f.id,)),
            ),
        ],
      ),
    );
    if (picked == null) return;
    await ref
        .read(lisoProvider)
        .requireValue
        .items
        .moveToFolder(vaultId, itemId, picked.$1);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final vi = ref.watch(itemProvider((vaultId, itemId)));
    final repo = ref.watch(vaultRepositoryProvider);
    if (vi == null || repo == null) {
      return Scaffold(
        appBar: embedded ? null : AppBar(),
        body: EmptyState(
          icon: Symbols.search_off_rounded,
          title: t('item_not_found'),
        ),
      );
    }
    final i = vi.item;
    final tmpl = repo.templateFor(i);
    final writable = repo.canWrite(vaultId);
    final liso = ref.watch(lisoOrNullProvider);
    final localOnly = liso?.isLocalOnly ?? true;
    final wifiQr = wifiQrPayload(i);
    final changePwUrl = i.fields.any((f) => f.type == 'password')
        ? bestPasswordChangeUrl(i, ref.watch(packsProvider))
        : null;
    final revealed = ref.watch(revealedProtectedProvider).contains(i.id);
    final locked = i.protected && !revealed;
    final actions = <Widget>[
      IconButton(
        tooltip: i.favorite ? t('unfavorite') : t('favorite'),
        icon: Icon(
          Symbols.star_rounded,
          fill: i.favorite ? 1 : 0,
          color: i.favorite ? Theme.of(context).colorScheme.primary : null,
        ),
        onPressed: writable
            ? () => repo.setFavorite(vaultId, i.id, !i.favorite)
            : null,
      ),
      if (writable && !locked)
        IconButton(
          key: const Key('item.edit'),
          tooltip: t('edit'),
          icon: const Icon(Symbols.edit_rounded),
          onPressed: () => context.push('/vault/edit/$vaultId/${i.id}'),
        ),
      PopupMenuButton<String>(
        onSelected: (v) async {
          try {
            switch (v) {
              case 'wifi_qr':
                await showWifiQrDialog(context, i);
              case 'change_password':
                if (changePwUrl != null) {
                  await launchUrl(
                    changePwUrl,
                    mode: LaunchMode.externalApplication,
                  );
                }
              case 'duplicate':
                final copy = await ref
                    .read(lisoProvider)
                    .requireValue
                    .items
                    .duplicate(vaultId, i.id);
                if (!context.mounted) return;
                showSnack(
                  context,
                  t('item_duplicated'),
                  kind: SnackKind.success,
                );
                if (embedded) {
                  ref.read(selectedItemProvider.notifier).select((
                    vaultId,
                    copy.id,
                  ));
                } else {
                  context.go('/vault/item/$vaultId/${copy.id}');
                }
              case 'history':
                await showItemHistorySheet(
                  context,
                  ref,
                  vaultId: vaultId,
                  itemId: i.id,
                  writable: writable,
                );
              case 'send':
                final lines = <String>[
                  for (final f in i.fields)
                    if (!fieldIsEmpty(f) && !layoutFieldTypes.contains(f.type))
                      '${fieldLabel(f, tmpl)}: ${fieldText(f)}',
                ];
                await showCreateSendDialog(
                  context,
                  ref,
                  initialTitle: i.title,
                  initialText: lines.join('\n'),
                  initialNotes: i.notes.isEmpty ? null : i.notes,
                );
              case 'protect':
                // Removing protection exposes the secrets, so it needs the same check as
                // revealing them when the item has not been unlocked yet.
                final allowed =
                    !locked ||
                    await reauthenticate(
                      context,
                      ref,
                      reason: t('authenticate_to_view'),
                    );
                if (allowed) {
                  await repo.setProtected(vaultId, i.id, !i.protected);
                }
              case 'folder':
                await _moveToFolder(context, ref);
              case 'vault':
                await _moveToVault(context, ref);
              case 'trash':
                await _trash(context, ref);
            }
          } on Object catch (e) {
            if (context.mounted) showError(context, e);
          }
        },
        itemBuilder: (_) => [
          if (wifiQr != null && !locked)
            PopupMenuItem(
              key: const Key('item.wifi_qr_menu'),
              value: 'wifi_qr',
              child: Text(t('wifi_qr')),
            ),
          if (changePwUrl != null && !locked)
            PopupMenuItem(
              key: const Key('item.change_password'),
              value: 'change_password',
              child: Text(t('change_password_site')),
            ),
          if (writable && !locked)
            PopupMenuItem(
              key: const Key('item.duplicate'),
              value: 'duplicate',
              child: Text(t('duplicate')),
            ),
          if (!localOnly && !locked)
            PopupMenuItem(
              key: const Key('item.send'),
              value: 'send',
              child: Text(t('liso_send')),
            ),
          if (!localOnly && !locked)
            PopupMenuItem(
              key: const Key('item.history'),
              value: 'history',
              child: Text(t('version_history')),
            ),
          if (writable)
            PopupMenuItem(
              value: 'protect',
              child: Text(i.protected ? t('unprotect') : t('protect')),
            ),
          if (writable)
            PopupMenuItem(value: 'folder', child: Text(t('move_to_folder'))),
          if (writable)
            PopupMenuItem(value: 'vault', child: Text(t('move_to_vault'))),
          if (writable)
            PopupMenuItem(
              key: const Key('item.trash'),
              value: 'trash',
              child: Text(t('move_to_trash')),
            ),
        ],
      ),
    ];
    final scheme = Theme.of(context).colorScheme;
    final body = locked
        ? EmptyState(
            icon: Symbols.shield_rounded,
            title: t('protected_item'),
            message: t('protected_item_desc'),
            action: FilledButton(
              key: const Key('item.reveal'),
              onPressed: () async {
                if (await reauthenticate(
                  context,
                  ref,
                  reason: t('authenticate_to_view'),
                )) {
                  ref.read(revealedProtectedProvider.notifier).reveal(i.id);
                }
              },
              child: Text(t('authenticate')),
            ),
          )
        : ListView(
            padding: EdgeInsets.only(bottom: bottomInset(context, extra: 32)),
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
                child: Row(
                  children: [
                    ItemAvatar(
                      template: tmpl,
                      title: i.title,
                      item: i,
                      vaultId: vaultId,
                      size: 60,
                    ),
                    const SizedBox(width: 16),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            i.title.isEmpty ? t('untitled') : i.title,
                            style: Theme.of(context).textTheme.headlineSmall
                                ?.copyWith(fontWeight: FontWeight.w700),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            [
                              tmpl?.title ??
                                  (cryptoFeaturesAvailable ||
                                          !isCryptoTemplateId(
                                            i.template.templateId,
                                          )
                                      ? i.template.templateId
                                      : t('item')),
                              repo.vaultName(vaultId),
                            ].where((s) => s.isNotEmpty).join(' · '),
                            style: Theme.of(context).textTheme.bodyMedium
                                ?.copyWith(color: scheme.onSurfaceVariant),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              if (i.conflicts?.isNotEmpty ?? false)
                ConflictResolutionSection(
                  vaultId: vaultId,
                  item: i,
                  template: tmpl,
                  writable: writable,
                ),
              if (wifiQr != null)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                  child: Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: OutlinedButton.icon(
                      key: const Key('item.wifi_qr_btn'),
                      onPressed: () => showWifiQrDialog(context, i),
                      icon: const Icon(Symbols.qr_code_2_rounded),
                      label: Text(t('wifi_qr')),
                    ),
                  ),
                ),
              for (final (label, fields) in _groups(
                _visibleFields(i.fields),
                tmpl,
              )) ...[
                if (label != null) SectionTitle(label),
                FieldGroup(
                  children: [
                    for (final f in fields)
                      FieldView(
                        field: f,
                        template: tmpl,
                        onNextHotp:
                            f is ItemFieldHotp && f.value != null && writable
                            ? () => repo.nextHotp(
                                OtpEntry(
                                  vaultId: vaultId,
                                  item: i,
                                  fieldId: f.id,
                                  hotp: f.value,
                                ),
                              )
                            : null,
                      ),
                  ],
                ),
              ],
              if (_extraUrls(i, tmpl) case final urls when urls.isNotEmpty) ...[
                SectionTitle(t('websites')),
                FieldGroup(
                  children: [
                    for (final u in urls)
                      FieldView(
                        field: ItemFieldUrl(
                          id: 'url',
                          sensitive: false,
                          value: u,
                        ),
                        template: null,
                      ),
                  ],
                ),
              ],
              if (i.notes.isNotEmpty) ...[
                SectionTitle(t('notes')),
                FieldGroup(
                  children: [
                    Padding(
                      padding: const EdgeInsets.all(16),
                      child: MarkdownBody(text: i.notes, scrollable: false),
                    ),
                  ],
                ),
              ],
              if (i.tags.isNotEmpty) ...[
                SectionTitle(t('tags')),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      for (final tag in i.tags) Chip(label: Text('#$tag')),
                    ],
                  ),
                ),
              ],
              if (i.attachments.isNotEmpty) ...[
                SectionTitle(t('attachments')),
                FieldGroup(
                  children: [
                    for (final fid in i.attachments)
                      FileTile(vaultId: vaultId, fileId: fid),
                  ],
                ),
              ],
              if (i.passwordHistory.isNotEmpty) ...[
                const SizedBox(height: 12),
                FieldGroup(
                  children: [
                    ExpansionTile(
                      shape: const Border(),
                      collapsedShape: const Border(),
                      title: Text(t('password_history')),
                      subtitle: Text(
                        tp('passwords_count', i.passwordHistory.length),
                      ),
                      children: [
                        for (final h in i.passwordHistory)
                          SecretTile(
                            label: humaneDateTime(h.changedAt),
                            value: h.value,
                          ),
                      ],
                    ),
                  ],
                ),
              ],
              if (cryptoFeaturesAvailable && Web3ItemSection.appliesTo(i))
                Web3ItemSection(item: i, locked: locked),
              SectionTitle(t('details')),
              FieldGroup(
                children: [
                  Tooltip(
                    message: fullDateTime(i.updatedAt),
                    child: FieldRow(
                      label: t('modified'),
                      value: Text(timeAgo(i.updatedAt)),
                    ),
                  ),
                  Tooltip(
                    message: fullDateTime(i.createdAt),
                    child: FieldRow(
                      label: t('created'),
                      value: Text(
                        humaneDate(
                          DateTime.fromMillisecondsSinceEpoch(i.createdAt),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ],
          );
    if (embedded) {
      return Column(
        children: [
          Align(
            alignment: Alignment.centerRight,
            child: Row(mainAxisSize: MainAxisSize.min, children: actions),
          ),
          Expanded(child: body),
        ],
      );
    }
    return Scaffold(
      appBar: AppBar(actions: actions),
      body: body,
    );
  }
}

/// Fields worth showing: non-empty values, and section headers only when a non-empty value
/// follows them before the next section.
List<ItemField> _visibleFields(List<ItemField> fields) {
  final out = <ItemField>[];
  ItemFieldSection? pending;
  for (final f in fields) {
    if (f is ItemFieldSection) {
      pending = f;
    } else if (!fieldIsEmpty(f) &&
        f is! ItemFieldDivider &&
        f is! ItemFieldSpacer) {
      if (pending != null) out.add(pending);
      pending = null;
      out.add(f);
    }
  }
  return out;
}

/// Groups the visible fields under their section titles (null for fields before any section).
List<(String?, List<ItemField>)> _groups(
  List<ItemField> fields,
  Template? tmpl,
) {
  final out = <(String?, List<ItemField>)>[];
  String? label;
  var current = <ItemField>[];
  void flush() {
    if (current.isNotEmpty) out.add((label, current));
    current = [];
  }

  for (final f in fields) {
    if (f is ItemFieldSection) {
      flush();
      label = fieldLabel(f, tmpl);
    } else if (f is! ItemFieldDivider && f is! ItemFieldSpacer) {
      current.add(f);
    }
  }
  flush();
  return out;
}

/// The item's websites, minus the ones its template's website fields already show.
List<String> _extraUrls(ItemRecord i, Template? tmpl) {
  final shown = <String>{};
  for (final tf in tmpl?.fields ?? const <TemplateField>[]) {
    if (tf.type != 'url' || tf.key == null) continue;
    for (final f in i.fields) {
      final v = f.id == tf.key ? fieldValue(f) : null;
      if (v is String && v.isNotEmpty) {
        shown
          ..add(v)
          ..add(v.contains('://') ? v : 'https://$v');
      }
    }
  }
  return [
    for (final u in i.urls)
      if (!shown.contains(u.url)) u.url,
  ];
}
