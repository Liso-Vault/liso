// SPDX-License-Identifier: AGPL-3.0-only
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:material_symbols_icons/symbols.dart';

import '../../l10n/l10n.dart';
import '../../state/providers.dart';
import '../../state/vault_repository.dart';
import '../../ui/adaptive_sheet.dart';
import '../../ui/dialogs.dart';
import '../../ui/icons.dart';
import '../../ui/snack.dart';
import '../../ui/widgets.dart';
import '../settings/settings_tiles.dart';
import 'item_edit_screen.dart' show addableFieldTypes;
import '../../ui/insets.dart';

/// Field types that hold secrets by default in the builder.
const Set<String> _sensitiveTypes = {
  'password',
  'pin',
  'secretText',
  'totp',
  'hotp',
  'cardNumber',
};

/// User templates (custom item types).
class TemplatesScreen extends ConsumerWidget {
  const TemplatesScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.watch(vaultRevisionProvider);
    final repo = ref.watch(vaultRepositoryProvider);
    if (repo == null) return const Scaffold();
    final list = repo.customTemplates();
    return Scaffold(
      appBar: SettingsAppBar(title: t('custom_templates')),
      floatingActionButton: GradientFab(
        key: const Key('templates.add'),
        icon: const Icon(Symbols.add_rounded),
        label: Text(t('new_template')),
        onPressed: () => context.go('/settings/templates/edit'),
      ),
      body: list.isEmpty
          ? EmptyState(
              icon: Symbols.dashboard_customize_rounded,
              title: t('no_custom_templates'),
              message: t('no_custom_templates_desc'),
            )
          : PageBody(
              child: ListView(
                padding: EdgeInsets.only(
                  bottom: bottomInset(context, extra: 96),
                ),
                children: [
                  SettingsSection(
                    topPadding: 12,
                    children: [
                      for (final (vaultId, r) in list)
                        SettingsRow(
                          icon: packIcon(r.definition.icon),
                          title: r.definition.title,
                          subtitle: tp(
                            'fields_count',
                            r.definition.fields.length,
                          ),
                          onTap: () =>
                              context.go('/settings/templates/edit?id=${r.id}'),
                          trailing: IconButton(
                            tooltip: t('delete'),
                            icon: Icon(
                              Symbols.delete_rounded,
                              size: 20,
                              color: Theme.of(context)
                                  .colorScheme
                                  .onSurfaceVariant,
                            ),
                            onPressed: () async {
                              final ok = await confirmDialog(
                                context,
                                title: t('delete_template'),
                                message: t('delete_template_desc'),
                                confirmLabel: t('delete'),
                                destructive: true,
                              );
                              if (!ok) return;
                              try {
                                await repo.deleteCustomTemplate(vaultId, r.id);
                              } on Object catch (e) {
                                if (context.mounted) showError(context, e);
                              }
                            },
                          ),
                        ),
                    ],
                  ),
                ],
              ),
            ),
    );
  }
}

class _DraftField {
  _DraftField({
    required this.type,
    String label = '',
    this.sensitive = false,
    String? key,
  }) : label = TextEditingController(text: label),
       key = key ?? 'f${DateTime.now().microsecondsSinceEpoch}';
  String type;
  final TextEditingController label;
  bool sensitive;
  final String key;
}

/// Builds or edits a user template: title, icon, ordered fields.
class TemplateBuilderScreen extends ConsumerStatefulWidget {
  const TemplateBuilderScreen({super.key, this.recordId});
  final String? recordId;

  @override
  ConsumerState<TemplateBuilderScreen> createState() =>
      _TemplateBuilderScreenState();
}

class _TemplateBuilderScreenState extends ConsumerState<TemplateBuilderScreen> {
  final _title = TextEditingController();
  String _icon = builderIcons.first;
  final List<_DraftField> _fields = [];
  String? _vaultId;
  int _version = 1;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    final repo = ref.read(vaultRepositoryProvider);
    if (repo != null && widget.recordId != null) {
      for (final (vaultId, r) in repo.customTemplates()) {
        if (r.id != widget.recordId) continue;
        final d = r.definition;
        _vaultId = vaultId;
        _version = d.version + 1;
        _title.text = d.title;
        _icon = d.icon ?? _icon;
        for (final f in d.fields) {
          _fields.add(
            _DraftField(
              type: f.type.wire,
              label: f.label ?? '',
              sensitive: f.sensitive ?? false,
              key: f.key,
            ),
          );
        }
      }
    }
    if (_fields.isEmpty) _fields.add(_DraftField(type: 'textField'));
  }

  @override
  void dispose() {
    _title.dispose();
    for (final f in _fields) {
      f.label.dispose();
    }
    super.dispose();
  }

  Future<void> _save() async {
    final repo = ref.read(vaultRepositoryProvider);
    if (repo == null) return;
    if (_title.text.trim().isEmpty) {
      showSnack(context, t('template_title_required'), kind: SnackKind.error);
      return;
    }
    setState(() => _saving = true);
    try {
      await repo.saveCustomTemplate(
        vaultId: _vaultId,
        recordId: widget.recordId,
        title: _title.text.trim(),
        icon: _icon,
        version: _version,
        fields: [
          for (final f in _fields)
            {
              'key': f.key,
              'type': f.type,
              if (f.label.text.trim().isNotEmpty) 'label': f.label.text.trim(),
              if (f.sensitive) 'sensitive': true,
            },
        ],
      );
      if (mounted) context.go('/settings/templates');
    } on Object catch (e) {
      if (mounted) showError(context, e);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _addField() async {
    final type = await showAdaptiveSheet<String>(
      context,
      title: t('add_field'),
      builder: (c) => ListView(
        shrinkWrap: true,
        padding: const EdgeInsets.only(bottom: 12),
        children: [
          for (final ty in addableFieldTypes)
            ListTile(
              title: Text(t('field_$ty')),
              onTap: () => Navigator.pop(c, ty),
            ),
        ],
      ),
    );
    if (type != null) {
      setState(
        () => _fields.add(
          _DraftField(type: type, sensitive: _sensitiveTypes.contains(type)),
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: SettingsAppBar(
        title: widget.recordId == null ? t('new_template') : t('edit_template'),
        actions: [
          TextButton(
            key: const Key('template.save'),
            onPressed: _saving ? null : _save,
            child: Text(t('save')),
          ),
        ],
      ),
      floatingActionButton: GradientFab(
        tooltip: t('add_field'),
        onPressed: _addField,
        child: const Icon(Symbols.add_rounded),
      ),
      body: PageBody(
        child: CustomScrollView(
          slivers: [
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(20, 12, 20, 4),
              sliver: SliverToBoxAdapter(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    TextField(
                      key: const Key('template.title'),
                      controller: _title,
                      textCapitalization: TextCapitalization.words,
                      textInputAction: TextInputAction.next,
                      decoration: InputDecoration(labelText: t('template_name')),
                    ),
                    SettingsSectionHeader(
                      t('icon'),
                      topPadding: 20,
                      horizontalPadding: 0,
                    ),
                    const SizedBox(height: 4),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        for (final i in builderIcons)
                          ChoiceChip(
                            label: Icon(packIcon(i), size: 20),
                            selected: _icon == i,
                            onSelected: (_) => setState(() => _icon = i),
                          ),
                      ],
                    ),
                    SettingsSectionHeader(t('fields'), horizontalPadding: 0),
                  ],
                ),
              ),
            ),
            SliverPadding(
              padding: EdgeInsets.fromLTRB(
                20,
                0,
                20,
                bottomInset(context, extra: 96),
              ),
              sliver: SliverReorderableList(
                itemCount: _fields.length,
                onReorderItem: (a, b) =>
                    setState(() => _fields.insert(b, _fields.removeAt(a))),
                proxyDecorator: (child, _, animation) => AnimatedBuilder(
                  animation: animation,
                  builder: (context, child) {
                    final t = Curves.easeInOut.transform(animation.value);
                    return Material(
                      type: MaterialType.transparency,
                      child: Transform.scale(scale: 1 + 0.02 * t, child: child),
                    );
                  },
                  child: child,
                ),
                itemBuilder: (context, i) {
                  final f = _fields[i];
                  return Card(
                    key: ValueKey(f.key),
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(8, 4, 8, 4),
                      child: Row(
                        children: [
                          ReorderableDragStartListener(
                            index: i,
                            child: const Icon(Symbols.drag_indicator_rounded),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  t('field_${f.type}'),
                                  style: Theme.of(context).textTheme.labelSmall,
                                ),
                                TextField(
                                  controller: f.label,
                                  textCapitalization: TextCapitalization.words,
                                  textInputAction: TextInputAction.done,
                                  decoration: InputDecoration(
                                    hintText: t('field_label'),
                                  ),
                                ),
                              ],
                            ),
                          ),
                          if (f.type != 'section' && f.type != 'divider')
                            IconButton(
                              tooltip: t('sensitive'),
                              isSelected: f.sensitive,
                              icon: const Icon(Symbols.visibility_rounded),
                              selectedIcon: const Icon(
                                Symbols.visibility_off_rounded,
                              ),
                              onPressed: () =>
                                  setState(() => f.sensitive = !f.sensitive),
                            ),
                          IconButton(
                            tooltip: t('remove'),
                            icon: const Icon(Symbols.close_rounded),
                            onPressed: () => setState(
                              () => _fields.removeAt(i).label.dispose(),
                            ),
                          ),
                        ],
                      ),
                    ),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}
