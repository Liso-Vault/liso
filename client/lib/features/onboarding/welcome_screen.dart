// SPDX-License-Identifier: AGPL-3.0-only
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:material_symbols_icons/symbols.dart';

import '../../l10n/l10n.dart';
import '../../state/providers.dart';
import '../../ui/spring_sheet.dart';
import '../../ui/vault_orb.dart';
import '../migration/legacy_detect.dart';
import '../support/support.dart';
import 'onboarding_layout.dart';

/// First screen of a fresh install: one clear primary path (create — or upgrade when a local
/// Liso 1.x vault is detected on this device) and the ways back into an existing vault (pair,
/// restore, or migrate from Liso v1 Cloud / backup file).
///
/// Wide: brand panel left; the pitch, the primary CTA and the existing-vault options inline on
/// the right. Narrow: hero art, the pitch and two pinned buttons; the existing-vault options
/// open in a sheet so the first screen stays a single decision.
class WelcomeScreen extends ConsumerWidget {
  const WelcomeScreen({super.key});

  static void _go(BuildContext context, String next) =>
      context.push('/onboarding/server?next=$next');

  static void _startFresh(BuildContext context, WidgetRef ref) {
    ref.read(onboardingProvider.notifier).clearMigration();
    _go(context, 'create');
  }

  static void _startUpgrade(
    BuildContext context,
    WidgetRef ref,
    OnboardingLegacyMode mode,
  ) {
    ref.read(onboardingProvider.notifier).startMigration(mode);
    _go(context, 'create');
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final legacy = ref.watch(legacyInstallProvider).value;
    final legacyFound = legacy != null && legacy.found;
    final legacy20Cleared = ref.watch(legacyDataClearedProvider);
    return isAuthSplit(context)
        ? _Wide(legacyFound: legacyFound, legacy20Cleared: legacy20Cleared)
        : _Narrow(legacyFound: legacyFound, legacy20Cleared: legacy20Cleared);
  }
}

Widget _primaryButton(
  BuildContext context,
  WidgetRef ref, {
  required bool legacyFound,
}) => legacyFound
    ? FilledButton.icon(
        key: const Key('welcome.upgrade_v1'),
        style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
        icon: const Icon(Symbols.upgrade_rounded),
        onPressed: () => WelcomeScreen._startUpgrade(
          context,
          ref,
          OnboardingLegacyMode.inPlace,
        ),
        label: Text(t('upgrade_to_liso_2')),
      )
    : FilledButton(
        key: const Key('welcome.create'),
        style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
        onPressed: () => WelcomeScreen._startFresh(context, ref),
        child: Text(t('create_your_vault')),
      );

List<Widget> _existingOptions(
  BuildContext context,
  WidgetRef ref, {
  required bool legacyFound,
  VoidCallback? before,
}) => [
  ChoiceCard(
    key: const Key('welcome.pair'),
    icon: Symbols.qr_code_scanner_rounded,
    title: t('pair_with_device'),
    description: t('pair_option_desc'),
    onTap: () {
      before?.call();
      ref.read(onboardingProvider.notifier).clearMigration();
      WelcomeScreen._go(context, 'pair');
    },
  ),
  const SizedBox(height: 12),
  ChoiceCard(
    key: const Key('welcome.restore'),
    icon: Symbols.key_rounded,
    title: t('restore_with_phrase'),
    description: t('restore_option_desc'),
    onTap: () {
      before?.call();
      ref.read(onboardingProvider.notifier).clearMigration();
      WelcomeScreen._go(context, 'restore');
    },
  ),
  if (!legacyFound) ...[
    const SizedBox(height: 12),
    ChoiceCard(
      key: const Key('welcome.migrate_v1'),
      icon: Symbols.history_rounded,
      title: t('migrate_from_v1'),
      description: t('welcome_migrate_v1_desc'),
      onTap: () {
        before?.call();
        WelcomeScreen._startUpgrade(
          context,
          ref,
          OnboardingLegacyMode.cloudOrFile,
        );
      },
    ),
  ],
];

class _LegacyBanner extends StatelessWidget {
  const _LegacyBanner();

  @override
  Widget build(BuildContext context) => Callout(
    key: const Key('welcome.legacy_banner'),
    icon: Symbols.history_rounded,
    title: t('legacy_found_title'),
    text: t('legacy_upgrade_reassurance'),
  );
}

class _Legacy20ClearedBanner extends StatelessWidget {
  const _Legacy20ClearedBanner();

  @override
  Widget build(BuildContext context) => Callout(
    key: const Key('welcome.legacy_2_0_cleared'),
    icon: Symbols.verified_user_rounded,
    tone: CalloutTone.warning,
    title: t('legacy_2_0_data_cleared_title'),
    text: t('legacy_2_0_data_cleared_desc'),
  );
}

class _Wide extends ConsumerWidget {
  const _Wide({required this.legacyFound, required this.legacy20Cleared});
  final bool legacyFound;
  final bool legacy20Cleared;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    return AuthScaffold(
      showBack: false,
      orb: true,
      header: Padding(
        padding: const EdgeInsets.only(bottom: 28),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              legacyFound ? t('upgrade_v1_title') : t('welcome_title'),
              style: theme.textTheme.displaySmall?.copyWith(
                fontWeight: FontWeight.w700,
                letterSpacing: -0.8,
                height: 1.1,
              ),
            ),
            const SizedBox(height: 14),
            Text(
              t('welcome_subtitle'),
              style: theme.textTheme.titleMedium?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
                fontWeight: FontWeight.w400,
                height: 1.45,
              ),
            ),
          ],
        ),
      ),
      children: [
        if (legacy20Cleared) ...[
          const _Legacy20ClearedBanner(),
          const SizedBox(height: 16),
        ],
        if (legacyFound) ...[const _LegacyBanner(), const SizedBox(height: 20)],
        _primaryButton(context, ref, legacyFound: legacyFound),
        if (legacyFound) ...[
          const SizedBox(height: 8),
          Center(
            child: TextButton(
              key: const Key('welcome.start_fresh'),
              onPressed: () => WelcomeScreen._startFresh(context, ref),
              child: Text(t('start_fresh_without_migrating')),
            ),
          ),
        ],
        const SizedBox(height: 28),
        OrDivider(
          label: legacyFound
              ? t('already_upgraded_other_device')
              : t('welcome_existing'),
        ),
        const SizedBox(height: 16),
        ..._existingOptions(context, ref, legacyFound: legacyFound),
      ],
    );
  }
}

class _Narrow extends ConsumerWidget {
  const _Narrow({required this.legacyFound, required this.legacy20Cleared});
  final bool legacyFound;
  final bool legacy20Cleared;

  void _existing(BuildContext context, WidgetRef ref) =>
      showSpringBottomSheet<void>(
        context: context,
        builder: (sheet) => Padding(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                legacyFound
                    ? t('already_upgraded_other_device')
                    : t('welcome_existing_title'),
                style: Theme.of(sheet).textTheme.titleLarge
                    ?.copyWith(fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 16),
              ..._existingOptions(
                context,
                ref,
                legacyFound: legacyFound,
                before: () => Navigator.of(sheet).pop(),
              ),
            ],
          ),
        ),
      );

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final short = MediaQuery.sizeOf(context).height < 680;
    return Scaffold(
      body: SafeArea(
        child: Column(
          children: [
            const Padding(
              padding: EdgeInsets.fromLTRB(8, 8, 20, 0),
              child: Align(
                alignment: Alignment.centerRight,
                child: SupportHelpButton(),
              ),
            ),
            Expanded(
              child: Center(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(24, 16, 24, 8),
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 440),
                    child: FadeInUp(
                      child: Column(
                        children: [
                          SizedBox.square(
                            dimension: short ? 180 : 240,
                            child: const VaultOrb(),
                          ),
                          Text(
                            t('app_name'),
                            style: theme.textTheme.titleMedium?.copyWith(
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          const SizedBox(height: 16),
                          Text(
                            legacyFound
                                ? t('upgrade_v1_title')
                                : t('welcome_title'),
                            textAlign: TextAlign.center,
                            style: theme.textTheme.headlineMedium?.copyWith(
                              fontWeight: FontWeight.w700,
                              letterSpacing: -0.5,
                              height: 1.15,
                            ),
                          ),
                          const SizedBox(height: 10),
                          Text(
                            t('welcome_subtitle'),
                            textAlign: TextAlign.center,
                            style: theme.textTheme.bodyLarge?.copyWith(
                              color: theme.colorScheme.onSurfaceVariant,
                              height: 1.45,
                            ),
                          ),
                          const SizedBox(height: 20),
                          const TrustPills(center: true),
                          if (legacy20Cleared) ...[
                            const SizedBox(height: 16),
                            const _Legacy20ClearedBanner(),
                          ],
                          if (legacyFound) ...[
                            const SizedBox(height: 20),
                            const _LegacyBanner(),
                          ],
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 488),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(24, 8, 24, 8),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _primaryButton(context, ref, legacyFound: legacyFound),
                    const SizedBox(height: 12),
                    OutlinedButton(
                      key: const Key('welcome.existing'),
                      style: OutlinedButton.styleFrom(
                        minimumSize: const Size.fromHeight(52),
                      ),
                      onPressed: () => _existing(context, ref),
                      child: Text(
                        legacyFound
                            ? t('already_upgraded_other_device')
                            : t('welcome_existing'),
                      ),
                    ),
                    if (legacyFound) ...[
                      const SizedBox(height: 4),
                      Center(
                        child: TextButton(
                          key: const Key('welcome.start_fresh'),
                          onPressed: () =>
                              WelcomeScreen._startFresh(context, ref),
                          child: Text(t('start_fresh_without_migrating')),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
            const Padding(
              padding: EdgeInsets.only(bottom: 8),
              child: AppVersionLabel(),
            ),
          ],
        ),
      ),
    );
  }
}
