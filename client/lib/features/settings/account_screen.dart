// SPDX-License-Identifier: AGPL-3.0-only
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:liso_contracts/liso_contracts.dart';
import 'package:liso_sdk/liso_sdk.dart';
import 'package:material_ui/material_ui.dart';
import 'package:material_symbols_icons/symbols.dart';

import '../../l10n/l10n.dart';
import '../../state/providers.dart';
import '../../ui/dialogs.dart';
import '../../ui/snack.dart';
import '../../ui/widgets.dart';
import '../cloud/billing.dart';
import '../cloud/cloud_plan.dart';
import '../emergency/emergency_screen.dart';
import '../shell/adaptive_shell.dart';

/// Account details, sync, sign-out, data export and in-app account deletion (Apple 5.1.1(v)).
class AccountScreen extends ConsumerWidget {
  const AccountScreen({super.key});

  Future<void> _signOut(BuildContext context, WidgetRef ref) async {
    final liso = ref.read(lisoProvider).requireValue;
    final ok = await confirmDialog(
      context,
      title: t('sign_out'),
      message: liso.isLocalOnly
          ? t('sign_out_local_warning')
          : t('sign_out_warning_v2'),
      confirmLabel: t('sign_out'),
      destructive: true,
    );
    if (ok) await liso.devices.signOutThisDevice();
  }

  Future<void> _delete(BuildContext context, WidgetRef ref) async {
    final liso = ref.read(lisoProvider).requireValue;
    final official = ref.read(appConfigProvider).officialBuild;
    final ok = await confirmDialog(
      context,
      title: t('delete_account'),
      message: [
        t('delete_account_desc'),
        if (official) t('delete_account_subscription_note'),
      ].join('\n\n'),
      confirmLabel: t('continue'),
      destructive: true,
    );
    if (!ok || !context.mounted) return;
    final typed = await textInputDialog(
      context,
      title: t('delete_account'),
      label: t('type_delete_to_confirm'),
      confirmLabel: t('delete'),
    );
    if (typed?.trim().toUpperCase() != 'DELETE' || !context.mounted) return;
    if (!await reauthenticate(context, ref, reason: t('delete_account'))) {
      return;
    }
    try {
      await liso.deleteAccount();
    } on LisoApiException catch (e) {
      if (e.code != ErrorCode.ownerTransferRequired || !context.mounted) {
        rethrow;
      }
      final force = await confirmDialog(
        context,
        title: t('owner_transfer_required'),
        message: t('owner_transfer_required_desc'),
        confirmLabel: t('delete_everything'),
        destructive: true,
      );
      if (force) await liso.deleteAccount(deleteOwnedSharedVaults: true);
    }
  }

  Future<void> _invite(BuildContext context, WidgetRef ref) async {
    final r = await ref
        .read(lisoProvider)
        .requireValue
        .createRegistrationInvite(expiresInSeconds: 7 * 24 * 3600);
    if (!context.mounted) return;
    await showDialog<void>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(t('registration_invite')),
        content: ListTile(
          title: SelectableText(r.code),
          trailing: CopyButton(value: r.code, sensitive: false),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c),
            child: Text(t('close')),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final liso = ref.watch(lisoOrNullProvider);
    if (liso == null || !liso.isUnlocked) return const Scaffold();
    final acc = liso.account!;
    Future<void> guard(Future<void> Function() f) async {
      try {
        await f();
      } on Object catch (e) {
        if (context.mounted) showError(context, e);
      }
    }

    return Scaffold(
      appBar: AppBar(
        title: Text(t('account')),
        actions: [if (!isPhoneLayout(context)) const ShellActions()],
      ),
      body: PageBody(
        child: ListView(
          children: [
            ListTile(
              title: Text(t('liso_id')),
              subtitle: SelectableText(liso.lisoId),
              trailing: CopyButton(value: liso.lisoId, sensitive: false),
            ),
            if (!isPhoneLayout(context) &&
                cloudBillingVisible(
                  ref.watch(appConfigProvider),
                  ref.watch(prefsProvider).serverMode,
                  liso,
                ))
              ListTile(
                key: const Key('account.cloud'),
                leading: const Icon(Symbols.cloud_rounded),
                title: Text(t('liso_cloud')),
                trailing: const Icon(Symbols.chevron_right_rounded),
                onTap: () => context.go('/account/cloud'),
              ),
            // Liso Families (Liso Cloud only): phones and wide screens alike.
            if (cloudBillingVisible(
              ref.watch(appConfigProvider),
              ref.watch(prefsProvider).serverMode,
              liso,
            ))
              _FamilyTile(info: ref.watch(cloudPlanProvider).value),
            // Emergency access: any server account (Premium on Liso Cloud).
            if (!liso.isLocalOnly) ...[
              const EmergencyRequestBanner(),
              ListTile(
                key: const Key('account.emergency'),
                leading: const Icon(Symbols.emergency_home_rounded),
                title: Text(t('emergency_access')),
                subtitle: Text(t('emergency_access_tile_desc')),
                trailing: const Icon(Symbols.chevron_right_rounded),
                onTap: () => context.go(emergencyLocation(context)),
              ),
            ],
            ListTile(
              title: Text(t('server')),
              subtitle: Text(acc.serverUrl ?? t('local_only')),
            ),
            ListTile(
              title: Text(t('this_device')),
              subtitle: Text(acc.deviceName ?? acc.platform.wire),
            ),
            if (!liso.isLocalOnly)
              ListTile(
                leading: const Icon(Symbols.sync_rounded),
                title: Text(t('sync_now')),
                onTap: () => guard(() async {
                  await liso.syncNow();
                  if (context.mounted) {
                    showSnack(context, t('synced'), kind: SnackKind.success);
                  }
                }),
              ),
            if (acc.info.isAdmin)
              ListTile(
                leading: const Icon(Symbols.person_add_rounded),
                title: Text(t('registration_invite')),
                subtitle: Text(t('registration_invite_desc')),
                onTap: () => guard(() => _invite(context, ref)),
              ),
            ListTile(
              leading: const Icon(Symbols.file_upload_rounded),
              title: Text(t('export_my_data')),
              onTap: () => context.go('/settings/export'),
            ),
            ListTile(
              leading: const Icon(Symbols.logout_rounded),
              title: Text(t('sign_out')),
              onTap: () => guard(() => _signOut(context, ref)),
            ),
            SectionTitle(t('danger_zone')),
            ListTile(
              key: const Key('account.delete'),
              leading: Icon(
                Symbols.delete_forever_rounded,
                color: Theme.of(context).colorScheme.error,
              ),
              title: Text(
                t('delete_account'),
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
              subtitle: Text(t('delete_account_hint')),
              onTap: () => guard(() => _delete(context, ref)),
            ),
          ],
        ),
      ),
    );
  }
}

/// Opens the Family page; shows the waiting invites or the family role.
class _FamilyTile extends StatelessWidget {
  const _FamilyTile({required this.info});
  final CloudPlanInfo? info;

  @override
  Widget build(BuildContext context) {
    final family = info?.family;
    final invites = info?.familyInvites ?? 0;
    return ListTile(
      key: const Key('account.family'),
      leading: const Icon(Symbols.family_restroom_rounded),
      title: Text(t('family_title')),
      subtitle: Text(
        invites > 0
            ? tp('family_invites_waiting', invites)
            : family == null
            ? t('paywall_families_benefit_title')
            : t(
                family.isOrganizer
                    ? 'family_role_organizer'
                    : 'family_role_member',
              ),
      ),
      trailing: invites > 0
          ? Badge(label: Text('$invites'))
          : const Icon(Symbols.chevron_right_rounded),
      onTap: () => context.go(familyLocation(context)),
    );
  }
}
