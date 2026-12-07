// SPDX-License-Identifier: AGPL-3.0-only
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:material_symbols_icons/symbols.dart';

import '../../l10n/l10n.dart';
import '../../state/providers.dart';
import '../../ui/segmented.dart';
import '../../ui/theme.dart';
import '../../ui/widgets.dart';
import 'settings_tiles.dart';
import '../../ui/insets.dart';

/// Themes from `packs/themes-collection` and the light/dark preference.
class AppearanceScreen extends ConsumerWidget {
  const AppearanceScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final ui = ref.watch(uiSettingsProvider);
    final n = ref.read(uiSettingsProvider.notifier);
    final packs = ref.watch(packsProvider);
    final themes = packs.themes;
    // The theme in use (no saved choice means the pack default), so the check mark is never
    // missing.
    final current = pickTheme(
      packs,
      themeId: ui.themeId,
      brightness: Theme.of(context).brightness,
    )?.id;
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: SettingsAppBar(title: t('appearance')),
      body: PageBody(
        child: ListView(
          padding: EdgeInsets.only(bottom: bottomInset(context, extra: 40)),
          children: [
            SettingsSectionHeader(t('appearance'), topPadding: 12),
            SettingsBlock(
              child: Segmented<String>(
                segments: {
                  'system': t('system'),
                  'light': t('light'),
                  'dark': t('dark'),
                },
                value: ui.brightness,
                onChanged: n.setBrightness,
              ),
            ),
            SettingsSection(
              title: t('icons'),
              children: [
                SettingsSwitchRow(
                  tileKey: const Key('appearance.website_icons'),
                  icon: Symbols.language_rounded,
                  title: t('show_website_icons'),
                  subtitle: t('show_website_icons_desc'),
                  value: ui.showWebsiteIcons,
                  onChanged: n.setShowWebsiteIcons,
                ),
              ],
            ),
            SettingsSection(
              title: t('theme'),
              children: [
                for (final th in themes)
                  SettingsRow(
                    icon: Symbols.palette_rounded,
                    leading: SizedBox(
                      width: 40,
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          for (final token in [
                            'background',
                            'primary',
                            'secondary',
                          ])
                            if (th.argb(token) != null)
                              Align(
                                widthFactor: 0.62,
                                child: Container(
                                  width: 20,
                                  height: 20,
                                  decoration: BoxDecoration(
                                    color: Color(th.argb(token)!),
                                    shape: BoxShape.circle,
                                    border: Border.all(
                                      color: scheme.outlineVariant,
                                      width: 1.5,
                                    ),
                                  ),
                                ),
                              ),
                        ],
                      ),
                    ),
                    title: th.title,
                    subtitle: th.dark ? t('dark') : t('light'),
                    showChevron: false,
                    trailing: current == th.id
                        ? Icon(Symbols.check_rounded, color: scheme.primary)
                        : null,
                    onTap: () {
                      n.setTheme(th.id);
                      if (ui.brightness != 'system') {
                        n.setBrightness(th.dark ? 'dark' : 'light');
                      }
                    },
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
