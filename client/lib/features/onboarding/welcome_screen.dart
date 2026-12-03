// SPDX-License-Identifier: AGPL-3.0-only
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:material_symbols_icons/symbols.dart';

import '../../l10n/l10n.dart';
import '../../ui/widgets.dart';
import '../migration/legacy_detect.dart';
import 'onboarding_layout.dart';

/// First screen of a fresh install: one clear primary path (create) and the two ways back into
/// an existing vault (pair, restore).
///
/// Wide: brand panel left; the pitch, the create button and both "existing vault" options
/// inline on the right. Narrow: hero art, the pitch and two pinned buttons; the existing-vault
/// options open in a sheet so the first screen stays a single decision.
class WelcomeScreen extends ConsumerWidget {
  const WelcomeScreen({super.key});

  static void _go(BuildContext context, String next) =>
      context.push('/onboarding/server?next=$next');

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final legacy = ref.watch(legacyInstallProvider).value;
    final legacyFound = legacy != null && legacy.found;
    return isAuthSplit(context)
        ? _Wide(legacyFound: legacyFound)
        : _Narrow(legacyFound: legacyFound);
  }
}

Widget _createButton(BuildContext context) => FilledButton(
  key: const Key('welcome.create'),
  style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
  onPressed: () => WelcomeScreen._go(context, 'create'),
  child: Text(t('create_your_vault')),
);

List<Widget> _existingOptions(BuildContext context, {VoidCallback? before}) => [
  ChoiceCard(
    key: const Key('welcome.pair'),
    icon: Symbols.qr_code_scanner_rounded,
    title: t('pair_with_device'),
    description: t('pair_option_desc'),
    onTap: () {
      before?.call();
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
      WelcomeScreen._go(context, 'restore');
    },
  ),
];

class _LegacyBanner extends StatelessWidget {
  const _LegacyBanner();

  @override
  Widget build(BuildContext context) => Callout(
    icon: Symbols.history_rounded,
    title: t('legacy_found_title'),
    text: t('legacy_found_desc'),
  );
}

class _Wide extends StatelessWidget {
  const _Wide({required this.legacyFound});
  final bool legacyFound;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return AuthScaffold(
      showBack: false,
      header: Padding(
        padding: const EdgeInsets.only(bottom: 28),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              t('welcome_title'),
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
        if (legacyFound) ...[const _LegacyBanner(), const SizedBox(height: 20)],
        _createButton(context),
        const SizedBox(height: 32),
        OrDivider(label: t('welcome_existing')),
        const SizedBox(height: 16),
        ..._existingOptions(context),
      ],
    );
  }
}

class _Narrow extends StatelessWidget {
  const _Narrow({required this.legacyFound});
  final bool legacyFound;

  void _existing(BuildContext context) => showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    useSafeArea: true,
    isScrollControlled: true,
    builder: (sheet) => SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              t('welcome_existing_title'),
              style: Theme.of(sheet).textTheme.titleLarge
                  ?.copyWith(fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 16),
            ..._existingOptions(
              context,
              before: () => Navigator.of(sheet).pop(),
            ),
          ],
        ),
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final dark = theme.brightness == Brightness.dark;
    final short = MediaQuery.sizeOf(context).height < 680;
    return Scaffold(
      body: SafeArea(
        child: Column(
          children: [
            Expanded(
              child: Center(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(24, 16, 24, 8),
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 440),
                    child: FadeInUp(
                      child: Column(
                        children: [
                          ConstrainedBox(
                            constraints: BoxConstraints(
                              maxHeight: short ? 180 : 280,
                            ),
                            child: HeroArt(dark: dark),
                          ),
                          const SizedBox(height: 8),
                          Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              const LisoLogo(size: 28),
                              const SizedBox(width: 10),
                              Text(
                                t('app_name'),
                                style: theme.textTheme.titleMedium?.copyWith(
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 16),
                          Text(
                            t('welcome_title'),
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
                padding: const EdgeInsets.fromLTRB(24, 8, 24, 16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _createButton(context),
                    const SizedBox(height: 12),
                    OutlinedButton(
                      key: const Key('welcome.existing'),
                      style: OutlinedButton.styleFrom(
                        minimumSize: const Size.fromHeight(52),
                      ),
                      onPressed: () => _existing(context),
                      child: Text(t('welcome_existing')),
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
