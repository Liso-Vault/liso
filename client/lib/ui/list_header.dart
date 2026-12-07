// SPDX-License-Identifier: AGPL-3.0-only
import 'package:material_ui/material_ui.dart';
import 'package:material_symbols_icons/symbols.dart';

import '../l10n/l10n.dart';
import 'theme.dart';
import 'widgets.dart';

/// Pill-shaped search bar shared by the main list tabs (Vault, 2FA, Files).
class ListSearchField extends StatelessWidget {
  const ListSearchField({
    super.key,
    required this.fieldKey,
    required this.controller,
    required this.query,
    required this.hintText,
    required this.onChanged,
    required this.onClear,
    this.padding = const EdgeInsets.fromLTRB(12, 8, 12, 4),
  });

  final Key fieldKey;
  final TextEditingController controller;
  final String query;
  final String hintText;
  final ValueChanged<String> onChanged;
  final VoidCallback onClear;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) => Material(
    color: Theme.of(context).scaffoldBackgroundColor,
    child: Padding(
      padding: padding,
      child: TextField(
        key: fieldKey,
        controller: controller,
        autocorrect: false,
        textInputAction: TextInputAction.search,
        decoration: InputDecoration(
          prefixIcon: const Icon(Symbols.search_rounded),
          hintText: hintText,
          suffixIcon: query.isEmpty
              ? null
              : IconButton(
                  tooltip: t('clear'),
                  icon: const Icon(Symbols.clear_rounded),
                  onPressed: onClear,
                ),
        ).pill(context),
        onChanged: onChanged,
      ),
    ),
  );
}

/// Filter chip that opens a dropdown menu with a checkmark beside the active option.
class FilterMenuChip<T> extends StatelessWidget {
  const FilterMenuChip({
    super.key,
    required this.label,
    required this.selected,
    required this.currentValue,
    required this.options,
    required this.onSelected,
  });

  final String label;
  final bool selected;
  final T currentValue;
  final List<(T, String)> options;
  final ValueChanged<T> onSelected;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return MenuAnchor(
      menuChildren: [
        for (final (v, text) in options)
          MenuItemButton(
            leadingIcon: Icon(
              v == currentValue ? Symbols.check_rounded : null,
              size: 18,
            ),
            onPressed: () => onSelected(v),
            child: Text(text),
          ),
      ],
      builder: (context, ctl, _) => FilterChip(
        label: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(label),
            const SizedBox(width: 2),
            Icon(
              Symbols.keyboard_arrow_down_rounded,
              size: 16,
              color: selected ? scheme.primary : scheme.onSurfaceVariant,
            ),
          ],
        ),
        selected: selected,
        onSelected: (_) => ctl.isOpen ? ctl.close() : ctl.open(),
      ),
    );
  }
}

/// Compact pill sort menu (`↕ Name ▾`) shared by Vault, 2FA, and Files.
class SortMenuButton<T> extends StatelessWidget {
  const SortMenuButton({
    super.key,
    required this.buttonKey,
    required this.value,
    required this.options,
    required this.onSelected,
  });

  final Key buttonKey;
  final T value;
  final List<(T, String)> options;
  final ValueChanged<T> onSelected;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final activeLabel = options
        .where((o) => o.$1 == value)
        .map((o) => o.$2)
        .firstOrNull;
    return MenuAnchor(
      menuChildren: [
        for (final (v, label) in options)
          MenuItemButton(
            leadingIcon: Icon(
              v == value ? Symbols.check_rounded : null,
              size: 18,
            ),
            onPressed: () => onSelected(v),
            child: Text(label),
          ),
      ],
      builder: (context, ctl, _) => Tooltip(
        message: t('sort'),
        child: Material(
          key: buttonKey,
          color: softFill(scheme),
          shape: const StadiumBorder(),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: () => ctl.isOpen ? ctl.close() : ctl.open(),
            customBorder: const StadiumBorder(),
            child: Padding(
              padding: const EdgeInsetsDirectional.fromSTEB(10, 6, 6, 6),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Symbols.swap_vert_rounded,
                    size: 16,
                    color: scheme.onSurfaceVariant,
                  ),
                  const SizedBox(width: 4),
                  Flexible(
                    child: Text(
                      activeLabel ?? t('sort'),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.labelMedium?.copyWith(
                        color: scheme.onSurface,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  const SizedBox(width: 2),
                  Icon(
                    Symbols.keyboard_arrow_down_rounded,
                    size: 16,
                    color: scheme.onSurfaceVariant,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Compact utility icon button sized to sit seamlessly beside [SortMenuButton] in [ListMetaBar].
class CompactBarIconButton extends StatelessWidget {
  const CompactBarIconButton({
    super.key,
    required this.icon,
    required this.tooltip,
    required this.onPressed,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) => IconButton(
    tooltip: tooltip,
    icon: Icon(icon, size: 20),
    onPressed: onPressed,
    padding: EdgeInsets.zero,
    visualDensity: VisualDensity.compact,
    constraints: const BoxConstraints.tightFor(width: 36, height: 36),
  );
}

/// Slim pinned metadata & controls strip below the search/filter area on Vault, 2FA, and Files:
/// item counter on the left, compact sort menu and optional list tools on the right.
class ListMetaBar extends StatelessWidget {
  const ListMetaBar({
    super.key,
    required this.countLabel,
    required this.sort,
    this.countKey,
    this.trailing = const [],
  });

  final String countLabel;
  final Key? countKey;
  final Widget sort;
  final List<Widget> trailing;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Material(
      color: theme.scaffoldBackgroundColor,
      child: Padding(
        padding: const EdgeInsetsDirectional.fromSTEB(16, 2, 10, 6),
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 38),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  countLabel,
                  key: countKey,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.labelMedium?.copyWith(
                    color: scheme.onSurfaceVariant,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 168),
                child: sort,
              ),
              if (trailing.isNotEmpty) ...[
                const SizedBox(width: 4),
                ...trailing,
              ],
            ],
          ),
        ),
      ),
    );
  }
}
