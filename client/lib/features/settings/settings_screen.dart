// SPDX-License-Identifier: AGPL-3.0-only
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:material_symbols_icons/symbols.dart';

import '../../core/prefs.dart';
import '../../l10n/l10n.dart';
import '../../state/providers.dart';
import '../../ui/adaptive_sheet.dart';
import '../../ui/widgets.dart';
import '../cloud/billing.dart';
import '../shell/adaptive_shell.dart';

const _version = '2.0.0 (71)';

/// `/settings`: the category list on phones. On wide screens the list sits in
/// [SettingsShell]'s side pane, so this route shows an overview in the detail pane instead.
class SettingsScreen extends ConsumerWidget {
  const SettingsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final liso = ref.watch(lisoOrNullProvider);
    if (liso == null || !liso.isUnlocked) return const Scaffold();
    if (isWide(context)) return const _SettingsOverview();
    if (!isPhoneLayout(context)) {
      return Scaffold(
        appBar: AppBar(
          title: Text(t('settings')),
          actions: const [ShellActions()],
        ),
        body: const PageBody(child: SettingsList()),
      );
    }
    // Phones open Settings from a tab's gear: back returns to that tab.
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) leaveSettings(context);
      },
      child: Scaffold(
        appBar: AppBar(
          title: Text(t('settings')),
          leading: BackButton(
            key: const Key('settings.back'),
            onPressed: () => leaveSettings(context),
          ),
        ),
        body: const PageBody(child: SettingsList()),
      ),
    );
  }
}

/// Settings on wide screens: the category list next to the selected settings screen, so with
/// the navigation rail the layout has three columns.
class SettingsShell extends StatelessWidget {
  const SettingsShell({super.key, required this.location, required this.child});

  final String location;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (!isWide(context)) return child;
    final segments = Uri.parse(location).pathSegments;
    final selected = segments.length > 1 ? segments[1] : null;
    final scheme = Theme.of(context).colorScheme;
    final width = MediaQuery.sizeOf(context).width >= 1400 ? 360.0 : 320.0;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SizedBox(
          width: width,
          child: Scaffold(
            backgroundColor: scheme.surfaceContainerLow,
            appBar: AppBar(
              title: Text(t('settings')),
              backgroundColor: scheme.surfaceContainerLow,
              automaticallyImplyLeading: false,
              actions: const [ShellActions()],
            ),
            body: SettingsList(selected: selected),
          ),
        ),
        Expanded(child: child),
      ],
    );
  }
}

/// Settings screens opened from the list. On wide screens each one gets its own one-page
/// navigator, so its app bar shows no back arrow to the overview behind it; screens opened from
/// inside it (a vault, a template) still get one.
class SettingsPane extends StatelessWidget {
  const SettingsPane({super.key, required this.name, required this.child});

  final String name;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (!isWide(context)) return child;
    return Navigator(
      pages: [MaterialPage<void>(key: ValueKey(name), child: child)],
      onDidRemovePage: (_) {},
    );
  }
}

class SettingsList extends ConsumerWidget {
  const SettingsList({super.key, this.selected});

  /// The open settings route (`vaults`, `appearance`, ...) when shown as a side pane.
  final String? selected;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final liso = ref.watch(lisoOrNullProvider);
    if (liso == null || !liso.isUnlocked) return const SizedBox.shrink();
    final pane = selected != null || isWide(context);
    final phone = isPhoneLayout(context);
    final scheme = Theme.of(context).colorScheme;
    final showCloud = cloudBillingVisible(
      ref.watch(appConfigProvider),
      ref.watch(prefsProvider).serverMode,
      liso,
    );
    Widget tile(
      IconData icon,
      String key,
      String route, {
      String? subtitle,
      Key? k,
    }) {
      final isSelected = selected == route;
      final item = ListTile(
        key: k,
        selected: isSelected,
        selectedColor: scheme.onSecondaryContainer,
        selectedTileColor: scheme.secondaryContainer,
        shape: pane ? const StadiumBorder() : null,
        leading: Icon(icon, fill: isSelected ? 1 : 0),
        title: Text(t(key)),
        subtitle: subtitle == null ? null : Text(subtitle),
        trailing: pane ? null : const Icon(Symbols.chevron_right_rounded),
        onTap: () => context.go('/settings/$route'),
      );
      return pane
          ? Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 1),
              child: item,
            )
          : item;
    }

    return ListView(
      padding: const EdgeInsets.only(bottom: 32),
      children: [
        if (!pane)
          ListTile(
            leading: const LisoLogo(size: 40),
            title: Text(t('liso_id')),
            subtitle: SelectableText(liso.lisoId),
            trailing: CopyButton(value: liso.lisoId, sensitive: false),
          ),
        // Tablets and desktops show Liso Cloud in the Account page.
        if (showCloud && phone)
          tile(Symbols.cloud_rounded, 'liso_cloud', 'cloud'),
        SectionTitle(t('vault')),
        tile(
          Symbols.lock_rounded,
          'vaults',
          'vaults',
          k: const Key('settings.vaults'),
        ),
        tile(Symbols.folder_rounded, 'folders', 'folders'),
        tile(Symbols.dashboard_customize_rounded, 'templates', 'templates'),
        tile(
          Symbols.delete_rounded,
          'trash',
          'trash',
          k: const Key('settings.trash'),
        ),
        SectionTitle(t('tools')),
        // Tablets and desktops have these in the sidebar; phones reach them from here.
        if (phone) ...[
          tile(
            Symbols.password_rounded,
            'password_generator',
            'generator',
            k: const Key('settings.generator'),
          ),
          tile(
            Symbols.ecg_heart_rounded,
            'password_health',
            'health',
            k: const Key('settings.health'),
          ),
          tile(
            Symbols.enhanced_encryption_rounded,
            'encryption_tool',
            'cipher',
          ),
        ],
        tile(Symbols.file_download_rounded, 'import_items', 'import'),
        tile(Symbols.file_upload_rounded, 'export_vault', 'export'),
        tile(Symbols.history_rounded, 'migrate_from_v1', 'migration'),
        tile(Symbols.extension_rounded, 'pack_directory', 'packs'),
        SectionTitle(t('settings')),
        tile(Symbols.palette_rounded, 'appearance', 'appearance'),
        tile(Symbols.security_rounded, 'security', 'security'),
        tile(
          Symbols.devices_rounded,
          'devices',
          'devices',
          subtitle: ref.watch(prefsProvider).serverMode == ServerMode.localOnly
              ? t('local_only')
              : null,
        ),
        if (phone) tile(Symbols.person_rounded, 'account', 'account'),
        if (!pane) ...[
          ListTile(
            leading: const Icon(Symbols.lock_clock_rounded),
            title: Text(t('lock_vault')),
            onTap: liso.lock,
          ),
          const SizedBox(height: 16),
          Center(
            child: Text(
              t('version_n', args: {'v': _version}),
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ),
        ],
      ],
    );
  }
}

/// The detail pane at `/settings` on wide screens: Liso ID, version and the lock action.
class _SettingsOverview extends ConsumerWidget {
  const _SettingsOverview();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final liso = ref.watch(lisoOrNullProvider);
    if (liso == null) return const Scaffold();
    final text = Theme.of(context).textTheme;
    return Scaffold(
      body: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(32),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const LisoLogo(size: 88),
                const SizedBox(height: 16),
                Text(t('app_name'), style: text.headlineSmall),
                const SizedBox(height: 4),
                Text(
                  t('version_n', args: {'v': _version}),
                  style: text.bodySmall,
                ),
                const SizedBox(height: 24),
                Card(
                  child: ListTile(
                    title: Text(t('liso_id')),
                    subtitle: SelectableText(liso.lisoId),
                    trailing: CopyButton(value: liso.lisoId, sensitive: false),
                  ),
                ),
                const SizedBox(height: 16),
                OutlinedButton.icon(
                  onPressed: liso.lock,
                  icon: const Icon(Symbols.lock_clock_rounded),
                  label: Text(t('lock_vault')),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
