// SPDX-License-Identifier: AGPL-3.0-only
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:material_symbols_icons/symbols.dart';

import '../../l10n/l10n.dart';
import '../../ui/widgets.dart';
import 'autofill_controller.dart';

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
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;

    return Scaffold(
      appBar: AppBar(title: Text(t('autofill'))),
      body: PageBody(
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Icon(
                          status.enabled
                              ? Symbols.verified_user_rounded
                              : Symbols.password_rounded,
                          color: status.enabled
                              ? scheme.primary
                              : scheme.onSurfaceVariant,
                          size: 28,
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                !status.supported
                                    ? 'Not available on this platform'
                                    : status.enabled
                                    ? 'Liso AutoFill is active'
                                    : 'Enable Liso AutoFill',
                                style: text.titleMedium,
                              ),
                              const SizedBox(height: 2),
                              Text(
                                !status.supported
                                    ? 'Use the Liso browser extension on desktop browsers.'
                                    : status.enabled
                                    ? '${status.credentialCount} credentials synced to the system AutoFill provider.'
                                    : 'Select Liso in your device AutoFill settings to fill logins in apps and browsers.',
                                style: text.bodySmall?.copyWith(
                                  color: scheme.onSurfaceVariant,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                    if (status.supported) ...[
                      const SizedBox(height: 16),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          FilledButton.icon(
                            key: const Key('autofill.open_settings'),
                            onPressed: ctrl.openSystemSettings,
                            icon: const Icon(Symbols.settings_rounded),
                            label: Text(
                              status.enabled
                                  ? 'AutoFill settings'
                                  : 'Enable AutoFill',
                            ),
                          ),
                          OutlinedButton.icon(
                            key: const Key('autofill.sync_now'),
                            onPressed: ctrl.refresh,
                            icon: const Icon(Symbols.sync_rounded),
                            label: Text(t('sync_now')),
                          ),
                          TextButton.icon(
                            key: const Key('autofill.clear_cache'),
                            onPressed: ctrl.clearCache,
                            icon: const Icon(Symbols.delete_sweep_rounded),
                            label: Text(t('autofill_clear_cache')),
                          ),
                        ],
                      ),
                    ],
                  ],
                ),
              ),
            ),
            if (status.pendingSaves.isNotEmpty) ...[
              const SizedBox(height: 16),
              const SectionTitle('Pending saves from AutoFill'),
              for (var i = 0; i < status.pendingSaves.length; i++)
                Card(
                  child: ListTile(
                    leading: const Icon(Symbols.save_rounded),
                    title: Text(
                      status.pendingSaves[i].title.isEmpty
                          ? status.pendingSaves[i].username
                          : status.pendingSaves[i].title,
                    ),
                    subtitle: Text(
                      [
                        status.pendingSaves[i].username,
                        if (status.pendingSaves[i].domain != null)
                          status.pendingSaves[i].domain!,
                      ].join(' · '),
                    ),
                    trailing: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        IconButton(
                          tooltip: 'Dismiss',
                          onPressed: () => ctrl.dismissPendingSave(i),
                          icon: const Icon(Symbols.close_rounded),
                        ),
                        FilledButton.tonal(
                          onPressed: () => ctrl.acceptPendingSave(i),
                          child: Text(t('save')),
                        ),
                      ],
                    ),
                  ),
                ),
            ],
            const SizedBox(height: 16),
            const SectionTitle('Test AutoFill'),
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: AutofillGroup(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Tap a field below to verify that Liso suggests your saved logins.',
                        style: text.bodySmall?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                      const SizedBox(height: 12),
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
                        decoration: const InputDecoration(
                          labelText: 'Username or email',
                          border: OutlineInputBorder(),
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
                          labelText: 'Password',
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
                                const SnackBar(
                                  content: Text(
                                    'Submitted test form (Autofill context finished)',
                                  ),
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
            ),
          ],
        ),
      ),
    );
  }
}
