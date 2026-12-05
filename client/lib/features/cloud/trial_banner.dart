// SPDX-License-Identifier: AGPL-3.0-only
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:material_symbols_icons/symbols.dart';

import '../../l10n/l10n.dart';
import '../../state/providers.dart';
import 'billing.dart';
import 'cloud_plan.dart';
import 'gifts.dart' show giftDaysLeft;
import 'upsell.dart' show upsellLastShownPref, upsellShownToday;

/// Device pref holding the day (`yyyy-mm-dd`) the banner was last dismissed.
const String trialBannerPref = 'cloud_trial_banner_dismissed';

/// A gentle note at the top of the vault list when the Liso Cloud trial has three days or
/// fewer left: the account then moves to Liso Cloud Free (it never loses access). Only shown
/// when the server reports a trial; dismissing hides it for the day, and it stays hidden on a
/// day a trial sheet was shown (PLAN §10.2 pacing).
class TrialEndingBanner extends ConsumerStatefulWidget {
  const TrialEndingBanner({super.key});

  @override
  ConsumerState<TrialEndingBanner> createState() => _TrialEndingBannerState();
}

class _TrialEndingBannerState extends ConsumerState<TrialEndingBanner> {
  static String _today() {
    final d = DateTime.now();
    String two(int n) => n.toString().padLeft(2, '0');
    return '${d.year}-${two(d.month)}-${two(d.day)}';
  }

  @override
  Widget build(BuildContext context) {
    final info = ref.watch(cloudPlanProvider).value;
    final billing = ref.watch(billingStatusProvider).value;
    final prefs = ref.watch(prefsProvider);
    // A gift in its last 7 days (§7.4): the only reminder, since Liso has no email or push.
    final giftDays = billing?.willRenew == true
        ? null
        : giftDaysLeft(info, DateTime.now());
    final trialDays = billing?.active == true
        ? null
        : info?.trialDaysLeft(DateTime.now());
    final days = giftDays ?? trialDays;
    final show =
        days != null &&
        (giftDays != null || days <= 3) &&
        prefs.viewPref(trialBannerPref, '') != _today() &&
        !upsellShownToday(
          prefs.viewPref(upsellLastShownPref, ''),
          DateTime.now(),
        );
    final theme = Theme.of(context);
    final c = theme.colorScheme;
    final reduce = MediaQuery.disableAnimationsOf(context);
    return AnimatedSize(
      duration: reduce ? Duration.zero : const Duration(milliseconds: 220),
      curve: Curves.easeOutCubic,
      alignment: AlignmentDirectional.topCenter,
      child: !show
          ? const SizedBox(width: double.infinity)
          : Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
              child: Material(
                key: Key(giftDays != null ? 'gift_banner' : 'trial_banner'),
                color: c.primary.withValues(alpha: 0.10),
                borderRadius: BorderRadius.circular(20),
                child: InkWell(
                  borderRadius: BorderRadius.circular(20),
                  onTap: () => context.go(
                    paywallLocation(context, reason: PaywallReason.trialEnding),
                  ),
                  child: Padding(
                    padding: const EdgeInsetsDirectional.fromSTEB(
                      16,
                      12,
                      4,
                      12,
                    ),
                    child: Row(
                      children: [
                        Icon(
                          Symbols.hourglass_top_rounded,
                          color: c.primary,
                          weight: 600,
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                giftDays != null
                                    ? tp(
                                        info?.plan == 'families'
                                            ? 'gift_banner_title_families'
                                            : 'gift_banner_title',
                                        giftDays,
                                      )
                                    : tp('trial_banner_title', days),
                                style: theme.textTheme.titleSmall,
                              ),
                              const SizedBox(height: 2),
                              Text(
                                t(
                                  giftDays != null
                                      ? 'gift_banner_body'
                                      : 'trial_banner_body_free',
                                ),
                                style: theme.textTheme.bodySmall?.copyWith(
                                  color: c.onSurfaceVariant,
                                ),
                              ),
                              const SizedBox(height: 4),
                              Text(
                                t(
                                  giftDays != null
                                      ? 'gift_keep_premium'
                                      : 'see_plans',
                                ),
                                style: theme.textTheme.labelLarge?.copyWith(
                                  color: c.primary,
                                ),
                              ),
                            ],
                          ),
                        ),
                        IconButton(
                          key: const Key('trial_banner.dismiss'),
                          tooltip: t('dismiss'),
                          icon: const Icon(Symbols.close_rounded),
                          onPressed: () => setState(
                            () => prefs.setViewPref(trialBannerPref, _today()),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
    );
  }
}
