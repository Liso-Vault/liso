// SPDX-License-Identifier: AGPL-3.0-only
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:material_symbols_icons/symbols.dart';

import '../../l10n/l10n.dart';
import '../../state/providers.dart';
import '../../state/vault_repository.dart';
import '../../ui/icons.dart';
import '../../ui/widgets.dart';
import 'adaptive_shell.dart';

class _Action {
  const _Action(this.icon, this.labelKey, this.route);
  final IconData icon;
  final String labelKey;
  final String? route;
}

const List<_Action> _actions = [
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
      builder: (c) => const Dialog(
        alignment: Alignment.topCenter,
        insetPadding: EdgeInsets.fromLTRB(24, 80, 24, 24),
        child: SizedBox(width: 560, height: 480, child: _Palette()),
      ),
    );

class _Palette extends ConsumerStatefulWidget {
  const _Palette();

  @override
  ConsumerState<_Palette> createState() => _PaletteState();
}

class _PaletteState extends ConsumerState<_Palette> {
  String _q = '';

  void _run(_Action a) {
    Navigator.pop(context);
    if (a.route == null) {
      ref.read(lisoOrNullProvider)?.lock();
    } else {
      // Phones have no Health tab: it opens from Settings there.
      // Generator and Encryption Tool have their own place in the tablet/desktop sidebar.
      final phone = isPhoneLayout(context);
      final route = switch (a.route!) {
        '/health' when phone => '/settings/health',
        '/settings/generator' when !phone => '/generator',
        '/settings/cipher' when !phone => '/cipher',
        final r => r,
      };
      GoRouter.of(context).go(route);
    }
  }

  @override
  Widget build(BuildContext context) {
    final q = _q.trim().toLowerCase();
    final actions = [
      for (final a in _actions)
        if (q.isEmpty || t(a.labelKey).toLowerCase().contains(q)) a,
    ];
    final items = q.isEmpty
        ? const <Never>[]
        : ref.watch(itemsProvider(ItemFilter(query: q)));
    final repo = ref.watch(vaultRepositoryProvider);
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.all(12),
          child: TextField(
            key: const Key('palette.search'),
            autofocus: true,
            autocorrect: false,
            textInputAction: TextInputAction.search,
            decoration: InputDecoration(
              prefixIcon: const Icon(Symbols.search_rounded),
              hintText: t('command_palette_hint'),
            ).pill(context),
            onChanged: (v) => setState(() => _q = v),
            onSubmitted: (_) {
              if (items.isNotEmpty) {
                Navigator.pop(context);
                context.go(
                  '/vault/item/${items.first.vaultId}/${items.first.item.id}',
                );
              } else if (actions.isNotEmpty) {
                _run(actions.first);
              }
            },
          ),
        ),
        Expanded(
          child: ListView(
            children: [
              for (final vi in items.take(20))
                ListTile(
                  leading: Icon(packIcon(repo?.templateFor(vi.item)?.icon)),
                  title: Text(
                    vi.item.title.isEmpty ? t('untitled') : vi.item.title,
                  ),
                  onTap: () {
                    Navigator.pop(context);
                    context.go('/vault/item/${vi.vaultId}/${vi.item.id}');
                  },
                ),
              if (items.isNotEmpty) const Divider(),
              for (final a in actions)
                ListTile(
                  leading: Icon(a.icon),
                  title: Text(t(a.labelKey)),
                  onTap: () => _run(a),
                ),
            ],
          ),
        ),
      ],
    );
  }
}
