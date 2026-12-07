// SPDX-License-Identifier: AGPL-3.0-only
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:material_symbols_icons/symbols.dart';

import '../../l10n/l10n.dart';
import '../../state/providers.dart';
import '../../ui/snack.dart';
import '../../ui/spinning.dart';
import '../../ui/widgets.dart';
import '../../ui/insets.dart';
import '../settings/settings_tiles.dart';
import 'autofill_bridge.dart';
import 'autofill_controller.dart';
import 'autofill_models.dart';

/// `/settings/autofill`: native OS AutoFill setup, sync status, pending saves from
/// Android `onSaveRequest`, and a built-in sandbox form to test AutoFill end-to-end.
class AutofillScreen extends ConsumerStatefulWidget {
  const AutofillScreen({super.key});

  @override
  ConsumerState<AutofillScreen> createState() => _AutofillScreenState();
}

class _AutofillScreenState extends ConsumerState<AutofillScreen>
    with WidgetsBindingObserver {
  final _testUser = TextEditingController();
  final _testPass = TextEditingController();
  late final AutofillBridge _bridge;
  bool _obscureTestPass = true;
  bool _showAppleLimitHint = false;

  @override
  void initState() {
    super.initState();
    _bridge = ref.read(autofillBridgeProvider);
    WidgetsBinding.instance.addObserver(this);
    Future.microtask(() {
      _bridge.setSandboxActive(true);
      if (mounted) ref.read(autofillControllerProvider.notifier).refresh();
    });
  }

  @override
  void dispose() {
    _bridge.setSandboxActive(false);
    WidgetsBinding.instance.removeObserver(this);
    _testUser.dispose();
    _testPass.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _bridge.setSandboxActive(true);
      ref.read(autofillControllerProvider.notifier).refresh();
    } else if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.inactive ||
        state == AppLifecycleState.detached) {
      _bridge.setSandboxActive(false);
    }
  }

  Future<void> _handleOpenSettings() async {
    final opened = await ref
        .read(autofillControllerProvider.notifier)
        .openSystemSettings();
    if (!mounted) return;
    final enabled = ref.read(autofillControllerProvider).enabled;
    setState(() {
      _showAppleLimitHint = !enabled && !opened;
    });
  }

  @override
  Widget build(BuildContext context) {
    final status = ref.watch(autofillControllerProvider);
    final ctrl = ref.read(autofillControllerProvider.notifier);
    final syncing = ref.watch(manualSyncProvider);
    final showAppleLimitHint = _showAppleLimitHint && !status.enabled;

    return Scaffold(
      appBar: SettingsAppBar(title: t('autofill')),
      body: PageBody(
        child: ListView(
          padding: EdgeInsets.only(
            top: 4,
            bottom: bottomInset(context, extra: 40),
          ),
          children: [
            _AutofillStatusCard(
              status: status,
              syncing: syncing,
              showAppleLimitHint: showAppleLimitHint,
              onOpenSettings: _handleOpenSettings,
              onSyncNow: () =>
                  ref.read(manualSyncProvider.notifier).run(ctrl.refresh),
              onClearCache: ctrl.clearCache,
            ),
            if (status.pendingSaves.isNotEmpty)
              SettingsSection(
                title: t('autofill_pending_saves'),
                children: [
                  for (var i = 0; i < status.pendingSaves.length; i++)
                    SettingsRow(
                      icon: Symbols.save_rounded,
                      badgeColor: SettingsAccent.blue(context),
                      showChevron: false,
                      title: status.pendingSaves[i].title.isEmpty
                          ? status.pendingSaves[i].username
                          : status.pendingSaves[i].title,
                      subtitle: [
                        status.pendingSaves[i].username,
                        if (status.pendingSaves[i].domain != null)
                          status.pendingSaves[i].domain!,
                      ].join(' · '),
                      trailing: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          IconButton(
                            tooltip: t('dismiss'),
                            onPressed: () => ctrl.dismissPendingSave(i),
                            icon: const Icon(Symbols.close_rounded),
                          ),
                          FilledButton.tonal(
                            onPressed: () async {
                              try {
                                await ctrl.acceptPendingSave(i);
                              } on Object catch (e) {
                                if (context.mounted) showError(context, e);
                              }
                            },
                            child: Text(t('save')),
                          ),
                        ],
                      ),
                    ),
                ],
              ),
            SettingsSectionHeader(t('autofill_test_title')),
            SettingsNote(t('autofill_test_desc'), top: 0),
            SettingsBlock(
              child: AutofillGroup(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const SizedBox(height: 4),
                    TextField(
                      key: const Key('autofill.test_username'),
                      controller: _testUser,
                      autofillHints: const [
                        AutofillHints.username,
                        AutofillHints.email,
                      ],
                      keyboardType: TextInputType.emailAddress,
                      autocorrect: false,
                      enableSuggestions: false,
                      textCapitalization: TextCapitalization.none,
                      textInputAction: TextInputAction.next,
                      decoration: InputDecoration(
                        labelText: t('username_or_email'),
                        border: const OutlineInputBorder(),
                      ),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      key: const Key('autofill.test_password'),
                      controller: _testPass,
                      autofillHints: const [AutofillHints.password],
                      obscureText: _obscureTestPass,
                      keyboardType: TextInputType.visiblePassword,
                      autocorrect: false,
                      enableSuggestions: false,
                      enableIMEPersonalizedLearning: false,
                      textInputAction: TextInputAction.done,
                      onEditingComplete: () =>
                          TextInput.finishAutofillContext(),
                      decoration: InputDecoration(
                        labelText: t('password'),
                        border: const OutlineInputBorder(),
                        suffixIcon: IconButton(
                          onPressed: () => setState(
                            () => _obscureTestPass = !_obscureTestPass,
                          ),
                          icon: Icon(
                            _obscureTestPass
                                ? Symbols.visibility_rounded
                                : Symbols.visibility_off_rounded,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: 12),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        FilledButton.tonal(
                          key: const Key('autofill.test_submit'),
                          onPressed: () {
                            TextInput.finishAutofillContext(shouldSave: true);
                            ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(
                                content: Text(t('autofill_test_submitted')),
                              ),
                            );
                            Future<void>.delayed(
                              const Duration(seconds: 2),
                              () {
                                if (mounted) {
                                  ref
                                      .read(autofillControllerProvider.notifier)
                                      .refresh();
                                }
                              },
                            );
                          },
                          child: Text(t('autofill_submit_test')),
                        ),
                        TextButton(
                          onPressed: () {
                            _testUser.clear();
                            _testPass.clear();
                          },
                          child: Text(t('clear')),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _AutofillStatusCard extends StatelessWidget {
  const _AutofillStatusCard({
    required this.status,
    required this.syncing,
    required this.showAppleLimitHint,
    required this.onOpenSettings,
    required this.onSyncNow,
    required this.onClearCache,
  });

  final AutofillStatus status;
  final bool syncing;
  final bool showAppleLimitHint;
  final VoidCallback onOpenSettings;
  final VoidCallback onSyncNow;
  final VoidCallback onClearCache;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final dark = theme.brightness == Brightness.dark;
    final emerald = SettingsAccent.emerald(context);

    final badgeColor = !status.supported
        ? SettingsAccent.slate(context)
        : status.enabled
        ? emerald
        : scheme.primary;

    final cardColor = status.enabled
        ? emerald.withValues(alpha: dark ? 0.12 : 0.06)
        : (dark ? scheme.surfaceContainer : scheme.surfaceContainerLow);

    final borderColor = status.enabled
        ? emerald.withValues(alpha: dark ? 0.30 : 0.24)
        : scheme.outlineVariant.withValues(alpha: dark ? 0.35 : 0.55);

    final title = !status.supported
        ? t('autofill_not_available')
        : status.enabled
        ? t('autofill_active')
        : t('autofill_enable_title');

    final message = !status.supported
        ? t('autofill_use_extension')
        : status.enabled
        ? tp('autofill_credentials_synced', status.credentialCount)
        : t('autofill_enable_desc');

    final secondaryTextStyle = theme.textTheme.labelLarge?.copyWith(
      fontSize: 13.5,
      fontWeight: FontWeight.w600,
    );

    final syncStyle = OutlinedButton.styleFrom(
      minimumSize: const Size(0, 44),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      textStyle: secondaryTextStyle,
      backgroundColor: scheme.onSurface.withValues(alpha: dark ? 0.08 : 0.05),
      foregroundColor: scheme.onSurface,
      side: BorderSide.none,
    );

    final clearStyle = OutlinedButton.styleFrom(
      minimumSize: const Size(0, 44),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      textStyle: secondaryTextStyle,
      backgroundColor: Colors.transparent,
      foregroundColor: scheme.onSurfaceVariant,
      side: BorderSide(
        color: scheme.outlineVariant.withValues(alpha: dark ? 0.42 : 0.65),
      ),
    );

    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 8, 20, 8),
      child: Container(
        padding: const EdgeInsets.all(20),
        decoration: BoxDecoration(
          color: cardColor,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: borderColor),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SettingsIconBadge(
                  icon: status.enabled
                      ? Symbols.verified_user_rounded
                      : Symbols.password_rounded,
                  color: badgeColor,
                  filled: status.enabled,
                  size: 48,
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        style: theme.textTheme.titleMedium?.copyWith(
                          fontSize: 16.5,
                          fontWeight: FontWeight.w700,
                          letterSpacing: -0.25,
                          color: scheme.onSurface,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        message,
                        style: theme.textTheme.bodySmall?.copyWith(
                          fontSize: 13.5,
                          height: 1.4,
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            if (status.supported) ...[
              const SizedBox(height: 18),
              SizedBox(
                width: double.infinity,
                child: status.enabled
                    ? OutlinedButton.icon(
                        key: const Key('autofill.open_settings'),
                        onPressed: onOpenSettings,
                        icon: const Icon(Symbols.settings_rounded, size: 20),
                        label: Text(
                          t('autofill_settings'),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      )
                    : FilledButton.icon(
                        key: const Key('autofill.open_settings'),
                        onPressed: onOpenSettings,
                        icon: const Icon(Symbols.settings_rounded, size: 20),
                        label: Text(
                          showAppleLimitHint
                              ? t('autofill_settings')
                              : t('autofill_enable'),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
              ),
              if (showAppleLimitHint) ...[
                const SizedBox(height: 10),
                Row(
                  key: const Key('autofill.apple_limit_hint'),
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Padding(
                      padding: const EdgeInsets.only(top: 1),
                      child: Icon(
                        Symbols.info_rounded,
                        size: 16,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        t('autofill_apple_limit_hint'),
                        style: theme.textTheme.bodySmall?.copyWith(
                          fontSize: 12.5,
                          height: 1.38,
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                  ],
                ),
              ],
              const SizedBox(height: 10),
              LayoutBuilder(
                builder: (context, constraints) {
                  final stack =
                      constraints.maxWidth < 280 ||
                      MediaQuery.textScalerOf(context).scale(14) > 18;
                  final syncBtn = OutlinedButton.icon(
                    key: const Key('autofill.sync_now'),
                    style: syncStyle,
                    onPressed: syncing ? null : onSyncNow,
                    icon: Spinning(
                      spinning: syncing,
                      child: const Icon(Symbols.sync_rounded, size: 18),
                    ),
                    label: Text(
                      syncing ? t('syncing') : t('sync_now'),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  );
                  final clearBtn = OutlinedButton.icon(
                    key: const Key('autofill.clear_cache'),
                    style: clearStyle,
                    onPressed: onClearCache,
                    icon: const Icon(Symbols.delete_sweep_rounded, size: 18),
                    label: Text(
                      t('autofill_clear_cache'),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  );
                  if (stack) {
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        syncBtn,
                        const SizedBox(height: 8),
                        clearBtn,
                      ],
                    );
                  }
                  return Row(
                    children: [
                      Expanded(child: syncBtn),
                      const SizedBox(width: 10),
                      Expanded(child: clearBtn),
                    ],
                  );
                },
              ),
            ],
          ],
        ),
      ),
    );
  }
}
