// SPDX-License-Identifier: AGPL-3.0-only
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:material_symbols_icons/symbols.dart';

import '../../app/config.dart' show appVersionLabel;
import '../../core/prefs.dart';
import '../../l10n/l10n.dart';
import '../../state/providers.dart';
import '../../ui/adaptive_sheet.dart';
import '../../ui/humane_time.dart' show formatCount;
import '../../ui/theme.dart';
import '../../ui/widgets.dart';
import '../cloud/billing.dart';
import '../cloud/cloud_plan.dart' show cloudPlanProvider;
import '../cloud/upsell.dart' show planShortLabel;
import '../film/film_entry.dart';
import '../film/film_service.dart';
import '../shell/adaptive_shell.dart';
import '../support/support.dart';
import 'settings_tiles.dart';
import '../../ui/insets.dart';
import '../../core/crypto_features.dart';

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

const Set<String> _advancedRoutes = {
  'sends',
  'aliases',
  'web3',
  'templates',
  'cipher',
  'packs',
  'migration',
  'diagnostics',
};

class _SettingsEntry {
  const _SettingsEntry({
    required this.section,
    required this.title,
    required this.subtitle,
    required this.keywords,
    required this.buildRow,
    this.advanced = false,
  });

  final String section;
  final String title;
  final String subtitle;
  final String keywords;
  final Widget Function() buildRow;
  final bool advanced;

  bool matches(List<String> tokens) {
    final haystack = '$title $subtitle $section $keywords'.toLowerCase();
    return tokens.every(haystack.contains);
  }
}

class SettingsList extends ConsumerStatefulWidget {
  const SettingsList({super.key, this.selected});

  /// The open settings route (`vaults`, `appearance`, ...) when shown as a side pane.
  final String? selected;

  @override
  ConsumerState<SettingsList> createState() => _SettingsListState();
}

class _SettingsListState extends ConsumerState<SettingsList> {
  final _search = TextEditingController();
  String _query = '';
  bool _advancedExpanded = false;

  @override
  void initState() {
    super.initState();
    if (_advancedRoutes.contains(widget.selected)) {
      _advancedExpanded = true;
    }
  }

  @override
  void didUpdateWidget(covariant SettingsList oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.selected != oldWidget.selected &&
        _advancedRoutes.contains(widget.selected) &&
        !_advancedExpanded) {
      _advancedExpanded = true;
    }
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final liso = ref.watch(lisoOrNullProvider);
    if (liso == null || !liso.isUnlocked) return const SizedBox.shrink();
    final pane = widget.selected != null || isWide(context);
    final phone = isPhoneLayout(context);
    final scheme = Theme.of(context).colorScheme;
    final serverMode = ref.watch(serverModeProvider);
    final ui = ref.watch(uiSettingsProvider);
    final packs = ref.watch(packsProvider);
    final filmConfig = ref.watch(filmConfigProvider);
    final filmAvailable = filmConfig.available;
    final hasYoutube = filmConfig.youtubeChannel != null;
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
      selected: widget.selected == route,
      pane: pane,
      onTap: () => context.go('/settings/$route'),
    );

    final settingsLabel = t('settings');
    final vaultLabel = t('vault');
    final toolsLabel = t('tools');
    final advancedLabel = t('settings_advanced');
    final supportLabel = t('settings_support_section');

    final settingsEntries = <_SettingsEntry>[
      _SettingsEntry(
        section: settingsLabel,
        title: t('appearance'),
        subtitle: appearanceSubtitle,
        keywords: 'theme dark light system color colors display language',
        buildRow: () => row(
          Symbols.palette_rounded,
          'appearance',
          'appearance',
          subtitle: appearanceSubtitle,
          badgeColor: SettingsAccent.violet(context),
        ),
      ),
      _SettingsEntry(
        section: settingsLabel,
        title: t('security'),
        subtitle: securitySubtitle,
        keywords: 'auto-lock autolock biometrics faceid touchid fingerprint pin passkeys master password recovery phrase desktop tray quick panel agent approvals lock',
        buildRow: () => row(
          Symbols.shield_rounded,
          'security',
          'security',
          subtitle: securitySubtitle,
          badgeColor: SettingsAccent.emerald(context),
        ),
      ),
      _SettingsEntry(
        section: settingsLabel,
        title: t('autofill'),
        subtitle: t('settings_autofill_desc'),
        keywords: 'passwords passkeys browser keyboard fill',
        buildRow: () => row(
          Symbols.autofps_select_rounded,
          'autofill',
          'autofill',
          subtitle: t('settings_autofill_desc'),
          badgeColor: SettingsAccent.blue(context),
          k: const Key('settings.autofill'),
        ),
      ),
      _SettingsEntry(
        section: settingsLabel,
        title: t('devices'),
        subtitle: serverMode == ServerMode.localOnly
            ? t('local_only')
            : t('settings_devices_desc'),
        keywords: 'sync server self-host cloud local-only sessions pairing',
        buildRow: () => row(
          Symbols.devices_rounded,
          'devices',
          'devices',
          subtitle: serverMode == ServerMode.localOnly
              ? t('local_only')
              : t('settings_devices_desc'),
        ),
      ),
      if (phone)
        _SettingsEntry(
          section: settingsLabel,
          title: t('account'),
          subtitle: t('settings_account_desc'),
          keywords: 'profile emergency access family sign out delete account recovery phrase',
          buildRow: () => row(
            Symbols.person_rounded,
            'account',
            'account',
            subtitle: t('settings_account_desc'),
          ),
        ),
    ];

    final vaultEntries = <_SettingsEntry>[
      _SettingsEntry(
        section: vaultLabel,
        title: t('vaults'),
        subtitle: t('settings_vaults_desc'),
        keywords: 'sharing members invite shared vault',
        buildRow: () => row(
          Symbols.lock_rounded,
          'vaults',
          'vaults',
          subtitle: t('settings_vaults_desc'),
          k: const Key('settings.vaults'),
        ),
      ),
      _SettingsEntry(
        section: vaultLabel,
        title: t('folders'),
        subtitle: t('settings_folders_desc'),
        keywords: 'organize categories tree',
        buildRow: () => row(
          Symbols.folder_rounded,
          'folders',
          'folders',
          subtitle: t('settings_folders_desc'),
        ),
      ),
      _SettingsEntry(
        section: vaultLabel,
        title: t('trash'),
        subtitle: t('settings_trash_desc'),
        keywords: 'deleted restore bin recover',
        buildRow: () => row(
          Symbols.delete_rounded,
          'trash',
          'trash',
          subtitle: t('settings_trash_desc'),
          badgeColor: SettingsAccent.slate(context),
          k: const Key('settings.trash'),
        ),
      ),
    ];

    final toolsEntries = <_SettingsEntry>[
      _SettingsEntry(
        section: toolsLabel,
        title: t('vault_organizer'),
        subtitle: t('organizer_privacy'),
        keywords: 'ai organizer ollama assistant',
        buildRow: () =>
            row(Symbols.auto_awesome_rounded, 'vault_organizer', 'organizer'),
      ),
      // Tablets and desktops have these in the sidebar; phones reach them from here.
      if (phone) ...[
        _SettingsEntry(
          section: toolsLabel,
          title: t('password_generator'),
          subtitle: t('settings_generator_desc'),
          keywords: 'random passphrase generate strong password',
          buildRow: () => row(
            Symbols.password_rounded,
            'password_generator',
            'generator',
            subtitle: t('settings_generator_desc'),
            k: const Key('settings.generator'),
          ),
        ),
        _SettingsEntry(
          section: toolsLabel,
          title: t('password_health'),
          subtitle: t('settings_health_desc'),
          keywords: 'weak reused breach compromised audit 2fa',
          buildRow: () => row(
            Symbols.ecg_heart_rounded,
            'password_health',
            'health',
            subtitle: t('settings_health_desc'),
            badgeColor: SettingsAccent.emerald(context),
            k: const Key('settings.health'),
          ),
        ),
      ],
      _SettingsEntry(
        section: toolsLabel,
        title: t('import_items'),
        subtitle: t('settings_import_desc'),
        keywords: 'csv json zip 1password bitwarden keepass chrome firefox apple passwords',
        buildRow: () => row(
          Symbols.file_download_rounded,
          'import_items',
          'import',
          subtitle: t('settings_import_desc'),
        ),
      ),
      _SettingsEntry(
        section: toolsLabel,
        title: t('export_vault'),
        subtitle: t('settings_export_desc'),
        keywords: 'backup download csv json',
        buildRow: () => row(
          Symbols.file_upload_rounded,
          'export_vault',
          'export',
          subtitle: t('settings_export_desc'),
        ),
      ),
    ];

    final advancedEntries = <_SettingsEntry>[
      _SettingsEntry(
        section: advancedLabel,
        title: t('liso_send'),
        subtitle: t('settings_sends_desc'),
        keywords: 'share link ephemeral encrypted',
        advanced: true,
        buildRow: () => row(
          Symbols.send_rounded,
          'liso_send',
          'sends',
          subtitle: t('settings_sends_desc'),
          k: const Key('settings.sends'),
        ),
      ),
      _SettingsEntry(
        section: advancedLabel,
        title: t('email_aliases'),
        subtitle: t('settings_aliases_desc'),
        keywords: 'simplelogin addy fastmail masked email privacy',
        advanced: true,
        buildRow: () => row(
          Symbols.alternate_email_rounded,
          'email_aliases',
          'aliases',
          subtitle: t('settings_aliases_desc'),
          k: const Key('settings.aliases'),
        ),
      ),
      if (cryptoFeaturesAvailable)
        _SettingsEntry(
          section: advancedLabel,
          title: t('web3_watch_only'),
          subtitle: t('settings_web3_desc'),
          keywords: 'crypto wallet address ethereum bitcoin balance poisoning',
          advanced: true,
          buildRow: () => row(
            Symbols.account_balance_wallet_rounded,
            'web3_watch_only',
            'web3',
            subtitle: t('settings_web3_desc'),
            k: const Key('settings.web3'),
          ),
        ),
      _SettingsEntry(
        section: advancedLabel,
        title: t('templates'),
        subtitle: t('settings_templates_desc'),
        keywords: 'custom fields item layouts schema',
        advanced: true,
        buildRow: () => row(
          Symbols.dashboard_customize_rounded,
          'templates',
          'templates',
          subtitle: t('settings_templates_desc'),
        ),
      ),
      if (phone)
        _SettingsEntry(
          section: advancedLabel,
          title: t('encryption_tool'),
          subtitle: t('settings_cipher_desc'),
          keywords: 'cipher encrypt decrypt text files',
          advanced: true,
          buildRow: () => row(
            Symbols.enhanced_encryption_rounded,
            'encryption_tool',
            'cipher',
            subtitle: t('settings_cipher_desc'),
          ),
        ),
      _SettingsEntry(
        section: advancedLabel,
        title: t('pack_directory'),
        subtitle: t('settings_packs_desc'),
        keywords: 'plugins extensions themes templates icons',
        advanced: true,
        buildRow: () => row(
          Symbols.extension_rounded,
          'pack_directory',
          'packs',
          subtitle: t('settings_packs_desc'),
        ),
      ),
      _SettingsEntry(
        section: advancedLabel,
        title: t('migrate_from_v1'),
        subtitle: t('settings_migration_desc'),
        keywords: 'legacy hive v1 restore upgrade',
        advanced: true,
        buildRow: () => row(
          Symbols.history_rounded,
          'migrate_from_v1',
          'migration',
          subtitle: t('settings_migration_desc'),
        ),
      ),
      _SettingsEntry(
        section: advancedLabel,
        title: t('diagnostics'),
        subtitle: t('settings_diagnostics_desc'),
        keywords: 'logs status debug troubleshoot report',
        advanced: true,
        buildRow: () => row(
          Symbols.troubleshoot_rounded,
          'diagnostics',
          'diagnostics',
          subtitle: t('settings_diagnostics_desc'),
          badgeColor: SettingsAccent.slate(context),
          k: const Key('settings.diagnostics'),
        ),
      ),
    ];

    final supportEntries = <_SettingsEntry>[
      _SettingsEntry(
        section: supportLabel,
        title: t('contact_support'),
        subtitle: t('settings_support_desc'),
        keywords: 'help email privacy policy terms website',
        buildRow: () => SettingsRow(
          tileKey: const Key('settings.support'),
          icon: Symbols.support_agent_rounded,
          title: t('contact_support'),
          subtitle: pane ? null : t('settings_support_desc'),
          badgeColor: SettingsAccent.blue(context),
          pane: pane,
          onTap: () => showSupportSheet(
            context,
            ref,
            supportContext: SupportContext.settings,
            onDiagnostics: () => context.go('/settings/diagnostics'),
          ),
        ),
      ),
      if (filmAvailable)
        _SettingsEntry(
          section: supportLabel,
          title: t('film_watch_intro'),
          subtitle: t(
            'film_watch_intro_desc',
            args: {'duration': filmConfig.durationLabel},
          ),
          keywords: 'tour video intro film',
          buildRow: () => FilmSettingsRow(pane: pane),
        ),
      if (hasYoutube)
        _SettingsEntry(
          section: supportLabel,
          title: t('youtube_channel'),
          subtitle: t('youtube_channel_desc'),
          keywords: 'youtube video channel tutorials',
          buildRow: () => YouTubeSettingsRow(pane: pane),
        ),
    ];

    final tokens = _query
        .trim()
        .toLowerCase()
        .split(RegExp(r'\s+'))
        .where((s) => s.isNotEmpty)
        .toList();
    final searching = tokens.isNotEmpty;

    final cloudEntry = showCloud && phone && !pane
        ? _SettingsEntry(
            section: settingsLabel,
            title: t('liso_cloud'),
            subtitle: t('settings_cloud_desc'),
            keywords: 'plan subscription billing storage sync premium family',
            buildRow: () => row(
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
          )
        : null;

    Widget buildSearchResults() {
      final groups = <(String, List<_SettingsEntry>)>[
        (
          settingsLabel,
          [
            if (cloudEntry != null && cloudEntry.matches(tokens)) cloudEntry,
            ...settingsEntries.where((e) => e.matches(tokens)),
          ],
        ),
        (vaultLabel, vaultEntries.where((e) => e.matches(tokens)).toList()),
        (toolsLabel, toolsEntries.where((e) => e.matches(tokens)).toList()),
        (
          advancedLabel,
          advancedEntries.where((e) => e.matches(tokens)).toList(),
        ),
        (supportLabel, supportEntries.where((e) => e.matches(tokens)).toList()),
      ].where((g) => g.$2.isNotEmpty).toList();

      if (groups.isEmpty) {
        return Padding(
          padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 48),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Symbols.search_off_rounded,
                size: 40,
                color: scheme.onSurfaceVariant.withValues(alpha: 0.6),
              ),
              const SizedBox(height: 12),
              Text(
                t('no_results'),
                style: Theme.of(context).textTheme.bodyMedium
                    ?.copyWith(color: scheme.onSurfaceVariant),
              ),
            ],
          ),
        );
      }

      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (var i = 0; i < groups.length; i++)
            SettingsSection(
              title: groups[i].$1,
              pane: pane,
              topPadding: i == 0 ? 12 : 20,
              children: [for (final e in groups[i].$2) e.buildRow()],
            ),
        ],
      );
    }

    final showAdvanced =
        _advancedExpanded || _advancedRoutes.contains(widget.selected);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: EdgeInsets.fromLTRB(
            pane ? 12 : 16,
            pane ? 8 : 8,
            pane ? 12 : 16,
            4,
          ),
          child: TextField(
            key: const Key('settings.search'),
            controller: _search,
            autocorrect: false,
            textInputAction: TextInputAction.search,
            decoration: InputDecoration(
              prefixIcon: const Icon(Symbols.search_rounded),
              hintText: t('search_settings'),
              suffixIcon: _query.isEmpty
                  ? null
                  : IconButton(
                      key: const Key('settings.search.clear'),
                      icon: const Icon(Symbols.clear_rounded),
                      onPressed: () {
                        _search.clear();
                        setState(() => _query = '');
                      },
                    ),
            ).pill(context),
            onChanged: (v) => setState(() => _query = v),
          ),
        ),
        Expanded(
          child: SingleChildScrollView(
            padding: EdgeInsets.only(
              top: pane ? 4 : 8,
              bottom: bottomInset(context, extra: 40),
            ),
            child: searching
                ? buildSearchResults()
                : Column(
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
                            if (cloudEntry != null) cloudEntry.buildRow(),
                          ],
                        ),
                      SettingsSection(
                        title: settingsLabel,
                        pane: pane,
                        topPadding: pane ? 12 : 20,
                        children: [
                          for (final e in settingsEntries) e.buildRow(),
                        ],
                      ),
                      SettingsSection(
                        title: vaultLabel,
                        pane: pane,
                        children: [for (final e in vaultEntries) e.buildRow()],
                      ),
                      SettingsSection(
                        title: toolsLabel,
                        pane: pane,
                        children: [for (final e in toolsEntries) e.buildRow()],
                      ),
                      const SizedBox(height: 12),
                      SettingsSection(
                        pane: pane,
                        children: [
                          SettingsRow(
                            tileKey: const Key('settings.advanced'),
                            icon: Symbols.tune_rounded,
                            title: advancedLabel,
                            subtitle: pane ? null : t('settings_advanced_desc'),
                            badgeColor: SettingsAccent.slate(context),
                            pane: pane,
                            showChevron: false,
                            trailing: AnimatedRotation(
                              turns: showAdvanced ? 0.5 : 0,
                              duration: const Duration(milliseconds: 180),
                              child: Icon(
                                Symbols.expand_more_rounded,
                                size: 22,
                                color: scheme.onSurfaceVariant.withValues(
                                  alpha: 0.75,
                                ),
                              ),
                            ),
                            onTap: () => setState(
                              () => _advancedExpanded = !showAdvanced,
                            ),
                          ),
                          if (showAdvanced)
                            for (final e in advancedEntries) e.buildRow(),
                        ],
                      ),
                      SettingsSection(
                        title: supportLabel,
                        pane: pane,
                        children: [
                          for (final e in supportEntries) e.buildRow(),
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
                            style: Theme.of(context).textTheme.bodySmall
                                ?.copyWith(
                                  color: scheme.onSurfaceVariant.withValues(
                                    alpha: 0.75,
                                  ),
                                ),
                          ),
                        ),
                      ],
                    ],
                  ),
          ),
        ),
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
