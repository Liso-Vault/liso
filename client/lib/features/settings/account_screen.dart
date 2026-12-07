// SPDX-License-Identifier: AGPL-3.0-only
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:liso_contracts/liso_contracts.dart';
import 'package:liso_sdk/liso_sdk.dart';
import 'package:material_ui/material_ui.dart';
import 'package:material_symbols_icons/symbols.dart';

import '../../l10n/l10n.dart';
import '../../state/providers.dart';
import '../../ui/dialogs.dart';
import '../../ui/display_text.dart';
import '../../ui/snack.dart';
import '../../ui/spinning.dart';
import '../../ui/widgets.dart';
import '../cloud/billing.dart';
import '../cloud/cloud_plan.dart';
import '../cloud/upsell.dart' show planShortLabel;
import '../emergency/emergency_screen.dart';
import '../move/follow.dart';
import '../move/move_state.dart';
import '../../ui/adaptive_sheet.dart';
import '../shell/adaptive_shell.dart';
import 'rotate_phrase.dart';
import 'settings_screen.dart';
import 'settings_tiles.dart';
import '../../ui/insets.dart';

/// Account on wide screens: the account list next to the selected account page (Liso Cloud,
/// Family, Emergency access), so with the sidebar the layout has three columns. Narrower
/// screens show the list as a full page and open each page on its own.
class AccountShell extends StatelessWidget {
  const AccountShell({super.key, required this.location, required this.child});

  final String location;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (!isWide(context)) return child;
    final segments = Uri.parse(location).pathSegments;
    return MasterPaneRow(
      title: t('account'),
      list: AccountList(selected: segments.length > 1 ? segments[1] : null),
      child: child,
    );
  }
}

/// `/account`: the account list on its own page, or (wide, where [AccountShell] shows the list)
/// an overview in the detail column.
class AccountScreen extends ConsumerWidget {
  const AccountScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final liso = ref.watch(lisoOrNullProvider);
    if (liso == null || !liso.isUnlocked) return const Scaffold();
    if (isWide(context)) return const _AccountOverview();
    final phone = isPhoneLayout(context);
    return Scaffold(
      appBar: AppBar(
        toolbarHeight: 64,
        title: Text(
          t('account'),
          style: Theme.of(context).textTheme.headlineSmall?.copyWith(
            fontSize: 24,
            fontWeight: FontWeight.w700,
            letterSpacing: -0.4,
          ),
        ),
        actions: [if (!phone) const ShellActions()],
      ),
      body: const PageBody(child: AccountList()),
    );
  }
}

/// The account ID's first 8 characters, for display (the copy button copies all of it).
String shortAccountId(String id) =>
    id.length > 8 ? '${id.substring(0, 8)}…' : id;

Future<void> _signOut(BuildContext context, WidgetRef ref) async {
  final liso = ref.read(lisoProvider).requireValue;
  final hasSavedData =
      liso.items.list().isNotEmpty ||
      liso.engine.vaults.any((v) => liso.files.list(v.vaultId).isNotEmpty);
  final unbacked = ref.read(phraseUnconfirmedProvider) && hasSavedData;
  if (unbacked) {
    final choice = await showDialog<String>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(t('sign_out_unbacked_title')),
        content: Text(t('sign_out_unbacked_desc')),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c),
            child: Text(t('cancel')),
          ),
          TextButton(
            style: TextButton.styleFrom(
              foregroundColor: Theme.of(c).colorScheme.error,
            ),
            onPressed: () => Navigator.pop(c, 'sign_out'),
            child: Text(t('sign_out_anyway')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(c, 'backup'),
            child: Text(t('backup_phrase_first')),
          ),
        ],
      ),
    );
    if (choice == 'backup' && context.mounted) {
      await backupRecoveryPhraseFlow(context, ref);
      return;
    }
    if (choice != 'sign_out') return;
    await liso.devices.signOutThisDevice();
    return;
  }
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
      if (official)
        t(
          !kIsWeb &&
                  (defaultTargetPlatform == TargetPlatform.iOS ||
                      defaultTargetPlatform == TargetPlatform.macOS)
              ? 'delete_account_subscription_note_apple'
              : 'delete_account_subscription_note',
        ),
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
    textCapitalization: TextCapitalization.characters,
    autocorrect: false,
    enableSuggestions: false,
  );
  if (typed?.trim().toUpperCase() != 'DELETE' || !context.mounted) return;
  if (!await reauthenticate(
    context,
    ref,
    reason: t('delete_account'),
    level: ReauthLevel.strong,
  )) {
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
  await showResponsiveDialog<void>(
    context,
    builder: (c, isSheet) => AdaptiveDialogSurface(
      isSheet: isSheet,
      title: Text(t('registration_invite')),
      content: ListTile(
        contentPadding: EdgeInsets.zero,
        title: SelectableText(r.code),
        trailing: CopyButton(value: r.code, sensitive: false),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(c), child: Text(t('close'))),
      ],
    ),
  );
}

Future<void> _guard(BuildContext context, Future<void> Function() f) async {
  try {
    await f();
  } on Object catch (e) {
    if (context.mounted) showError(context, e);
  }
}

Future<void> _syncNow(BuildContext context, WidgetRef ref) => ref
    .read(manualSyncProvider.notifier)
    .run(
      () => _guard(context, () async {
        await ref.read(lisoProvider).requireValue.syncNow();
        if (context.mounted) {
          showSnack(context, t('synced'), kind: SnackKind.success);
        }
      }),
    );

/// Account details, sync, sign-out, data export and in-app account deletion (Apple 5.1.1(v)).
/// [selected] is the open account page (`cloud`, `family`, `emergency`) when shown as the list
/// column on wide screens.
class AccountList extends ConsumerWidget {
  const AccountList({super.key, this.selected});

  final String? selected;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final liso = ref.watch(lisoOrNullProvider);
    if (liso == null || !liso.isUnlocked) return const SizedBox.shrink();
    // A finished move changes the server in place: rebuild so the Server and Liso Cloud rows
    // follow it (this list stays alive in the shell).
    ref.watch(moveStateProvider);
    ref.watch(moveRunProvider);
    final acc = liso.account!;
    final syncing = ref.watch(manualSyncProvider);
    final phone = isPhoneLayout(context);
    final pane = isWide(context);
    final showCloud = cloudBillingVisible(
      ref.watch(appConfigProvider),
      ref.watch(serverModeProvider),
      liso,
    );
    final scheme = Theme.of(context).colorScheme;
    // Liso Cloud's checkout lives under it, so the paywall keeps it highlighted.
    final open = selected == 'paywall' ? 'cloud' : selected;

    return SingleChildScrollView(
      padding: EdgeInsets.only(
        top: pane ? 4 : 8,
        bottom: bottomInset(context, extra: 40),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SettingsSection(
            topPadding: pane ? 4 : 8,
            children: [
              SettingsIdentityRow(
                lisoId: liso.lisoId,
                subtitle: liso.isLocalOnly
                    ? '${t('liso_id')} · ${t('local_only')}'
                    : t('liso_id'),
              ),
            ],
          ),
          if (!liso.isLocalOnly && !pane) const EmergencyRequestBanner(),
          if (showCloud || !liso.isLocalOnly)
            SettingsSection(
              // Self-hosted accounts only get Emergency Access here: no Liso Cloud heading.
              title: pane && showCloud ? t('liso_cloud') : null,
              pane: pane,
              topPadding: pane ? 14 : 8,
              children: [
                if (!phone && showCloud)
                  SettingsRow(
                    tileKey: const Key('account.cloud'),
                    icon: Symbols.diamond_rounded,
                    badgeColor: SettingsAccent.amber(context),
                    title: t('liso_cloud'),
                    subtitle: t('settings_cloud_desc'),
                    trailingValue: planShortLabel(
                      ref.watch(cloudPlanProvider).value,
                      DateTime.now(),
                      billing: ref.watch(billingStatusProvider).value,
                    ),
                    selected: open == 'cloud',
                    pane: pane,
                    onTap: () => context.go('/account/cloud'),
                  ),
                // Liso Families (Liso Cloud only): phones and wide screens alike.
                if (showCloud)
                  _FamilyTile(
                    info: ref.watch(cloudPlanProvider).value,
                    selected: open == 'family',
                    pane: pane,
                  ),
                if (!liso.isLocalOnly)
                  SettingsRow(
                    tileKey: const Key('account.emergency'),
                    icon: Symbols.emergency_home_rounded,
                    badgeColor: SettingsAccent.emerald(context),
                    title: t('emergency_access'),
                    subtitle: t('emergency_access_tile_desc'),
                    selected: open == 'emergency',
                    pane: pane,
                    onTap: () => context.go(emergencyLocation(context)),
                  ),
              ],
            ),
          const MovedBanner(),
          SettingsSection(
            title: t('devices'),
            pane: pane,
            topPadding: pane ? 14 : 24,
            children: [
              SettingsRow(
                icon: Symbols.cloud_done_rounded,
                badgeColor: SettingsAccent.blue(context),
                title: t('server'),
                subtitle: acc.serverUrl.orPlaceholder(t('local_only')),
                showChevron: false,
                pane: pane,
              ),
              MoveAccountRows(
                rowBuilder:
                    ({
                      required key,
                      required icon,
                      required title,
                      required subtitle,
                      required onTap,
                    }) => SettingsRow(
                      tileKey: key,
                      icon: icon,
                      badgeColor: SettingsAccent.amber(context),
                      title: title,
                      subtitle: subtitle,
                      selected: selected == 'move',
                      pane: pane,
                      onTap: onTap,
                    ),
              ),
              SettingsRow(
                icon: Symbols.devices_rounded,
                title: t('this_device'),
                subtitle: acc.deviceName.orPlaceholder(acc.platform.wire),
                showChevron: false,
                pane: pane,
              ),
              if (!liso.isLocalOnly)
                SettingsRow(
                  tileKey: const Key('account.sync_now'),
                  icon: Symbols.sync_rounded,
                  badgeColor: SettingsAccent.emerald(context),
                  title: t('sync_now'),
                  subtitle: syncing ? t('syncing') : null,
                  spinning: syncing,
                  showChevron: false,
                  pane: pane,
                  onTap: syncing ? null : () => _syncNow(context, ref),
                ),
              if (acc.info.isAdmin)
                SettingsRow(
                  icon: Symbols.person_add_rounded,
                  badgeColor: SettingsAccent.violet(context),
                  title: t('registration_invite'),
                  subtitle: t('registration_invite_desc'),
                  showChevron: false,
                  pane: pane,
                  onTap: () => runOnce(
                    'account.invite',
                    () => _guard(context, () => _invite(context, ref)),
                  ),
                ),
            ],
          ),
          SettingsSection(
            title: t('account'),
            pane: pane,
            topPadding: pane ? 14 : 24,
            children: [
              // Not a secret: support and direct plan grants need it (gift plan §8).
              SettingsRow(
                tileKey: const Key('account.account_id'),
                icon: Symbols.badge_rounded,
                badgeColor: SettingsAccent.slate(context),
                title: t('account_id_title'),
                subtitle: shortAccountId(liso.accountId),
                trailing: CopyButton(
                  key: const Key('account.account_id.copy'),
                  value: liso.accountId,
                  sensitive: false,
                ),
                showChevron: false,
                pane: pane,
              ),
              SettingsRow(
                icon: Symbols.file_upload_rounded,
                title: t('export_my_data'),
                subtitle: t('settings_export_desc'),
                pane: pane,
                onTap: () => context.go('/settings/export'),
              ),
              SettingsRow(
                icon: Symbols.logout_rounded,
                badgeColor: SettingsAccent.slate(context),
                title: t('sign_out'),
                showChevron: false,
                pane: pane,
                onTap: () => _guard(context, () => _signOut(context, ref)),
              ),
            ],
          ),
          SettingsSection(
            title: t('danger_zone'),
            pane: pane,
            topPadding: pane ? 14 : 24,
            children: [
              SettingsRow(
                tileKey: const Key('account.delete'),
                icon: Symbols.delete_forever_rounded,
                badgeColor: scheme.error,
                titleColor: scheme.error,
                title: t('delete_account'),
                subtitle: t('delete_account_hint'),
                showChevron: false,
                pane: pane,
                onTap: () => _guard(context, () => _delete(context, ref)),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// The detail column of `/account` on wide screens, before a page is picked: who you are,
/// where this device syncs, and a sync button.
class _AccountOverview extends ConsumerWidget {
  const _AccountOverview();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final liso = ref.watch(lisoOrNullProvider);
    if (liso == null || !liso.isUnlocked) return const Scaffold();
    final acc = liso.account!;
    final text = Theme.of(context).textTheme;
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      body: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(32),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 440),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Icon(
                  Symbols.account_circle_rounded,
                  size: 72,
                  color: scheme.primary,
                ),
                const SizedBox(height: 12),
                Text(
                  t('account'),
                  textAlign: TextAlign.center,
                  style: text.headlineSmall?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 24),
                if (!liso.isLocalOnly) ...[
                  const EmergencyRequestBanner(),
                  const SizedBox(height: 8),
                ],
                Card(
                  child: Column(
                    children: [
                      ListTile(
                        leading: const Icon(Symbols.badge_rounded),
                        title: Text(t('liso_id')),
                        subtitle: SelectableText(liso.lisoId),
                        trailing: CopyButton(
                          value: liso.lisoId,
                          sensitive: false,
                        ),
                      ),
                      const Divider(height: 1),
                      ListTile(
                        leading: const Icon(Symbols.cloud_done_rounded),
                        title: Text(t('server')),
                        subtitle: Text(
                          acc.serverUrl.orPlaceholder(t('local_only')),
                        ),
                      ),
                      const Divider(height: 1),
                      ListTile(
                        leading: const Icon(Symbols.devices_rounded),
                        title: Text(t('this_device')),
                        subtitle: Text(
                          acc.deviceName.orPlaceholder(acc.platform.wire),
                        ),
                      ),
                    ],
                  ),
                ),
                if (!liso.isLocalOnly) ...[
                  const SizedBox(height: 16),
                  Center(
                    child: Consumer(
                      builder: (context, ref, _) {
                        final syncing = ref.watch(manualSyncProvider);
                        return OutlinedButton.icon(
                          key: const Key('account.sync_now_button'),
                          onPressed: syncing
                              ? null
                              : () => _syncNow(context, ref),
                          icon: Spinning(
                            spinning: syncing,
                            child: const Icon(Symbols.sync_rounded),
                          ),
                          label: Text(syncing ? t('syncing') : t('sync_now')),
                        );
                      },
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Opens the Family page; shows the waiting invites or the family role.
class _FamilyTile extends StatelessWidget {
  const _FamilyTile({
    required this.info,
    this.selected = false,
    this.pane = false,
  });
  final CloudPlanInfo? info;
  final bool selected;
  final bool pane;

  @override
  Widget build(BuildContext context) {
    final family = info?.family;
    final invites = info?.familyInvites ?? 0;
    return SettingsRow(
      tileKey: const Key('account.family'),
      icon: Symbols.family_restroom_rounded,
      badgeColor: SettingsAccent.violet(context),
      title: t('family_title'),
      subtitle: invites > 0
          ? tp('family_invites_waiting', invites)
          : family == null
          ? t('paywall_families_benefit_title')
          : t(
              family.isOrganizer
                  ? 'family_role_organizer'
                  : 'family_role_member',
            ),
      trailing: invites > 0 ? Badge(label: Text('$invites')) : null,
      selected: selected,
      pane: pane,
      onTap: () => context.go(familyLocation(context)),
    );
  }
}
