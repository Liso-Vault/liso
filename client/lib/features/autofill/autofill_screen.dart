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
import '../settings/settings_tiles.dart';
import 'autofill_controller.dart';
import '../../ui/insets.dart';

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
  bool _obscureTestPass = true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    Future.microtask(
      () => ref.read(autofillControllerProvider.notifier).refresh(),
    );
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _testUser.dispose();
    _testPass.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      ref.read(autofillControllerProvider.notifier).refresh();
    }
  }

  @override
  Widget build(BuildContext context) {
    final status = ref.watch(autofillControllerProvider);
    final ctrl = ref.read(autofillControllerProvider.notifier);
    final syncing = ref.watch(manualSyncProvider);

    return Scaffold(
      appBar: SettingsAppBar(title: t('autofill')),
      body: PageBody(
        child: ListView(
          padding: EdgeInsets.only(
            top: 4,
            bottom: bottomInset(context, extra: 40),
          ),
          children: [
            SettingsCallout(
              icon: status.enabled
                  ? Symbols.verified_user_rounded
                  : Symbols.password_rounded,
              color: status.enabled
                  ? SettingsAccent.emerald(context)
                  : SettingsAccent.slate(context),
              title: !status.supported
                  ? t('autofill_not_available')
                  : status.enabled
                  ? t('autofill_active')
                  : t('autofill_enable_title'),
              message: !status.supported
                  ? t('autofill_use_extension')
                  : status.enabled
                  ? tp('autofill_credentials_synced', status.credentialCount)
                  : t('autofill_enable_desc'),
              action: status.supported
                  ? Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        FilledButton.icon(
                          key: const Key('autofill.open_settings'),
                          onPressed: ctrl.openSystemSettings,
                          icon: const Icon(Symbols.settings_rounded),
                          label: Text(
                            status.enabled
                                ? t('autofill_settings')
                                : t('autofill_enable'),
                          ),
                        ),
                        OutlinedButton.icon(
                          key: const Key('autofill.sync_now'),
                          onPressed: syncing
                              ? null
                              : () => ref
                                    .read(manualSyncProvider.notifier)
                                    .run(ctrl.refresh),
                          icon: Spinning(
                            spinning: syncing,
                            child: const Icon(Symbols.sync_rounded),
                          ),
                          label: Text(syncing ? t('syncing') : t('sync_now')),
                        ),
                        TextButton.icon(
                          key: const Key('autofill.clear_cache'),
                          onPressed: ctrl.clearCache,
                          icon: const Icon(Symbols.delete_sweep_rounded),
                          label: Text(t('autofill_clear_cache')),
                        ),
                      ],
                    )
                  : null,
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
                            TextInput.finishAutofillContext();
                            ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(
                                content: Text(t('autofill_test_submitted')),
                              ),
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
