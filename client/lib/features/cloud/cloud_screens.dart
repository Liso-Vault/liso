// SPDX-License-Identifier: AGPL-3.0-only
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:liso_sdk/liso_sdk.dart' show displayLisoId;
import 'package:material_ui/material_ui.dart';
import 'package:material_symbols_icons/symbols.dart';

import '../../l10n/l10n.dart';
import '../../ui/snack.dart';
import '../../ui/theme.dart';
import '../../ui/widgets.dart';
import '../devices/devices_screen.dart' show devicesProvider;
import 'billing.dart';
import 'cloud_plan.dart';
import 'paywall_widgets.dart';

export 'family_screen.dart' show FamilyScreen;
export 'paywall_screen.dart' show PaywallScreen;
export 'paywall_widgets.dart' show planLabel;

/// Liso Cloud account page: plan and status (Free, trial days left, renewal date), usage
/// against the plan's limits, upgrade with a Free vs Premium comparison, manage, restore,
/// signed-in devices and how to cancel.
class CloudAccountScreen extends ConsumerStatefulWidget {
  const CloudAccountScreen({super.key});

  @override
  ConsumerState<CloudAccountScreen> createState() => _CloudAccountScreenState();
}

class _CloudAccountScreenState extends ConsumerState<CloudAccountScreen> {
  bool _restoring = false;

  Future<void> _restore(BillingService billing) async {
    setState(() => _restoring = true);
    try {
      final s = await billing.restore();
      ref
        ..invalidate(billingStatusProvider)
        ..invalidate(cloudPlanProvider);
      if (mounted) {
        showSnack(
          context,
          t(s.active ? 'purchases_restored' : 'paywall_restore_none'),
          kind: s.active ? SnackKind.success : SnackKind.info,
        );
      }
    } on Object catch (e) {
      if (mounted) showError(context, e);
    } finally {
      if (mounted) setState(() => _restoring = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final billing = ref.watch(billingProvider);
    if (billing == null) {
      return Scaffold(
        appBar: AppBar(),
        body: EmptyState(
          icon: Symbols.cloud_off_rounded,
          title: t('cloud_unavailable'),
        ),
      );
    }
    final status = ref.watch(billingStatusProvider);
    final cloud = ref.watch(cloudPlanProvider);
    final devices = ref.watch(devicesProvider).value;
    final s = status.value;
    final info = cloud.value;
    final active = s?.active == true || info?.paid == true;
    final store = billingStoreOf(billing);
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: Text(t('liso_cloud'))),
      body: PageBody(
        child: RefreshIndicator(
          onRefresh: () async {
            ref
              ..invalidate(billingStatusProvider)
              ..invalidate(cloudPlanProvider);
            await ref
                .read(billingStatusProvider.future)
                .catchError((Object _) => BillingStatus.none);
          },
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
            children: [
              if (billing.isMock) ...[
                InfoPill(
                  icon: Symbols.science_rounded,
                  label: t('billing_mock_notice'),
                ),
                const SizedBox(height: 12),
              ],
              if (status.isLoading && !status.hasValue)
                const Skeleton(height: 168, radius: 28)
              else if (status.hasError && !active)
                _ErrorCard(
                  message: describeError(status.error!),
                  onRetry: () => ref.invalidate(billingStatusProvider),
                )
              else
                _PlanCard(
                  status: s,
                  info: info,
                  // The server's measured total when it reports one, else the synced list.
                  storageUsed:
                      info?.storageUsedBytes ??
                      ref.watch(cloudStorageUsedProvider),
                  vaultsOwned: info?.ownedVaults,
                ),
              const SizedBox(height: 16),
              if (!active)
                FilledButton.icon(
                  key: const Key('cloud.upgrade'),
                  icon: const Icon(Symbols.workspace_premium_rounded),
                  label: Text(
                    t(
                      info?.isFree == true ? 'upgrade_to_premium' : 'see_plans',
                    ),
                  ),
                  onPressed: () => context.go(paywallLocation(context)),
                ),
              if (!active && info != null && !info.inTrial) ...[
                const SizedBox(height: 16),
                const PlanComparisonTable(),
              ],
              if (info?.family != null || info?.plan == 'families') ...[
                Card(
                  child: ListTile(
                    key: const Key('cloud.family'),
                    leading: const Icon(Symbols.family_restroom_rounded),
                    title: Text(t('family_title')),
                    subtitle: Text(
                      info?.family?.isOrganizer ?? true
                          ? t('family_manage')
                          : t(
                              'family_member_title',
                              args: {
                                'id': displayLisoId(
                                  info?.family?.organizerLisoId ?? '',
                                ),
                              },
                            ),
                    ),
                    trailing: const Icon(Symbols.chevron_forward_rounded),
                    onTap: () => context.go(familyLocation(context)),
                  ),
                ),
                const SizedBox(height: 8),
              ],
              // A Liso Families member has nothing to manage: the organizer pays.
              if (active &&
                  s?.period != PlanPeriod.lifetime &&
                  !(info?.viaFamily ?? false))
                FilledButton.tonalIcon(
                  key: const Key('cloud.manage'),
                  icon: const Icon(Symbols.settings_rounded),
                  label: Text(t('manage_subscription')),
                  onPressed: () => manageSubscription(context, billing, s),
                ),
              const SizedBox(height: 8),
              OutlinedButton(
                key: const Key('cloud.restore'),
                onPressed: _restoring ? null : () => _restore(billing),
                child: _restoring
                    ? const SizedBox.square(
                        dimension: 20,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : Text(t('restore_purchases')),
              ),
              if (devices != null && devices.isNotEmpty) ...[
                const SizedBox(height: 8),
                SectionTitle(t('devices')),
                Card(
                  child: ListTile(
                    key: const Key('cloud.devices'),
                    leading: const Icon(Symbols.devices_rounded),
                    title: Text(tp('cloud_devices_signed_in', devices.length)),
                    trailing: const Icon(Symbols.chevron_forward_rounded),
                    onTap: () => context.go('/settings/devices'),
                  ),
                ),
              ],
              SectionTitle(t('manage_subscription')),
              Text(
                cancelInstructions(store),
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ErrorCard extends StatelessWidget {
  const _ErrorCard({required this.message, required this.onRetry});
  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) => Card(
    child: ListTile(
      leading: const Icon(Symbols.cloud_off_rounded),
      title: Text(message),
      trailing: TextButton(onPressed: onRetry, child: Text(t('retry'))),
    ),
  );
}

/// The plan at a glance: name, status line and the storage bar.
class _PlanCard extends StatelessWidget {
  const _PlanCard({
    required this.status,
    required this.info,
    required this.storageUsed,
    this.vaultsOwned,
  });
  final BillingStatus? status;
  final CloudPlanInfo? info;
  final int storageUsed;
  final int? vaultsOwned;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final c = theme.colorScheme;
    final s = status;
    final now = DateTime.now();
    final daysLeft = info?.trialDaysLeft(now);
    final storeActive = s?.active == true;
    final paid = storeActive || info?.paid == true;
    String fmt(DateTime d) =>
        MaterialLocalizations.of(context).formatMediumDate(d);

    final String title;
    final String subtitle;
    if (info?.viaFamily == true && !storeActive) {
      title = t('plan_families');
      subtitle = t(
        'family_member_title',
        args: {'id': displayLisoId(info?.family?.organizerLisoId ?? '')},
      );
    } else if (paid &&
        (s?.tier == PlanTier.families || info?.plan == 'families')) {
      title = t('plan_families');
      final until = s?.expiresAt ?? info?.expiresAt;
      subtitle = until == null
          ? t('paywall_families_benefit_title')
          : t(
              (s?.willRenew ?? false) ? 'renews_on' : 'expires_on',
              args: {'date': fmt(until)},
            );
    } else if (paid) {
      final period =
          s?.period ?? (info?.plan == 'lifetime' ? PlanPeriod.lifetime : null);
      title = period == null
          ? t('liso_cloud')
          : t('cloud_plan_active', args: {'plan': planLabel(period)});
      final until = s?.expiresAt ?? info?.expiresAt;
      subtitle = period == PlanPeriod.lifetime || until == null
          ? t('plan_lifetime_desc')
          : t(
              (s?.willRenew ?? false) ? 'renews_on' : 'expires_on',
              args: {'date': fmt(until)},
            );
    } else if (daysLeft != null) {
      title = t('cloud_trial_title');
      subtitle = tp('paywall_trial_days_left', daysLeft);
    } else if (info?.isFree == true) {
      title = t('cloud_free_title');
      subtitle = t('cloud_free_plan_desc');
    } else {
      title = t('cloud_no_plan');
      subtitle = t('cloud_no_plan_desc');
    }

    final limit = info?.storageLimitBytes;
    final showStorage = limit != null && limit > 0;
    final ratio = showStorage ? (storageUsed / limit).clamp(0.0, 1.0) : 0.0;
    final maxVaults = info?.maxVaults;
    // Free: no file storage, so say what Premium adds instead of an empty bar.
    final noFiles = limit == 0;

    return Container(
      key: const Key('cloud.plan_card'),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(28),
        color: c.surfaceContainerLow,
        border: Border.all(color: c.outlineVariant.withValues(alpha: 0.4)),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            padding: const EdgeInsets.all(20),
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: AlignmentDirectional.topStart,
                end: AlignmentDirectional.bottomEnd,
                colors: [
                  c.primary.withValues(alpha: paid ? 0.20 : 0.10),
                  c.primary.withValues(alpha: 0.02),
                ],
              ),
            ),
            child: Row(
              children: [
                Container(
                  width: 52,
                  height: 52,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    gradient: paid ? brandGradient(c) : null,
                    color: paid ? null : softFill(c),
                  ),
                  child: Icon(
                    paid
                        ? Symbols.verified_rounded
                        : daysLeft != null
                        ? Symbols.hourglass_top_rounded
                        : Symbols.cloud_rounded,
                    color: paid ? c.onPrimary : c.primary,
                    size: 26,
                    weight: 600,
                  ),
                ),
                const SizedBox(width: 16),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(title, style: theme.textTheme.titleLarge),
                      const SizedBox(height: 2),
                      Text(
                        subtitle,
                        key: const Key('cloud.plan_status'),
                        style: theme.textTheme.bodyMedium?.copyWith(
                          color: c.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          if (info?.isFree == true && maxVaults != null && vaultsOwned != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 16, 20, 0),
              child: Row(
                children: [
                  Icon(Symbols.inventory_2_rounded, size: 20, color: c.primary),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      t(
                        'cloud_vaults_used',
                        args: {'used': '$vaultsOwned', 'total': '$maxVaults'},
                      ),
                      key: const Key('cloud.vaults_used'),
                      style: theme.textTheme.bodyMedium,
                    ),
                  ),
                ],
              ),
            ),
          if (noFiles)
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 12, 20, 20),
              child: Row(
                children: [
                  Icon(Symbols.folder_rounded, size: 20, color: c.primary),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      t('cloud_files_premium'),
                      key: const Key('cloud.files_premium'),
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: c.onSurfaceVariant,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          if (showStorage)
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 16, 20, 20),
              child: Semantics(
                container: true,
                label: t('cloud_storage'),
                value: t(
                  'cloud_storage_used',
                  args: {
                    'used': formatBytes(storageUsed),
                    'total': formatBytes(limit),
                  },
                ),
                child: ExcludeSemantics(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Wrap(
                        spacing: 8,
                        alignment: WrapAlignment.spaceBetween,
                        children: [
                          Text(
                            t('cloud_storage'),
                            style: theme.textTheme.labelLarge,
                          ),
                          Text(
                            t(
                              'cloud_storage_used',
                              args: {
                                'used': formatBytes(storageUsed),
                                'total': formatBytes(limit),
                              },
                            ),
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: c.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 10),
                      ClipRRect(
                        borderRadius: BorderRadius.circular(99),
                        child: LinearProgressIndicator(
                          key: const Key('cloud.storage_bar'),
                          value: ratio,
                          minHeight: 8,
                          color: ratio > 0.9 ? c.error : c.primary,
                          backgroundColor: softFill(c),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
