// SPDX-License-Identifier: AGPL-3.0-only
import 'dart:async';

import 'package:flutter/services.dart';
import 'package:liso_contracts/liso_contracts.dart';
import 'package:liso_sdk/liso_sdk.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:material_symbols_icons/symbols.dart';

import '../../l10n/l10n.dart';
import '../../state/providers.dart';
import '../../state/vault_repository.dart';
import '../../ui/icons.dart';
import '../../ui/snack.dart';
import '../../ui/widgets.dart';
import '../assistant/organizer_screen.dart';
import '../cloud/cloud_plan.dart';
import '../support/support.dart';
import '../support/support_chat_client.dart' show supportChatEnabled;
import '../support/support_chat_screen.dart';
import '../vault/smart_cleanup.dart';
import 'adaptive_shell.dart';

class _Action {
  const _Action(this.icon, this.labelKey, this.route);
  final IconData icon;
  final String labelKey;
  final String? route;
}

const List<_Action> _actions = [
  _Action(Symbols.key_rounded, 'palette_generate_copy', 'generate-copy'),
  _Action(Symbols.fact_check_rounded, 'smart_cleanup', '/vault/cleanup'),
  _Action(Symbols.monitor_heart_rounded, 'guided_rotation', '/health?rotate=1'),
  _Action(Symbols.chat_rounded, 'ask_liso_help', 'support-chat'),
  _Action(
    Symbols.auto_awesome_rounded,
    'vault_organizer',
    '/settings/organizer',
  ),
  _Action(Symbols.add_rounded, 'add_item', '/vault/new'),
  _Action(
    Symbols.password_rounded,
    'password_generator',
    '/settings/generator',
  ),
  _Action(Symbols.monitor_heart_rounded, 'password_health', '/health'),
  _Action(Symbols.pin_rounded, 'two_factor', '/otp'),
  _Action(Symbols.folder_rounded, 'files', '/files'),
  _Action(Symbols.delete_rounded, 'trash', '/settings/trash'),
  _Action(
    Symbols.enhanced_encryption_rounded,
    'encryption_tool',
    '/settings/cipher',
  ),
  _Action(Symbols.file_download_rounded, 'import_items', '/settings/import'),
  _Action(Symbols.file_upload_rounded, 'export_vault', '/settings/export'),
  _Action(Symbols.devices_rounded, 'devices', '/settings/devices'),
  _Action(Symbols.settings_rounded, 'settings', '/settings'),
  _Action(Symbols.lock_rounded, 'lock_vault', null),
];

/// Cmd/Ctrl+K: search items and jump to actions.
Future<void> showCommandPalette(BuildContext context, WidgetRef ref) =>
    showDialog<void>(
      context: context,
      builder: (c) => Dialog(
        alignment: Alignment.topCenter,
        insetPadding: EdgeInsets.fromLTRB(24, 80, 24, 24),
        child: SizedBox(width: 560, height: 480, child: _Palette(context)),
      ),
    );

class _Palette extends ConsumerStatefulWidget {
  const _Palette(this.host);
  final BuildContext host;

  @override
  ConsumerState<_Palette> createState() => _PaletteState();
}

class _PaletteState extends ConsumerState<_Palette> {
  final _search = TextEditingController();
  String _q = '';
  int _selected = 0;
  final _scroll = ScrollController();
  static const _rowHeight = 54.0;

  @override
  void dispose() {
    _search.dispose();
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _run(_Action a) async {
    final host = widget.host;
    final liso = ref.read(lisoOrNullProvider);
    final clipboard = ref.read(clipboardProvider);
    Navigator.pop(context);
    if (!host.mounted) return;
    if (a.route == null) {
      if (liso != null) await liso.lock();
      return;
    }
    switch (a.route) {
      case 'generate-copy':
        await clipboard.copy(
          SecretGenerator.generate(const GeneratorOptions()).value,
        );
        if (host.mounted) showSnack(host, t('copied_to_clipboard'));
      case 'support-chat':
        await showSupportChat(host, supportContext: SupportContext.of(host));
      default:
        final phone = isPhoneLayout(host);
        final route = switch (a.route!) {
          '/health' when phone => '/settings/health',
          '/health?rotate=1' when phone => '/settings/health?rotate=1',
          '/settings/generator' when !phone => '/generator',
          '/settings/cipher' when !phone => '/cipher',
          final r => r,
        };
        GoRouter.of(host).go(route);
    }
  }

  void _open(VaultItem entry) {
    final host = widget.host;
    Navigator.pop(context);
    if (host.mounted) host.go('/vault/item/${entry.vaultId}/${entry.item.id}');
  }

  bool _copy(VaultItem entry, LogicalKeyboardKey key, bool shift) {
    final repo = ref.read(vaultRepositoryProvider);
    final item = repo?.find(entry.vaultId, entry.item.id)?.item;
    if (item == null || item.protected || item.trashedAt != null) return false;
    String? value;
    if (key == LogicalKeyboardKey.keyT) {
      if (!ref.read(premiumProvider)) return false;
      final totp = item.fields
          .whereType<ItemFieldTotp>()
          .map((f) => f.value)
          .nonNulls
          .firstOrNull;
      if (totp != null) {
        try {
          value = Otp.totp(totp);
        } on Object catch (err) {
          // A malformed secret (bad base32, digits out of range): say so instead of throwing.
          final host = widget.host;
          Navigator.pop(context);
          if (host.mounted) showError(host, err);
          return true;
        }
      }
    } else if (shift) {
      value = itemUsername(item);
    } else {
      value = item.fields
          .whereType<ItemFieldPassword>()
          .map((f) => f.value)
          .where((v) => v.isNotEmpty)
          .firstOrNull;
    }
    if (value == null || value.isEmpty) return false;
    final host = widget.host;
    unawaited(ref.read(clipboardProvider).copy(value));
    Navigator.pop(context);
    if (host.mounted) showSnack(host, t('copied_to_clipboard'));
    return true;
  }

  @override
  Widget build(BuildContext context) {
    final q = _q.trim().toLowerCase();
    final prefix = q.isEmpty ? '' : q[0];
    final tagged = prefix == '#';
    final folder = prefix == '/';
    final actionsOnly = prefix == '>';
    final query = tagged || folder || actionsOnly ? q.substring(1).trim() : q;
    final tokens = query
        .split(RegExp(r'\s+'))
        .where((s) => s.isNotEmpty)
        .toList();
    final enabled = ref.watch(organizerEnabledProvider);
    final premium = ref.watch(premiumProvider);
    final repo = ref.watch(vaultRepositoryProvider);
    final actions = [
      if (!tagged && !folder)
        for (final a in _actions)
          if ((a.route != '/settings/organizer' || enabled) &&
              (a.route != '/health?rotate=1' || premium) &&
              (a.route != 'support-chat' || supportChatEnabled) &&
              paletteScore(tokens, [t(a.labelKey)]) != null)
            a,
    ];
    final ranks = <(VaultItem, int)>[];
    if (!actionsOnly && q.isNotEmpty) {
      final records = ref.watch(itemsProvider(const ItemFilter()));
      final names = <String, Map<String, String>>{};
      for (final entry in records) {
        final item = entry.item;
        final folders = folder
            ? names.putIfAbsent(
                entry.vaultId,
                () => {
                  for (final f
                      in repo?.folders(entry.vaultId) ?? <FolderRecord>[])
                    f.id: f.nameValue,
                },
              )
            : const <String, String>{};
        final fields = tagged
            ? item.tags
            : folder
            ? [?folders[item.folderId]]
            : [
                item.title,
                if (!item.protected) ...[
                  itemUsername(item),
                  ...itemDomains(item),
                  ...item.tags,
                ],
              ];
        if (fields.isEmpty) continue;
        final rank = paletteScore(tokens, fields);
        if (rank != null) ranks.add((entry, rank));
      }
    }
    ranks.sort((a, b) {
      final score = b.$2.compareTo(a.$2);
      return score != 0 ? score : a.$1.item.title.compareTo(b.$1.item.title);
    });
    final items = ranks.take(20).map((r) => r.$1).toList();
    final count = items.length + actions.length;
    final active = count == 0 ? 0 : _selected.clamp(0, count - 1);
    void runAt(int index) {
      if (index < items.length) {
        _open(items[index]);
      } else if (index < count) {
        _run(actions[index - items.length]);
      }
    }

    return Focus(
      onKeyEvent: (_, event) {
        if (event is KeyUpEvent) return KeyEventResult.ignored;
        final keys = HardwareKeyboard.instance;
        final key = event.logicalKey;
        final copy = keys.isMetaPressed || keys.isControlPressed;
        if (key == LogicalKeyboardKey.escape) {
          Navigator.pop(context);
          return KeyEventResult.handled;
        }
        final delta = switch (key) {
          LogicalKeyboardKey.arrowUp => -1,
          LogicalKeyboardKey.arrowDown => 1,
          LogicalKeyboardKey.keyP when keys.isControlPressed => -1,
          LogicalKeyboardKey.keyN when keys.isControlPressed => 1,
          _ => 0,
        };
        if (delta != 0 && count > 0) {
          final next = (active + delta) % count;
          setState(() => _selected = next);
          if (_scroll.hasClients) {
            final position = _scroll.position;
            final top = next * _rowHeight;
            final bottom = top + _rowHeight - position.viewportDimension;
            if (top < position.pixels || bottom > position.pixels) {
              _scroll.jumpTo(
                (top < position.pixels ? top : bottom).clamp(
                  0.0,
                  position.maxScrollExtent,
                ),
              );
            }
          }
          return KeyEventResult.handled;
        }
        if ((key == LogicalKeyboardKey.enter ||
                key == LogicalKeyboardKey.numpadEnter) &&
            count > 0) {
          runAt(active);
          return KeyEventResult.handled;
        }
        if (copy &&
            active < items.length &&
            (key == LogicalKeyboardKey.keyC ||
                key == LogicalKeyboardKey.keyT) &&
            !(key == LogicalKeyboardKey.keyC &&
                !keys.isShiftPressed &&
                !_search.selection.isCollapsed) &&
            _copy(items[active], key, keys.isShiftPressed)) {
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      },
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.all(12),
            child: TextField(
              key: const Key('palette.search'),
              controller: _search,
              autofocus: true,
              autocorrect: false,
              textInputAction: TextInputAction.search,
              decoration: InputDecoration(
                prefixIcon: const Icon(Symbols.search_rounded),
                hintText: t('command_palette_hint'),
              ).pill(context),
              onChanged: (v) {
                if (_scroll.hasClients) _scroll.jumpTo(0);
                setState(() {
                  _q = v;
                  _selected = 0;
                });
              },
              onSubmitted: (_) => runAt(active),
            ),
          ),
          Expanded(
            child: ListView.builder(
              controller: _scroll,
              itemExtent: _rowHeight,
              itemCount: count,
              itemBuilder: (_, index) {
                final entry = index < items.length ? items[index] : null;
                final action = entry == null
                    ? actions[index - items.length]
                    : null;
                final title = entry?.item.title;
                return ListTile(
                  selected: index == active,
                  leading: Icon(
                    action?.icon ??
                        packIcon(repo?.templateFor(entry!.item)?.icon),
                  ),
                  title: Text(
                    action == null
                        ? (title == null || title.isEmpty
                              ? t('untitled')
                              : title)
                        : t(action.labelKey),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  onTap: () => runAt(index),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

/// Each query token can match a different field. Prefer exact and contiguous
/// matches to in-order character matches.
int? paletteScore(List<String> tokens, List<String> fields) {
  final searchable = fields.map((f) => f.toLowerCase()).toList();
  var total = 0;
  for (final token in tokens) {
    var best = 0;
    for (final field in searchable) {
      final start = field.indexOf(token);
      final score = field == token
          ? 60
          : start == 0
          ? 40
          : start > 0
          ? 25
          : _subsequence(token, field);
      if (score > best) best = score;
    }
    if (best == 0) return null;
    total += best;
  }
  return total;
}

int _subsequence(String token, String field) {
  var next = 0;
  for (final char in token.runes) {
    final match = field.indexOf(String.fromCharCode(char), next);
    if (match < 0) return 0;
    next = match + String.fromCharCode(char).length;
  }
  return 10;
}
