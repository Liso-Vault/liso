// SPDX-License-Identifier: AGPL-3.0-only
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:liso_packs/liso_packs.dart';
import 'package:material_ui/material_ui.dart';
import 'package:material_symbols_icons/symbols.dart';

import '../../l10n/l10n.dart';
import '../../state/vault_repository.dart';
import '../../ui/adaptive_sheet.dart';
import '../../ui/icons.dart';
import '../../ui/widgets.dart';
import '../../core/crypto_features.dart';

/// Chooses a template for a new item (pack templates, user templates and, on request, the
/// Liso 1 category templates).
Future<String?> pickTemplate(BuildContext context, WidgetRef ref) =>
    showAdaptiveSheet<String>(
      context,
      title: t('choose_a_template'),
      builder: (_) => const _TemplatePicker(),
    );

class _TemplatePicker extends ConsumerStatefulWidget {
  const _TemplatePicker();

  @override
  ConsumerState<_TemplatePicker> createState() => _TemplatePickerState();
}

class _TemplatePickerState extends ConsumerState<_TemplatePicker> {
  bool _legacy = false;
  String _q = '';

  /// The templates most people need, shown as large tiles.
  static const List<String> _popular = [
    'liso.login',
    'liso.secure-note',
    'liso.card',
    'liso.identity',
    'liso.wifi',
    'liso.document',
  ];

  Widget _tile(Template tm) {
    final theme = Theme.of(context);
    return Material(
      key: Key('template.${tm.id}'),
      color: theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.45),
      borderRadius: BorderRadius.circular(20),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => Navigator.pop(context, tm.id),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 14),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ItemIcon(packIcon(tm.icon), size: 48),
              const SizedBox(height: 8),
              Text(
                tm.title,
                maxLines: 2,
                textAlign: TextAlign.center,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.labelLarge,
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _row(Template tm) => ListTile(
    key: Key('template.${tm.id}'),
    leading: Icon(packIcon(tm.icon)),
    title: Text(tm.title),
    subtitle: tm.description == null
        ? null
        : Text(tm.description!, maxLines: 1),
    onTap: () => Navigator.pop(context, tm.id),
  );

  @override
  Widget build(BuildContext context) {
    final repo = ref.watch(vaultRepositoryProvider);
    if (repo == null || !repo.ready) return const SizedBox();
    final creatable = [
      for (final t in repo.creatableTemplates())
        if (cryptoFeaturesAvailable || !isCryptoTemplateId(t.id)) t,
    ];
    final legacy = [
      for (final t in repo.liso.packs.templates)
        if (t.legacyCategory != null &&
            (cryptoFeaturesAvailable || !isCryptoTemplateId(t.id)))
          t,
    ];
    final q = _q.trim().toLowerCase();
    final searching = q.isNotEmpty;
    final matches = [
      ...creatable,
      if (_legacy || searching) ...legacy,
    ].where((x) => x.title.toLowerCase().contains(q)).toList();
    final popular = [
      for (final id in _popular)
        ?creatable.where((t) => t.id == id).firstOrNull,
    ];
    final rest = creatable.where((t) => !_popular.contains(t.id)).toList();
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
          child: TextField(
            autocorrect: false,
            textInputAction: TextInputAction.search,
            decoration: InputDecoration(
              prefixIcon: const Icon(Symbols.search_rounded),
              hintText: t('search'),
            ).pill(context),
            onChanged: (v) => setState(() => _q = v),
          ),
        ),
        Flexible(
          child: ListView(
            shrinkWrap: true,
            padding: const EdgeInsets.only(bottom: 16),
            children: [
              if (searching)
                for (final tm in matches) _row(tm)
              else ...[
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                  child: LayoutBuilder(
                    builder: (context, c) {
                      const gap = 10.0;
                      final cols = c.maxWidth >= 480 ? 4 : 3;
                      final w = (c.maxWidth - gap * (cols - 1)) / cols;
                      return Wrap(
                        spacing: gap,
                        runSpacing: gap,
                        children: [
                          for (final tm in popular)
                            SizedBox(width: w, child: _tile(tm)),
                        ],
                      );
                    },
                  ),
                ),
                if (rest.isNotEmpty) ...[
                  SectionTitle(t('more_templates')),
                  for (final tm in rest) _row(tm),
                ],
                if (_legacy) ...[
                  SectionTitle(t('show_v1_categories')),
                  for (final tm in legacy) _row(tm),
                ],
                const Divider(height: 24),
                SwitchListTile(
                  value: _legacy,
                  onChanged: (v) => setState(() => _legacy = v),
                  title: Text(t('show_v1_categories')),
                ),
                ListTile(
                  leading: const Icon(Symbols.dashboard_customize_rounded),
                  title: Text(t('build_custom_template')),
                  onTap: () {
                    Navigator.pop(context);
                    GoRouter.of(context).go('/settings/templates/edit');
                  },
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }
}
