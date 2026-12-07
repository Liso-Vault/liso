// SPDX-License-Identifier: AGPL-3.0-only
// Getting people to Premium without nagging (PLAN §10.2): the one-time trial sheets shown on
// the vault list, prompt pacing, the short plan label, the trial Premium tag and the
// on-device count of 2FA code uses during the trial. Liso Cloud only: with billing hidden
// [cloudPlanProvider] is null and nothing here shows.
import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:material_symbols_icons/symbols.dart';

import '../../l10n/l10n.dart';
import '../../state/providers.dart';
import '../../state/vault_repository.dart';
import '../../ui/adaptive_sheet.dart';
import 'billing.dart';
import 'cloud_plan.dart';
import 'paywall_widgets.dart' show PaywallAssets;

/// Device pref: when a proactive Premium prompt (a sheet) was last shown, epoch ms.
const String upsellLastShownPref = 'upsell_last_shown';

/// Device pref: the account id that has seen the "Premium is on" trial sheet.
const String trialWelcomeSeenPref = 'cloud_trial_welcome_seen';

/// Device pref: `<account_id>:<n>`, 2FA codes used during the trial (never leaves the device).
const String trialOtpUsesPref = 'cloud_trial_otp_uses';

/// Proactive prompts (not ones the user opened) appear at most once in this period.
const Duration upsellQuietPeriod = Duration(days: 7);

/// The trial welcome sheet is skipped this close to the end: the trial banner covers it.
const int trialWelcomeMinDaysLeft = 4;

DateTime? _lastShown(String pref) {
  final ms = int.tryParse(pref);
  return ms == null ? null : DateTime.fromMillisecondsSinceEpoch(ms);
}

/// Whether a proactive prompt was shown less than [window] before [now].
bool upsellQuiet(
  String lastShownPref,
  DateTime now, {
  Duration window = upsellQuietPeriod,
}) {
  final last = _lastShown(lastShownPref);
  if (last == null) return false;
  final since = now.difference(last);
  return !since.isNegative && since < window;
}

/// Whether a proactive prompt was shown on [now]'s calendar day.
bool upsellShownToday(String lastShownPref, DateTime now) {
  final last = _lastShown(lastShownPref);
  return last != null &&
      last.year == now.year &&
      last.month == now.month &&
      last.day == now.day;
}

/// The count in a `<account_id>:<n>` pref for [accountId] (0 for another account).
int trialOtpUses(String pref, String accountId) {
  final prefix = '$accountId:';
  if (!pref.startsWith(prefix)) return 0;
  return int.tryParse(pref.substring(prefix.length)) ?? 0;
}

/// Counts one 2FA code use (copy or reveal) while the account is in its trial.
void noteTrialOtpUse(WidgetRef ref) {
  final info = ref.read(cloudPlanProvider).value;
  final liso = ref.read(lisoOrNullProvider);
  if (info == null || !info.inTrial || liso == null) return;
  final prefs = ref.read(prefsProvider);
  final n = trialOtpUses(prefs.viewPref(trialOtpUsesPref, ''), liso.accountId);
  prefs.setViewPref(trialOtpUsesPref, '${liso.accountId}:${n + 1}');
}

/// Short plan name for a settings row ("Free", "Trial · 9 days", "Premium"...), or null when
/// the plan is unknown. When store billing already reports an active purchase (e.g. right
/// after purchase or restore before the server webhook lands), prefer the paid label over a
/// stale Free/Trial server response.
String? planShortLabel(
  CloudPlanInfo? info,
  DateTime now, {
  BillingStatus? billing,
}) {
  if (info != null && info.paid) {
    return switch (info.plan) {
      'pro' => t('plan_premium'),
      'lifetime' => t('plan_lifetime'),
      'families' => t('plan_families'),
      _ => null,
    };
  }
  if (billing?.active == true) {
    if (billing!.tier == PlanTier.families) return t('plan_families');
    if (billing.period == PlanPeriod.lifetime) return t('plan_lifetime');
    return t('plan_premium');
  }
  if (info == null) return null;
  return switch (info.plan) {
    'free' => t('plan_free'),
    'trial' => tp('plan_trial_days', info.trialDaysLeft(now) ?? 0),
    _ => null,
  };
}

/// Which one-time sheet the vault list should show now, if any.
enum UpsellSheet { trialWelcome, trialEnded }

/// Picks the sheet for [info]: "trial ended" once after this device saw the trial end, else
/// the trial welcome once per account early in the trial, respecting [upsellQuietPeriod].
UpsellSheet? pickUpsellSheet({
  required CloudPlanInfo info,
  required String accountId,
  required String endedPending,
  required String welcomeSeen,
  required String lastShown,
  required DateTime now,
}) {
  if (info.isFree && endedPending == accountId) return UpsellSheet.trialEnded;
  final days = info.trialDaysLeft(now);
  if (days != null &&
      days >= trialWelcomeMinDaysLeft &&
      welcomeSeen != accountId &&
      !upsellQuiet(lastShown, now)) {
    return UpsellSheet.trialWelcome;
  }
  return null;
}

/// Invisible; sits on the vault list and shows at most one one-time sheet per visit, a moment
/// after the list appears. Never on unlock, autofill, the extension or the quick panel (none
/// of them render the vault list).
class UpsellHost extends ConsumerStatefulWidget {
  const UpsellHost({super.key});

  /// Delay before a sheet, so it never lands on top of the unlock transition.
  static const Duration delay = Duration(milliseconds: 900);

  @override
  ConsumerState<UpsellHost> createState() => _UpsellHostState();
}

class _UpsellHostState extends ConsumerState<UpsellHost> {
  bool _scheduled = false;
  Timer? _timer;

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _maybeShow() async {
    if (!mounted) return;
    final info = ref.read(cloudPlanProvider).value;
    final billing = ref.read(billingStatusProvider).value;
    final liso = ref.read(lisoOrNullProvider);
    if (info == null || liso == null || !liso.isUnlocked) return;
    if (billing?.active == true) return;
    // Another branch of the shell, or a page pushed over the list: retry on next visit.
    if (!TickerMode.valuesOf(context).enabled ||
        ModalRoute.of(context)?.isCurrent == false) {
      _scheduled = false;
      return;
    }
    final prefs = ref.read(prefsProvider);
    final now = DateTime.now();
    final sheet = pickUpsellSheet(
      info: info,
      accountId: liso.accountId,
      endedPending: prefs.viewPref(trialEndedPendingPref, ''),
      welcomeSeen: prefs.viewPref(trialWelcomeSeenPref, ''),
      lastShown: prefs.viewPref(upsellLastShownPref, ''),
      now: now,
    );
    if (sheet == null) return;
    // Mark first: a sheet shows once even if the app is closed while it is open.
    prefs.setViewPref(upsellLastShownPref, '${now.millisecondsSinceEpoch}');
    switch (sheet) {
      case UpsellSheet.trialEnded:
        prefs.setViewPref(trialEndedPendingPref, '');
        final otpSaved = ref.read(otpEntriesProvider).length;
        final otpUses = trialOtpUses(
          prefs.viewPref(trialOtpUsesPref, ''),
          liso.accountId,
        );
        final seePlans = await showAdaptiveSheet<bool>(
          context,
          builder: (c) => TrialEndedSheet(otpSaved: otpSaved, otpUses: otpUses),
        );
        if (seePlans == true && mounted) {
          openPremiumPaywall(context, PaywallReason.trialEnded);
        }
      case UpsellSheet.trialWelcome:
        prefs.setViewPref(trialWelcomeSeenPref, liso.accountId);
        await showAdaptiveSheet<void>(
          context,
          builder: (c) =>
              TrialWelcomeSheet(daysLeft: info.trialDaysLeft(now) ?? 0),
        );
    }
  }

  @override
  Widget build(BuildContext context) {
    final info = ref.watch(cloudPlanProvider).value;
    if (info != null && !_scheduled) {
      _scheduled = true;
      _timer = Timer(UpsellHost.delay, _maybeShow);
    }
    return const SizedBox.shrink();
  }
}

/// One feature line in the trial sheets.
class UpsellPerkRow extends StatelessWidget {
  const UpsellPerkRow({
    super.key,
    required this.icon,
    required this.title,
    required this.lines,
  });
  final IconData icon;
  final String title;
  final List<String> lines;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final c = theme.colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 36,
            height: 36,
            decoration: BoxDecoration(
              color: c.primary.withValues(alpha: 0.10),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Icon(icon, size: 20, color: c.primary),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title, style: theme.textTheme.titleSmall),
                for (final l in lines) ...[
                  const SizedBox(height: 2),
                  Text(
                    l,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: c.onSurfaceVariant,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _SheetFrame extends StatelessWidget {
  const _SheetFrame({
    required this.sheetKey,
    required this.title,
    required this.body,
    required this.perks,
    required this.actions,
    this.art,
  });
  final Key sheetKey;
  final Widget? art;
  final String title;
  final String body;
  final List<Widget> perks;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return SingleChildScrollView(
      key: sheetKey,
      padding: const EdgeInsets.fromLTRB(24, 8, 24, 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (art != null) ...[Center(child: art), const SizedBox(height: 12)],
          Text(title, style: theme.textTheme.headlineSmall),
          const SizedBox(height: 8),
          Text(
            body,
            style: theme.textTheme.bodyMedium?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 12),
          ...perks,
          const SizedBox(height: 16),
          ...actions,
        ],
      ),
    );
  }
}

/// Once per account early in the trial: what Premium includes, no price, one button.
class TrialWelcomeSheet extends StatelessWidget {
  const TrialWelcomeSheet({super.key, required this.daysLeft});
  final int daysLeft;

  @override
  Widget build(BuildContext context) => _SheetFrame(
    sheetKey: const Key('upsell.trial_welcome'),
    art: Image.asset(
      PaywallAssets.trialBadge,
      height: 88,
      excludeFromSemantics: true,
      errorBuilder: (_, _, _) => const SizedBox.shrink(),
    ),
    title: tp('trial_welcome_title', daysLeft),
    body: t('trial_welcome_body'),
    perks: [
      UpsellPerkRow(
        icon: Symbols.pin_rounded,
        title: t('upsell_perk_totp_title'),
        lines: [t('upsell_perk_totp_desc')],
      ),
      UpsellPerkRow(
        icon: Symbols.ecg_heart_rounded,
        title: t('password_health'),
        lines: [t('upsell_perk_health_desc')],
      ),
      UpsellPerkRow(
        icon: Symbols.folder_rounded,
        title: t('upsell_perk_files_title'),
        lines: [t('upsell_perk_files_desc')],
      ),
      UpsellPerkRow(
        icon: Symbols.group_rounded,
        title: t('upsell_perk_sharing_title'),
        lines: [t('upsell_perk_sharing_desc')],
      ),
      UpsellPerkRow(
        icon: Symbols.emergency_home_rounded,
        title: t('emergency_access'),
        lines: [t('upsell_perk_emergency_desc')],
      ),
    ],
    actions: [
      FilledButton(
        key: const Key('upsell.trial_welcome.ok'),
        onPressed: () => Navigator.of(context).pop(),
        child: Text(t('continue')),
      ),
    ],
  );
}

/// Once, when this device saw the trial end: what changes on Free, that nothing was deleted,
/// and a way to the plans. Pops `true` for "See Plans".
class TrialEndedSheet extends StatelessWidget {
  const TrialEndedSheet({
    super.key,
    required this.otpSaved,
    required this.otpUses,
  });

  /// 2FA entries saved in the vault.
  final int otpSaved;

  /// 2FA codes used during the trial on this device.
  final int otpUses;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return _SheetFrame(
      sheetKey: const Key('upsell.trial_ended'),
      title: t('trial_ended_title'),
      body: t('trial_ended_body'),
      perks: [
        Text(
          t('trial_ended_changes'),
          style: theme.textTheme.labelLarge?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: 4),
        UpsellPerkRow(
          icon: Symbols.pin_rounded,
          title: t('upsell_perk_totp_title'),
          lines: [
            if (otpSaved > 0)
              tp('trial_ended_totp_saved', otpSaved)
            else
              t('paywall_reason_totp'),
            if (otpUses > 0) tp('trial_ended_otp_uses', otpUses),
          ],
        ),
        UpsellPerkRow(
          icon: Symbols.ecg_heart_rounded,
          title: t('password_health'),
          lines: [t('trial_ended_health')],
        ),
        UpsellPerkRow(
          icon: Symbols.folder_rounded,
          title: t('upsell_perk_files_title'),
          lines: [t('trial_ended_files')],
        ),
        UpsellPerkRow(
          icon: Symbols.group_rounded,
          title: t('upsell_perk_sharing_title'),
          lines: [t('trial_ended_sharing')],
        ),
      ],
      actions: [
        FilledButton(
          key: const Key('upsell.trial_ended.plans'),
          onPressed: () => Navigator.of(context).pop(true),
          child: Text(t('see_plans')),
        ),
        const SizedBox(height: 8),
        TextButton(
          key: const Key('upsell.trial_ended.free'),
          onPressed: () => Navigator.of(context).pop(false),
          child: Text(t('trial_ended_continue_free')),
        ),
      ],
    );
  }
}

/// A small tappable "Premium" tag beside a Premium feature's title (2FA, Files, Health),
/// shown only during an active trial so people learn what the trial includes. Hidden once
/// store billing reports an active purchase.
class TrialPremiumTag extends ConsumerWidget {
  const TrialPremiumTag({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final info = ref.watch(cloudPlanProvider).value;
    final storeActive = ref.watch(billingStatusProvider).value?.active == true;
    if (info == null || !info.inTrial || storeActive) {
      return const SizedBox.shrink();
    }
    final theme = Theme.of(context);
    final c = theme.colorScheme;
    return Padding(
      padding: const EdgeInsetsDirectional.only(start: 8),
      child: Tooltip(
        message: t('trial_premium_tag_tooltip'),
        child: Material(
          key: const Key('upsell.trial_tag'),
          color: c.primary.withValues(alpha: 0.12),
          shape: const StadiumBorder(),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            customBorder: const StadiumBorder(),
            onTap: () => GoRouter.maybeOf(context)?.go(
              paywallLocation(context, reason: PaywallReason.upgradeButton),
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Symbols.workspace_premium_rounded,
                    size: 14,
                    fill: 1,
                    color: c.primary,
                  ),
                  const SizedBox(width: 4),
                  Text(
                    t('plan_premium'),
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: c.primary,
                      fontWeight: FontWeight.w700,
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

/// A title with the trial Premium tag after it, for app bars.
class TitleWithTrialTag extends StatelessWidget {
  const TitleWithTrialTag(this.title, {super.key});
  final String title;

  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      Flexible(child: Text(title, overflow: TextOverflow.ellipsis)),
      const TrialPremiumTag(),
    ],
  );
}
