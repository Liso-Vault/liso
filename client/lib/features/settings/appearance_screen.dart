// SPDX-License-Identifier: AGPL-3.0-only
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:material_symbols_icons/symbols.dart';

import '../../l10n/l10n.dart';
import '../../state/providers.dart';
import '../../ui/segmented.dart';
import '../../ui/theme.dart';
import '../../ui/widgets.dart';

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
    return Scaffold(
      appBar: AppBar(title: Text(t('appearance'))),
      body: PageBody(
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            Segmented<String>(
              segments: {
                'system': t('system'),
                'light': t('light'),
                'dark': t('dark'),
              },
              value: ui.brightness,
              onChanged: n.setBrightness,
            ),
            SectionTitle(t('theme')),
            for (final th in themes)
              ListTile(
                leading: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    for (final token in ['background', 'primary', 'secondary'])
                      if (th.argb(token) != null)
                        Container(
                          width: 18,
                          height: 18,
                          margin: const EdgeInsets.only(right: 4),
                          decoration: BoxDecoration(
                            color: Color(th.argb(token)!),
                            shape: BoxShape.circle,
                            border: Border.all(
                              color: Theme.of(context).colorScheme.outline,
                            ),
                          ),
                        ),
                  ],
                ),
                title: Text(th.title),
                subtitle: Text(th.dark ? t('dark') : t('light')),
                trailing: current == th.id
                    ? const Icon(Symbols.check_rounded)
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
      ),
    );
  }
}
