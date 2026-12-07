// SPDX-License-Identifier: AGPL-3.0-only
import 'package:liso_packs/liso_packs.dart' show PackRegistry, Template;
import 'package:material_ui/material_ui.dart';
import 'package:material_symbols_icons/symbols.dart';

import '../l10n/l10n.dart';
import 'adaptive_sheet.dart';
import 'brand_catalog.dart';
import 'icons.dart';
import 'segmented.dart';
import 'semantic_icons.dart';

/// Result returned by [pickItemIcon]; `null` future means cancelled, whereas `(icon: null)`
/// means the user explicitly reset the item back to Automatic icon detection.
typedef IconPickResult = ({String? icon});

/// Opens an adaptive sheet/dialog to pick a manual `brand:<slug>` or `icon:<id>` override,
/// or reset to Automatic.
Future<IconPickResult?> pickItemIcon(
  BuildContext context, {
  String? currentIcon,
  required String title,
  Template? template,
  List<String> urls = const [],
  List<String> appIds = const [],
  String? folderName,
  String? issuer,
  PackRegistry? packs,
}) async {
  await BrandCatalog.instance.ensureLoaded();
  if (!context.mounted) return null;
  return showAdaptiveSheet<IconPickResult>(
    context,
    title: t('choose_icon'),
    builder: (c) => _IconPickerSheet(
      currentIcon: currentIcon,
      title: title,
      template: template,
      urls: urls,
      appIds: appIds,
      folderName: folderName,
      issuer: issuer,
      packs: packs,
    ),
  );
}

class _IconPickerSheet extends StatefulWidget {
  const _IconPickerSheet({
    required this.currentIcon,
    required this.title,
    required this.template,
    required this.urls,
    required this.appIds,
    required this.folderName,
    required this.issuer,
    required this.packs,
  });

  final String? currentIcon;
  final String title;
  final Template? template;
  final List<String> urls;
  final List<String> appIds;
  final String? folderName;
  final String? issuer;
  final PackRegistry? packs;

  @override
  State<_IconPickerSheet> createState() => _IconPickerSheetState();
}

class _IconPickerSheetState extends State<_IconPickerSheet> {
  final _search = TextEditingController();
  late int _tab = (widget.currentIcon?.startsWith('icon:') ?? false) ? 1 : 0;

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final query = _search.text;
    final brands = BrandCatalog.instance.search(query);
    final symbols = SemanticIcons.search(query);
    final isAuto = widget.currentIcon == null || widget.currentIcon!.isEmpty;

    final autoBrand = BrandCatalog.instance.resolve(
      urls: widget.urls,
      appIds: widget.appIds,
      title: widget.title,
      issuer: widget.issuer,
      packs: widget.packs,
    );
    final autoSemantic = SemanticIcons.resolve(
      template: widget.template,
      title: widget.title,
      urls: widget.urls,
      folderName: widget.folderName,
      issuer: widget.issuer,
    );

    final sheetHeight = (MediaQuery.sizeOf(context).height * 0.65).clamp(
      340.0,
      540.0,
    );

    return SizedBox(
      height: sheetHeight,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
            child: Material(
              color: isAuto
                  ? scheme.primaryContainer.withValues(alpha: 0.45)
                  : scheme.surfaceContainerHighest.withValues(alpha: 0.5),
              borderRadius: BorderRadius.circular(14),
              clipBehavior: Clip.antiAlias,
              child: ListTile(
                key: const Key('icon_picker.auto'),
                leading: autoBrand != null
                    ? IconBadgePreview.brand(autoBrand, size: 40)
                    : IconBadgePreview.semantic(autoSemantic, size: 40),
                title: Text(
                  t('icon_automatic'),
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
                subtitle: Text(
                  autoBrand?.title ?? autoSemantic.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                trailing: isAuto
                    ? Icon(Symbols.check_circle_rounded, color: scheme.primary)
                    : null,
                onTap: () => Navigator.pop(context, (icon: null)),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
            child: TextField(
              key: const Key('icon_picker.search'),
              controller: _search,
              onChanged: (_) => setState(() {}),
              decoration: InputDecoration(
                hintText: t('search_icons'),
                prefixIcon: const Icon(Symbols.search_rounded),
                suffixIcon: query.isEmpty
                    ? null
                    : IconButton(
                        icon: const Icon(Symbols.close_rounded),
                        onPressed: () {
                          _search.clear();
                          setState(() {});
                        },
                      ),
                isDense: true,
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
            child: Segmented<int>(
              segments: {
                0: '${t('icon_brands')} (${brands.length})',
                1: '${t('icon_symbols')} (${symbols.length})',
              },
              value: _tab,
              onChanged: (v) => setState(() => _tab = v),
            ),
          ),
          Expanded(
            child: _tab == 0
                ? _buildBrandGrid(brands, scheme)
                : _buildSymbolGrid(symbols, scheme),
          ),
        ],
      ),
    );
  }

  Widget _buildBrandGrid(List<BrandEntry> brands, ColorScheme scheme) {
    if (brands.isEmpty) {
      return Center(
        child: Text(
          t('no_results'),
          style: TextStyle(color: scheme.onSurfaceVariant),
        ),
      );
    }
    return GridView.builder(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 20),
      gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
        maxCrossAxisExtent: 96,
        mainAxisSpacing: 8,
        crossAxisSpacing: 8,
        childAspectRatio: 0.88,
      ),
      itemCount: brands.length,
      itemBuilder: (context, index) {
        final b = brands[index];
        final value = 'brand:${b.slug}';
        final selected = widget.currentIcon == value;
        return _IconGridTile(
          key: Key('icon_picker.brand.${b.slug}'),
          badge: IconBadgePreview.brand(b, size: 42),
          label: b.title,
          selected: selected,
          onTap: () => Navigator.pop(context, (icon: value)),
        );
      },
    );
  }

  Widget _buildSymbolGrid(List<SemanticIconEntry> symbols, ColorScheme scheme) {
    if (symbols.isEmpty) {
      return Center(
        child: Text(
          t('no_results'),
          style: TextStyle(color: scheme.onSurfaceVariant),
        ),
      );
    }
    return GridView.builder(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 20),
      gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
        maxCrossAxisExtent: 96,
        mainAxisSpacing: 8,
        crossAxisSpacing: 8,
        childAspectRatio: 0.88,
      ),
      itemCount: symbols.length,
      itemBuilder: (context, index) {
        final s = symbols[index];
        final value = 'icon:${s.id}';
        final selected = widget.currentIcon == value;
        return _IconGridTile(
          key: Key('icon_picker.symbol.${s.id}'),
          badge: IconBadgePreview.semantic(s, size: 42),
          label: s.label,
          selected: selected,
          onTap: () => Navigator.pop(context, (icon: value)),
        );
      },
    );
  }
}

class _IconGridTile extends StatelessWidget {
  const _IconGridTile({
    super.key,
    required this.badge,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final Widget badge;
  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Material(
      color: selected
          ? scheme.primaryContainer.withValues(alpha: 0.45)
          : Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: selected
            ? BorderSide(color: scheme.primary, width: 1.5)
            : BorderSide.none,
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 8),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              badge,
              const SizedBox(height: 6),
              Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.labelSmall,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
