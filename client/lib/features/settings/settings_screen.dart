// SPDX-License-Identifier: AGPL-3.0-only
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../app/config.dart' show appVersionLabel;
import '../../core/prefs.dart';
import '../../l10n/l10n.dart';
import '../../state/providers.dart';
import '../../ui/adaptive_sheet.dart';
import '../../ui/humane_time.dart' show formatCount;
import '../../ui/snack.dart';
import '../../ui/theme.dart';
import '../../ui/widgets.dart';
import '../cloud/billing.dart';
import '../cloud/cloud_plan.dart' show cloudPlanProvider;
import '../cloud/upsell.dart' show planShortLabel;
import '../film/film_entry.dart';
import '../film/film_service.dart';
import '../shell/adaptive_shell.dart';
import 'diagnostics_screen.dart'
    show buildSupportEmailUri, supportEmail, supportWebsiteUrl;
import 'settings_tiles.dart';
import '../../ui/insets.dart';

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
          toolbarHeight: 64,
          leadingWidth: 68,
          titleSpacing: 4,
          leading: Center(
            child: Padding(
              padding: const EdgeInsets.only(left: 16),
              child: SettingsCircleBackButton(
                key: const Key('settings.back'),
                tooltip: MaterialLocalizations.of(context).backButtonTooltip,
                onPressed: () => leaveSettings(context),
              ),
            ),
          ),
          title: Text(
            t('settings'),
            style: Theme.of(context).textTheme.headlineSmall?.copyWith(
              fontSize: 24,
              fontWeight: FontWeight.w700,
              letterSpacing: -0.4,
            ),
          ),
        ),
        body: const PageBody(child: SettingsList()),
      ),
    );
  }
}

/// Settings on wide screens: the category list next to the selected settings screen, so with
/// the sidebar the layout has three columns.
class SettingsShell extends StatelessWidget {
  const SettingsShell({super.key, required this.location, required this.child});

  final String location;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (!isWide(context)) return child;
    final segments = Uri.parse(location).pathSegments;
    final selected = segments.length > 1 ? segments[1] : null;
    return MasterPaneRow(
      title: t('settings'),
      list: SettingsList(selected: selected),
      child: child,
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

/// The list column + detail column of Settings and Account on wide screens. Same background as
/// the sidebar and the other list panes, separated by dividers.
class MasterPaneRow extends StatelessWidget {
  const MasterPaneRow({
    super.key,
    required this.title,
    required this.list,
    required this.child,
  });

  final String title;
  final Widget list;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width >= 1400 ? 360.0 : 320.0;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SizedBox(
          width: width,
          child: Scaffold(
            appBar: AppBar(
              title: Text(title),
              automaticallyImplyLeading: false,
              actions: const [ShellActions()],
            ),
            body: list,
          ),
        ),
        const VerticalDivider(width: 1),
        Expanded(child: child),
      ],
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
    final serverMode = ref.watch(serverModeProvider);
    final ui = ref.watch(uiSettingsProvider);
    final packs = ref.watch(packsProvider);
    final filmAvailable = ref.watch(filmConfigProvider).available;
    final showCloud = cloudBillingVisible(
      ref.watch(appConfigProvider),
      serverMode,
      liso,
    );

    final activeTheme = pickTheme(
      packs,
      themeId: ui.themeId,
      brightness: Theme.of(context).brightness,
    );
    final brightnessLabel = switch (ui.brightness) {
      'light' => t('light'),
      'dark' => t('dark'),
      _ => t('system'),
    };
    final appearanceSubtitle = activeTheme != null
        ? '${activeTheme.title} · $brightnessLabel'
        : brightnessLabel;

    final passkeyCount = liso.passkeys.length;
    final securitySubtitle = passkeyCount > 0
        ? t(
            'settings_security_passkeys_desc',
            args: {'count': formatCount(passkeyCount)},
          )
        : t('settings_security_desc');

    Widget row(
      IconData icon,
      String titleKey,
      String route, {
      String? subtitle,
      String? trailingValue,
      Color? badgeColor,
      Key? k,
    }) => SettingsRow(
      tileKey: k,
      icon: icon,
      title: t(titleKey),
      subtitle: pane ? null : subtitle,
      trailingValue: trailingValue,
      badgeColor: badgeColor,
      selected: selected == route,
      pane: pane,
      onTap: () => context.go('/settings/$route'),
    );

    return SingleChildScrollView(
      padding: EdgeInsets.only(
        top: pane ? 4 : 8,
        bottom: bottomInset(context, extra: 40),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (!pane)
            SettingsSection(
              topPadding: 8,
              children: [
                SettingsIdentityRow(
                  lisoId: liso.lisoId,
                  subtitle: serverMode == ServerMode.localOnly
                      ? '${t('liso_id')} · ${t('local_only')}'
                      : t('liso_id'),
                ),
                // Tablets and desktops show Liso Cloud in the Account page.
                if (showCloud && phone)
                  row(
                    Symbols.diamond_rounded,
                    'liso_cloud',
                    'cloud',
                    subtitle: t('settings_cloud_desc'),
                    trailingValue: planShortLabel(
                      ref.watch(cloudPlanProvider).value,
                      DateTime.now(),
                      billing: ref.watch(billingStatusProvider).value,
                    ),
                    badgeColor: SettingsAccent.amber(context),
                  ),
              ],
            ),
          SettingsSection(
            title: t('vault'),
            pane: pane,
            topPadding: pane ? 14 : 24,
            children: [
              row(
                Symbols.lock_rounded,
                'vaults',
                'vaults',
                subtitle: t('settings_vaults_desc'),
                k: const Key('settings.vaults'),
              ),
              row(
                Symbols.folder_rounded,
                'folders',
                'folders',
                subtitle: t('settings_folders_desc'),
              ),
              row(
                Symbols.send_rounded,
                'liso_send',
                'sends',
                subtitle: t('settings_sends_desc'),
                k: const Key('settings.sends'),
              ),
              row(
                Symbols.alternate_email_rounded,
                'email_aliases',
                'aliases',
                subtitle: t('settings_aliases_desc'),
                k: const Key('settings.aliases'),
              ),
              row(
                Symbols.account_balance_wallet_rounded,
                'web3_watch_only',
                'web3',
                subtitle: t('settings_web3_desc'),
                k: const Key('settings.web3'),
              ),
              row(
                Symbols.dashboard_customize_rounded,
                'templates',
                'templates',
                subtitle: t('settings_templates_desc'),
              ),
              row(
                Symbols.delete_rounded,
                'trash',
                'trash',
                subtitle: t('settings_trash_desc'),
                badgeColor: SettingsAccent.slate(context),
                k: const Key('settings.trash'),
              ),
            ],
          ),
          SettingsSection(
            title: t('settings'),
            pane: pane,
            children: [
              row(
                Symbols.palette_rounded,
                'appearance',
                'appearance',
                subtitle: appearanceSubtitle,
                badgeColor: SettingsAccent.violet(context),
              ),
              row(
                Symbols.shield_rounded,
                'security',
                'security',
                subtitle: securitySubtitle,
                badgeColor: SettingsAccent.emerald(context),
              ),
              row(
                Symbols.autofps_select_rounded,
                'autofill',
                'autofill',
                subtitle: t('settings_autofill_desc'),
                badgeColor: SettingsAccent.blue(context),
                k: const Key('settings.autofill'),
              ),
              row(
                Symbols.devices_rounded,
                'devices',
                'devices',
                subtitle: serverMode == ServerMode.localOnly
                    ? t('local_only')
                    : t('settings_devices_desc'),
              ),
              if (phone)
                row(
                  Symbols.person_rounded,
                  'account',
                  'account',
                  subtitle: t('settings_account_desc'),
                ),
            ],
          ),
          SettingsSection(
            title: t('tools'),
            pane: pane,
            children: [
              // Tablets and desktops have these in the sidebar; phones reach them from here.
              if (phone) ...[
                row(
                  Symbols.password_rounded,
                  'password_generator',
                  'generator',
                  subtitle: t('settings_generator_desc'),
                  k: const Key('settings.generator'),
                ),
                row(
                  Symbols.ecg_heart_rounded,
                  'password_health',
                  'health',
                  subtitle: t('settings_health_desc'),
                  badgeColor: SettingsAccent.emerald(context),
                  k: const Key('settings.health'),
                ),
                row(
                  Symbols.enhanced_encryption_rounded,
                  'encryption_tool',
                  'cipher',
                  subtitle: t('settings_cipher_desc'),
                ),
              ],
              row(
                Symbols.file_download_rounded,
                'import_items',
                'import',
                subtitle: t('settings_import_desc'),
              ),
              row(
                Symbols.file_upload_rounded,
                'export_vault',
                'export',
                subtitle: t('settings_export_desc'),
              ),
              row(
                Symbols.history_rounded,
                'migrate_from_v1',
                'migration',
                subtitle: t('settings_migration_desc'),
              ),
              row(
                Symbols.extension_rounded,
                'pack_directory',
                'packs',
                subtitle: t('settings_packs_desc'),
              ),
              row(
                Symbols.troubleshoot_rounded,
                'diagnostics',
                'diagnostics',
                subtitle: t('settings_diagnostics_desc'),
                badgeColor: SettingsAccent.slate(context),
                k: const Key('settings.diagnostics'),
              ),
              SettingsRow(
                tileKey: const Key('settings.support'),
                icon: Symbols.support_agent_rounded,
                title: t('contact_support'),
                subtitle: pane ? null : t('settings_support_desc'),
                badgeColor: SettingsAccent.blue(context),
                pane: pane,
                onTap: () => _showSupportSheet(context, ref),
              ),
              if (filmAvailable) FilmSettingsRow(pane: pane),
              YouTubeSettingsRow(pane: pane),
            ],
          ),
          if (!pane) ...[
            const SizedBox(height: 16),
            const SettingsRowDivider(indent: 20, endIndent: 20),
            const SizedBox(height: 8),
            SettingsRow(
              icon: Symbols.lock_clock_rounded,
              title: t('lock_vault'),
              subtitle: t('settings_lock_desc'),
              badgeColor: SettingsAccent.rose(context),
              titleColor: scheme.onSurface,
              showChevron: false,
              onTap: liso.lock,
            ),
            const SizedBox(height: 24),
            Center(
              child: Text(
                t('version_n', args: {'v': appVersionLabel}),
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  color: scheme.onSurfaceVariant.withValues(alpha: 0.75),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// Opens a compact sheet with Liso's zero-telemetry support options: direct email, redacted
/// diagnostics report, and help website.
Future<void> _showSupportSheet(BuildContext context, WidgetRef ref) {
  return showAdaptiveSheet<void>(
    context,
    title: t('contact_support'),
    builder: (sheetCtx) => ListView(
      shrinkWrap: true,
      padding: const EdgeInsets.fromLTRB(12, 0, 12, 16),
      children: [
        ListTile(
          key: const Key('support.email'),
          leading: const Icon(Symbols.mail_rounded),
          title: Text(t('email_support')),
          subtitle: const Text(supportEmail),
          onTap: () async {
            Navigator.of(sheetCtx).pop();
            final uri = buildSupportEmailUri(
              bodyPrompt: t('support_email_prompt'),
            );
            var opened = false;
            try {
              opened = await launchUrl(
                uri,
                mode: LaunchMode.externalApplication,
              );
            } on Object {
              opened = false;
            }
            if (!opened && context.mounted) {
              await ref
                  .read(clipboardProvider)
                  .copy(supportEmail, sensitive: false);
              if (context.mounted) {
                showSnack(
                  context,
                  t(
                    'support_email_address_copied',
                    args: {'email': supportEmail},
                  ),
                );
              }
            }
          },
        ),
        ListTile(
          key: const Key('support.diagnostics'),
          leading: const Icon(Symbols.troubleshoot_rounded),
          title: Text(t('diagnostics')),
          subtitle: Text(t('support_send_diagnostics_desc')),
          onTap: () {
            Navigator.of(sheetCtx).pop();
            context.go('/settings/diagnostics');
          },
        ),
        ListTile(
          key: const Key('support.website'),
          leading: const Icon(Symbols.language_rounded),
          title: Text(t('support_website')),
          subtitle: Text(supportWebsiteUrl.host),
          onTap: () async {
            Navigator.of(sheetCtx).pop();
            await launchUrl(
              supportWebsiteUrl,
              mode: LaunchMode.externalApplication,
            );
          },
        ),
      ],
    ),
  );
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
                  t('version_n', args: {'v': appVersionLabel}),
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
