// SPDX-License-Identifier: AGPL-3.0-only
import 'package:material_ui/material_ui.dart';
import 'package:material_symbols_icons/symbols.dart';

import '../../ui/widgets.dart';

/// Circular outlined back button used in the Settings header.
class SettingsCircleBackButton extends StatelessWidget {
  const SettingsCircleBackButton({
    super.key,
    required this.onPressed,
    this.tooltip,
  });

  final VoidCallback onPressed;
  final String? tooltip;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final dark = Theme.of(context).brightness == Brightness.dark;
    final btn = Material(
      color: Colors.transparent,
      shape: const CircleBorder(),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onPressed,
        customBorder: const CircleBorder(),
        child: Container(
          width: 40,
          height: 40,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            border: Border.all(
              color: scheme.outlineVariant.withValues(alpha: dark ? 0.55 : 0.7),
              width: 1,
            ),
          ),
          alignment: Alignment.center,
          child: Icon(
            Symbols.arrow_back_rounded,
            size: 20,
            color: scheme.onSurface,
          ),
        ),
      ),
    );
    return tooltip == null ? btn : Tooltip(message: tooltip!, child: btn);
  }
}

/// Softly tinted rounded-square icon badge (40×40) for settings rows.
class SettingsIconBadge extends StatelessWidget {
  const SettingsIconBadge({
    super.key,
    required this.icon,
    this.color,
    this.filled = false,
    this.size = 40,
  });

  final IconData icon;
  final Color? color;
  final bool filled;
  final double size;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final dark = Theme.of(context).brightness == Brightness.dark;
    final tint = color ?? scheme.primary;
    final bgAlpha = dark ? 0.18 : 0.11;
    return Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: tint.withValues(alpha: bgAlpha),
        borderRadius: BorderRadius.circular(size * 0.3),
      ),
      child: Icon(
        icon,
        size: size * 0.52,
        color: tint,
        fill: filled ? 1 : 0,
        weight: 500,
      ),
    );
  }
}

/// Bold, clean section header with generous vertical rhythm.
class SettingsSectionHeader extends StatelessWidget {
  const SettingsSectionHeader(
    this.title, {
    super.key,
    this.topPadding = 26,
    this.horizontalPadding = 20,
  });

  final String title;
  final double topPadding;
  final double horizontalPadding;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: EdgeInsets.fromLTRB(
        horizontalPadding,
        topPadding,
        horizontalPadding,
        6,
      ),
      child: Text(
        title,
        style: theme.textTheme.titleSmall?.copyWith(
          fontSize: 15,
          fontWeight: FontWeight.w700,
          letterSpacing: -0.15,
          color: theme.colorScheme.onSurface,
        ),
      ),
    );
  }
}

/// Subtle hairline divider indented to align with row titles (never crossing the icon badge).
class SettingsRowDivider extends StatelessWidget {
  const SettingsRowDivider({
    super.key,
    this.indent = 74,
    this.endIndent = 20,
  });

  final double indent;
  final double endIndent;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final dark = Theme.of(context).brightness == Brightness.dark;
    return Divider(
      height: 1,
      thickness: 0.75,
      indent: indent,
      endIndent: endIndent,
      color: scheme.outlineVariant.withValues(alpha: dark ? 0.25 : 0.42),
    );
  }
}

/// Groups a section header with rows separated by inset hairlines.
class SettingsSection extends StatelessWidget {
  const SettingsSection({
    super.key,
    this.title,
    required this.children,
    this.pane = false,
    this.topPadding = 24,
  });

  final String? title;
  final List<Widget> children;
  final bool pane;
  final double topPadding;

  @override
  Widget build(BuildContext context) {
    if (children.isEmpty) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (title != null)
          SettingsSectionHeader(
            title!,
            topPadding: topPadding,
            horizontalPadding: pane ? 16 : 20,
          ),
        for (var i = 0; i < children.length; i++) ...[
          children[i],
          if (!pane && i < children.length - 1) const SettingsRowDivider(),
        ],
      ],
    );
  }
}

/// Semantic accent tones for Settings icon badges, calibrated for both light and dark modes.
abstract final class SettingsAccent {
  static Color amber(BuildContext context) =>
      Theme.of(context).brightness == Brightness.dark
      ? const Color(0xFFFBBF24)
      : const Color(0xFFC27803);

  static Color emerald(BuildContext context) =>
      Theme.of(context).brightness == Brightness.dark
      ? const Color(0xFF34D399)
      : const Color(0xFF059669);

  static Color blue(BuildContext context) =>
      Theme.of(context).brightness == Brightness.dark
      ? const Color(0xFF60A5FA)
      : const Color(0xFF2563EB);

  static Color violet(BuildContext context) =>
      Theme.of(context).brightness == Brightness.dark
      ? const Color(0xFFA78BFA)
      : const Color(0xFF7C3AED);

  static Color rose(BuildContext context) =>
      Theme.of(context).brightness == Brightness.dark
      ? const Color(0xFFFB7185)
      : const Color(0xFFE11D48);

  static Color slate(BuildContext context) =>
      Theme.of(context).colorScheme.onSurfaceVariant;
}

/// Clean Settings navigation/action row backed by [ListTile] for accessibility and test parity.
class SettingsRow extends StatelessWidget {
  const SettingsRow({
    super.key,
    this.tileKey,
    required this.icon,
    required this.title,
    this.subtitle,
    this.trailingValue,
    this.trailing,
    this.badgeColor,
    this.titleColor,
    this.selected = false,
    this.pane = false,
    this.showChevron = true,
    this.onTap,
  });

  final Key? tileKey;
  final IconData icon;
  final String title;
  final String? subtitle;
  final String? trailingValue;
  final Widget? trailing;
  final Color? badgeColor;
  final Color? titleColor;
  final bool selected;
  final bool pane;
  final bool showChevron;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final dark = theme.brightness == Brightness.dark;
    final effectiveBadge = badgeColor ?? scheme.primary;

    Widget? resolvedTrailing = trailing;
    if (resolvedTrailing == null && !pane && (showChevron || trailingValue != null)) {
      resolvedTrailing = Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (trailingValue != null) ...[
            Text(
              trailingValue!,
              style: theme.textTheme.bodyMedium?.copyWith(
                fontSize: 14.5,
                fontWeight: FontWeight.w600,
                color: scheme.onSurface,
              ),
            ),
            if (showChevron) const SizedBox(width: 4),
          ],
          if (showChevron)
            Icon(
              Symbols.chevron_right_rounded,
              size: 20,
              color: scheme.onSurfaceVariant.withValues(alpha: 0.6),
            ),
        ],
      );
    }

    final tile = ListTile(
      key: tileKey,
      selected: selected,
      selectedColor: scheme.onSurface,
      selectedTileColor: scheme.primary.withValues(alpha: dark ? 0.16 : 0.10),
      shape: pane ? const StadiumBorder() : null,
      contentPadding: EdgeInsets.symmetric(
        horizontal: pane ? 12 : 20,
        vertical: pane ? 2 : 6,
      ),
      horizontalTitleGap: 14,
      minVerticalPadding: pane ? 6 : 8,
      leading: SettingsIconBadge(
        icon: icon,
        color: effectiveBadge,
        filled: selected,
        size: pane ? 36 : 40,
      ),
      title: Text(
        title,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: theme.textTheme.titleMedium?.copyWith(
          fontSize: pane ? 14.5 : 15.5,
          fontWeight: FontWeight.w600,
          letterSpacing: -0.15,
          color: titleColor ?? scheme.onSurface,
        ),
      ),
      subtitle: subtitle == null
          ? null
          : Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Text(
                subtitle!,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodySmall?.copyWith(
                  fontSize: pane ? 12.5 : 13.5,
                  color: scheme.onSurfaceVariant,
                  height: 1.3,
                ),
              ),
            ),
      trailing: resolvedTrailing,
      onTap: onTap,
    );

    if (!pane) return tile;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 2),
      child: tile,
    );
  }
}

/// Clean Settings toggle row matching [SettingsRow] with a rounded-square icon badge.
class SettingsSwitchRow extends StatelessWidget {
  const SettingsSwitchRow({
    super.key,
    this.tileKey,
    required this.icon,
    required this.title,
    this.subtitle,
    this.subtitleKey,
    this.badgeColor,
    required this.value,
    required this.onChanged,
  });

  final Key? tileKey;
  final IconData icon;
  final String title;
  final String? subtitle;
  final Key? subtitleKey;
  final Color? badgeColor;
  final bool value;
  final ValueChanged<bool>? onChanged;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return SwitchListTile.adaptive(
      key: tileKey,
      contentPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 6),
      secondary: SettingsIconBadge(
        icon: icon,
        color: badgeColor ?? scheme.primary,
      ),
      title: Text(
        title,
        style: theme.textTheme.titleMedium?.copyWith(
          fontSize: 15.5,
          fontWeight: FontWeight.w600,
          letterSpacing: -0.15,
          color: scheme.onSurface,
        ),
      ),
      subtitle: subtitle == null
          ? null
          : Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Text(
                subtitle!,
                key: subtitleKey,
                style: theme.textTheme.bodySmall?.copyWith(
                  fontSize: 13.5,
                  color: scheme.onSurfaceVariant,
                  height: 1.3,
                ),
              ),
            ),
      value: value,
      onChanged: onChanged,
    );
  }
}

/// Top Liso ID identity row shared by Settings and Account screens.
class SettingsIdentityRow extends StatelessWidget {
  const SettingsIdentityRow({
    super.key,
    required this.lisoId,
    required this.subtitle,
  });

  final String lisoId;
  final String subtitle;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return ListTile(
      contentPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 6),
      horizontalTitleGap: 14,
      leading: const LisoLogo(size: 40),
      title: SelectableText(
        lisoId,
        style: theme.textTheme.titleMedium?.copyWith(
          fontSize: 15.5,
          fontWeight: FontWeight.w600,
          letterSpacing: -0.15,
          color: scheme.onSurface,
        ),
      ),
      subtitle: Padding(
        padding: const EdgeInsets.only(top: 2),
        child: Text(
          subtitle,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: theme.textTheme.bodySmall?.copyWith(
            fontSize: 13.5,
            color: scheme.onSurfaceVariant,
          ),
        ),
      ),
      trailing: CopyButton(value: lisoId, sensitive: false),
    );
  }
}
