// SPDX-License-Identifier: AGPL-3.0-only
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:material_symbols_icons/symbols.dart';

import '../../l10n/l10n.dart';
import '../../ui/snack.dart';
import '../../ui/widgets.dart';
import 'desktop_bridge.dart';
import 'quick_panel_controller.dart';
import 'shortcut_recorder.dart';

/// Settings → Security → Desktop (desktop builds only): menu bar / tray, open at login, the
/// quick panel shortcut and the password copy check.
class TraySettingsSection extends ConsumerWidget {
  const TraySettingsSection({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final bridge = ref.watch(desktopBridgeProvider);
    if (!bridge.isSupported) return const SizedBox.shrink();
    final s = ref.watch(quickPanelProvider);
    final ctl = ref.read(quickPanelProvider.notifier);
    final platform = defaultTargetPlatform;
    final mac = platform == TargetPlatform.macOS;
    final linux = platform == TargetPlatform.linux;
    final small = Theme.of(context).textTheme.bodySmall;
    final shortcutText = s.shortcut.isEmpty
        ? t('none')
        : formatAccelerator(s.shortcut, mac: mac);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SectionTitle(t('desktop')),
        SwitchListTile(
          key: const Key('tray.keep'),
          secondary: const Icon(Symbols.menu_open_rounded),
          title: Text(mac ? t('keep_in_menu_bar') : t('keep_in_tray')),
          subtitle: Text(
            linux && s.keepInTray && s.trayHost == TrayHost.missing
                ? t('tray_missing_linux')
                : t('keep_in_tray_desc'),
            key: const Key('tray.keep_desc'),
          ),
          value: s.keepInTray,
          onChanged: ctl.setKeepInTray,
        ),
        if (bridge.launchAtLoginSupported)
          SwitchListTile(
            key: const Key('tray.login'),
            secondary: const Icon(Symbols.login_rounded),
            title: Text(t('open_at_login')),
            subtitle: Text(t('open_at_login_desc')),
            value: s.openAtLogin,
            onChanged: (v) async {
              final ok = await ctl.setOpenAtLogin(v);
              if (!ok && context.mounted) {
                showSnack(
                  context,
                  t('open_at_login_failed'),
                  kind: SnackKind.error,
                );
              }
            },
          ),
        ListTile(
          key: const Key('tray.shortcut'),
          leading: const Icon(Symbols.keyboard_rounded),
          title: Text(t('quick_panel_shortcut')),
          subtitle: Text(
            [
              t('quick_panel_shortcut_desc'),
              if (bridge.shortcutsLimited) t('quick_panel_shortcut_wayland'),
            ].join('\n'),
          ),
          trailing: Text(
            shortcutText,
            key: const Key('tray.shortcut_value'),
            style: Theme.of(context).textTheme.titleSmall,
          ),
          // One recorder at a time: a double click would open two and race suspend/resume.
          onTap: () => runOnce('tray.shortcut', () async {
            await ctl.suspendShortcut();
            if (!context.mounted) {
              await ctl.resumeShortcut();
              return;
            }
            final next = await recordShortcut(
              context,
              current: s.shortcut,
              mac: mac,
            );
            if (next == null) {
              await ctl.resumeShortcut();
              return;
            }
            final r = await ctl.setShortcut(next);
            if (!context.mounted) return;
            if (r == ShortcutResult.unavailable ||
                r == ShortcutResult.invalid) {
              showSnack(
                context,
                t('quick_panel_shortcut_taken'),
                kind: SnackKind.error,
              );
            }
          }),
        ),
        SwitchListTile(
          key: const Key('tray.password_auth'),
          secondary: const Icon(Symbols.fingerprint_rounded),
          title: Text(switch (platform) {
            TargetPlatform.macOS => t('quick_panel_require_touch_id'),
            TargetPlatform.windows => t('quick_panel_require_windows_hello'),
            _ => t('quick_panel_require_auth'),
          }),
          subtitle: Text(t('quick_panel_password_auth_desc')),
          value: s.passwordAuth,
          onChanged: ctl.setPasswordAuth,
        ),
        if (linux)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
            child: Text(t('quick_panel_linux_capture'), style: small),
          ),
      ],
    );
  }
}
