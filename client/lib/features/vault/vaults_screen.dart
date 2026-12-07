// SPDX-License-Identifier: AGPL-3.0-only
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:liso_contracts/liso_contracts.dart';
import 'package:liso_sdk/liso_sdk.dart';
import 'package:material_ui/material_ui.dart';
import 'package:material_symbols_icons/symbols.dart';

import '../../l10n/l10n.dart';
import '../../state/providers.dart';
import '../../state/vault_repository.dart';
import '../../ui/adaptive_sheet.dart';
import '../../ui/dialogs.dart';
import '../../ui/safety_number.dart';
import '../../ui/snack.dart';
import '../../ui/widgets.dart';
import '../cloud/cloud_plan.dart';
import '../settings/settings_tiles.dart';
import '../../ui/insets.dart';

final pendingInvitesProvider = FutureProvider.autoDispose<List<VerifiedInvite>>(
  (ref) async {
    final liso = ref.watch(lisoOrNullProvider);
    if (liso == null || !liso.isUnlocked || liso.isLocalOnly) return const [];
    ref.watch(vaultRevisionProvider);
    return liso.sharing.pendingInvites();
  },
);

final vaultMembersProvider = FutureProvider.autoDispose
    .family<VaultMembersResponse?, String>((ref, vaultId) async {
      final liso = ref.watch(lisoOrNullProvider);
      if (liso == null || !liso.isUnlocked || liso.isLocalOnly) return null;
      final v = liso.engine.vaultOrNull(vaultId);
      if (v == null || v.localOnly || vaultId == liso.personalVaultId) {
        return null;
      }
      return liso.sharing.members(vaultId);
    });

/// Another member's pinned identity (Liso ID, Safety Number state), pinned on first use. The
/// server only knows members by account id and keys; the Liso ID derived from the identity
/// key is the name a person can recognise (it is what they typed to invite them).
final memberIdentityProvider = FutureProvider.autoDispose
    .family<PinnedIdentity?, String>((ref, accountId) async {
      final liso = ref.watch(lisoOrNullProvider);
      if (liso == null || !liso.isUnlocked || liso.isLocalOnly) return null;
      try {
        return await liso.identities.resolve(accountId);
      } on LisoSdkException {
        return null;
      }
    });

/// Safety Number state of another member's identity key (C6d).
final memberTrustProvider = Provider.autoDispose.family<IdentityTrust?, String>(
  (ref, accountId) => ref.watch(memberIdentityProvider(accountId)).value?.trust,
);

/// Audit C6d (D3): owners/admins whose unverified (first-seen) identity key opened a new key
/// epoch of this shared vault. A signer drops out once their Safety Number is verified, here or
/// anywhere else that verifies the same identity.
final vaultUnverifiedSignersProvider = Provider.autoDispose
    .family<List<String>, String>((ref, vaultId) {
      final signers =
          ref.watch(unverifiedSignersProvider.select((m) => m[vaultId])) ??
          const <String>{};
      return [
        for (final s in signers)
          if (ref.watch(memberTrustProvider(s)) != IdentityTrust.verified) s,
      ]..sort();
    });

/// Non-blocking warning on a shared vault whose new key came from someone not yet verified
/// (C6d), with a shortcut to the Safety Number compare / "Mark as Verified" dialog.
class UnverifiedSignerCallout extends StatelessWidget {
  const UnverifiedSignerCallout({
    super.key,
    required this.name,
    required this.onCompare,
  });

  /// The signer's nickname or Liso ID.
  final String name;
  final VoidCallback onCompare;

  @override
  Widget build(BuildContext context) => SettingsCallout(
    icon: Symbols.gpp_maybe_rounded,
    color: Theme.of(context).colorScheme.error,
    title: t('unverified_signer_title'),
    message: t('unverified_signer_desc', args: {'name': name}),
    action: OutlinedButton.icon(
      key: const Key('vault.unverified_signer.compare'),
      onPressed: onCompare,
      icon: const Icon(Symbols.compare_arrows_rounded, size: 18),
      label: Text(t('compare_safety_number')),
    ),
  );
}

/// How a vault member is shown: their nickname if this account set one, else their full Liso
/// ID (`ABCD-EFGH-…`). Until the identity loads, a short account id stands in.
({String title, String? lisoId}) memberLabel({
  required String accountId,
  String? nickname,
  PinnedIdentity? identity,
}) {
  final lisoId = identity == null ? null : displayLisoId(identity.lisoId);
  final fallback = lisoId ?? _shortId(accountId);
  return nickname == null || nickname.isEmpty
      ? (title: fallback, lisoId: null)
      : (title: nickname, lisoId: fallback);
}

String roleLabel(String wire) => t('role_$wire');

String trustLabel(IdentityTrust trust) => switch (trust) {
  IdentityTrust.verified => t('verified_enrollment'),
  IdentityTrust.unverified => t('unverified_enrollment'),
  IdentityTrust.changed => t('safety_number_changed'),
};

/// Vaults list: create, open, pending invites.
class VaultsScreen extends ConsumerWidget {
  const VaultsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.watch(vaultRevisionProvider);
    final liso = ref.watch(lisoOrNullProvider);
    final repo = ref.watch(vaultRepositoryProvider);
    if (liso == null || repo == null) return const Scaffold();
    final vaults = ref.watch(vaultsProvider);
    final invites =
        ref.watch(pendingInvitesProvider).value ?? const <VerifiedInvite>[];
    final cloudPlan = ref.watch(cloudPlanProvider).value;

    Future<void> run(Future<void> Function() f) async {
      try {
        await f();
      } on Object catch (e) {
        if (context.mounted) showError(context, e);
      }
    }

    return Scaffold(
      appBar: SettingsAppBar(title: t('vaults')),
      floatingActionButton: GradientFab(
        key: const Key('vaults.add'),
        icon: const Icon(Symbols.add_rounded),
        label: Text(t('new_vault')),
        onPressed: () => run(() async {
          // Liso Cloud: at the plan's vault limit, offer the plans before asking for a name
          // (the server refuses the vault anyway; this just saves a step).
          final owned = vaults
              .where((e) => e.$1.role == VaultRole.owner.wire)
              .length;
          if (cloudPlan?.vaultLimitReached(owned) ?? false) {
            openPremiumPaywall(context, PaywallReason.vaults);
            return;
          }
          final n = await textInputDialog(
            context,
            title: t('new_vault'),
            label: t('name'),
            textCapitalization: TextCapitalization.words,
          );
          if (n != null && n.trim().isNotEmpty) {
            await repo.createVault(n.trim());
          }
        }),
      ),
      body: PageBody(
        child: ListView(
          padding: EdgeInsets.only(bottom: bottomInset(context, extra: 96)),
          children: [
            if (invites.isNotEmpty) ...[
              SettingsSectionHeader(t('pending_invites'), topPadding: 12),
              for (final inv in invites) _InviteTile(invite: inv),
            ],
            SettingsSection(
              title: t('vaults'),
              topPadding: invites.isEmpty ? 12 : 24,
              children: [
                for (final (v, name) in vaults)
                  if (ref
                          .watch(vaultUnverifiedSignersProvider(v.vaultId))
                          .isNotEmpty
                      case final unverifiedKey)
                    SettingsRow(
                      icon: v.vaultId == liso.personalVaultId
                          ? Symbols.lock_person_rounded
                          : v.kind == VaultKind.shared.wire
                          ? Symbols.group_rounded
                          : Symbols.inventory_2_rounded,
                      badgeColor: v.kind == VaultKind.shared.wire
                          ? SettingsAccent.blue(context)
                          : null,
                      title: name.isEmpty ? t('vault') : name,
                      subtitle: [
                        roleLabel(v.role),
                        if (v.vaultId == liso.personalVaultId) t('personal'),
                        if (v.localOnly) t('local_only'),
                        if (unverifiedKey) t('unverified_signer_short'),
                      ].join(' · '),
                      trailing: unverifiedKey
                          ? Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  Symbols.gpp_maybe_rounded,
                                  key: Key(
                                    'vaults.unverified_signer.${v.vaultId}',
                                  ),
                                  color: Theme.of(context).colorScheme.error,
                                ),
                                const SizedBox(width: 4),
                                Icon(
                                  Symbols.chevron_right_rounded,
                                  size: 20,
                                  color: Theme.of(context)
                                      .colorScheme
                                      .onSurfaceVariant
                                      .withValues(alpha: 0.6),
                                ),
                              ],
                            )
                          : null,
                      onTap: () => context.go('/settings/vaults/${v.vaultId}'),
                    ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _InviteTile extends ConsumerWidget {
  const _InviteTile({required this.invite});
  final VerifiedInvite invite;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final liso = ref.watch(lisoProvider).requireValue;
    // One action per invite at a time: a double tap, or Accept then Decline, would race two
    // network calls for the same invite.
    Future<void> run(Future<void> Function() f) =>
        runOnce('invite.${invite.invite.vaultId}', () async {
          try {
            await f();
            ref.invalidate(pendingInvitesProvider);
          } on Object catch (e) {
            if (context.mounted) showError(context, e);
          }
        });

    final theme = Theme.of(context);
    return SettingsCallout(
      icon: Symbols.mail_rounded,
      title: t(
        'invite_from',
        args: {'id': displayLisoId(invite.inviter.lisoId)},
      ),
      message: t(
        'role_label',
        args: {'role': roleLabel(invite.invite.role.wire)},
      ),
      action: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            t('safety_number'),
            style: theme.textTheme.labelLarge?.copyWith(
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 4),
          SafetyNumberText(invite.safetyNumber, fontSize: 15),
          const SizedBox(height: 6),
          Text(
            t('safety_number_desc'),
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
              height: 1.35,
            ),
          ),
          const SizedBox(height: 12),
          Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              TextButton(
                onPressed: () => run(
                  () => liso.sharing.declineInvite(invite.invite.vaultId),
                ),
                child: Text(t('decline')),
              ),
              const SizedBox(width: 8),
              FilledButton(
                onPressed: () => run(() => liso.sharing.acceptInvite(invite)),
                child: Text(t('accept')),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// One vault: rename, members (invite, safety numbers, remove, rotate key), leave or delete.
class VaultDetailScreen extends ConsumerWidget {
  const VaultDetailScreen({super.key, required this.vaultId});
  final String vaultId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.watch(vaultRevisionProvider);
    final liso = ref.watch(lisoOrNullProvider);
    final repo = ref.watch(vaultRepositoryProvider);
    if (liso == null || repo == null || !liso.isUnlocked) {
      return const Scaffold();
    }
    final v = liso.engine.vaultOrNull(vaultId);
    final hiddenByTravel =
        liso.travelMode.isEnabled && !liso.travelMode.isVaultSafe(vaultId);
    if (v == null || hiddenByTravel) {
      return Scaffold(
        appBar: const SettingsAppBar(title: ''),
        body: EmptyState(
          icon: Symbols.inventory_2_rounded,
          title: t('not_found'),
        ),
      );
    }
    final name = repo.vaultName(vaultId);
    final personal = vaultId == liso.personalVaultId;
    final owner = v.role == VaultRole.owner.wire;
    final manage = owner || v.role == VaultRole.admin.wire;
    final membersAsync = ref.watch(vaultMembersProvider(vaultId));
    final cloudPlan = ref.watch(cloudPlanProvider).value;
    final unverifiedSigners = personal || v.localOnly
        ? const <String>[]
        : ref.watch(vaultUnverifiedSignersProvider(vaultId));

    Future<void> run(Future<void> Function() f, {bool refresh = true}) async {
      try {
        await f();
        if (refresh) ref.invalidate(vaultMembersProvider(vaultId));
      } on Object catch (e) {
        if (context.mounted) showError(context, e);
      }
    }

    Future<void> invite() async {
      // Liso Cloud: an owner at the plan's member limit (Free: one other person per vault)
      // sees the plans instead of the invite form. The server enforces the same limit.
      if (owner && cloudPlan != null) {
        final others = (membersAsync.value?.members ?? const <MemberInfo>[])
            .where(
              (m) =>
                  m.accountId != liso.accountId &&
                  (m.status == MemberStatus.active ||
                      m.status == MemberStatus.invited),
            )
            .length;
        if (cloudPlan.memberLimitReached(others)) {
          openPremiumPaywall(context, PaywallReason.sharing);
          return;
        }
      }
      final lisoId = await textInputDialog(
        context,
        title: t('invite_member'),
        label: t('liso_id'),
        autocorrect: false,
        enableSuggestions: false,
        monospace: true,
      );
      if (lisoId == null || lisoId.trim().isEmpty || !context.mounted) return;
      final role = await showAdaptiveSheet<VaultRole>(
        context,
        title: t('choose_role'),
        builder: (c) => ListView(
          shrinkWrap: true,
          padding: const EdgeInsets.only(bottom: 12),
          children: [
            for (final r in [
              VaultRole.viewer,
              VaultRole.editor,
              VaultRole.admin,
            ])
              ListTile(
                title: Text(roleLabel(r.wire)),
                onTap: () => Navigator.pop(c, r),
              ),
          ],
        ),
      );
      if (role == null) return;
      await liso.sharing.invite(vaultId, lisoId.trim(), role: role);
      if (context.mounted) {
        showSnack(context, t('invite_sent'), kind: SnackKind.success);
      }
    }

    Future<void> showSafety(String accountId) async {
      final n = await liso.sharing.safetyNumber(accountId);
      final id = await liso.identities.resolve(accountId);
      final trust = id.trust;
      if (!context.mounted) return;
      final verify = await showResponsiveDialog<bool>(
        context,
        builder: (c, isSheet) => AdaptiveDialogSurface(
          isSheet: isSheet,
          title: Text(t('safety_number')),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (trust == IdentityTrust.changed) ...[
                  Text(
                    t('safety_number_changed_desc'),
                    style: TextStyle(color: Theme.of(c).colorScheme.error),
                  ),
                  const SizedBox(height: 12),
                ],
                Text(t('liso_id'), style: Theme.of(c).textTheme.labelLarge),
                SelectableText(displayLisoId(id.lisoId)),
                const SizedBox(height: 12),
                Text(t('safety_number'), style: Theme.of(c).textTheme.labelLarge),
                SafetyNumberText(n),
                const SizedBox(height: 12),
                Text(t('safety_number_desc')),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(c, false),
              child: Text(t('close')),
            ),
            if (trust != IdentityTrust.verified)
              FilledButton(
                key: const Key('safety.mark_verified'),
                onPressed: () => Navigator.pop(c, true),
                child: Text(t('mark_verified')),
              ),
          ],
        ),
      );
      if (verify == true) {
        await liso.sharing.markVerified(accountId);
        ref.read(unverifiedSignersProvider.notifier).resolveSigner(accountId);
        ref.invalidate(memberIdentityProvider(accountId));
      }
    }

    return Scaffold(
      appBar: SettingsAppBar(title: name.isEmpty ? t('vault') : name),
      body: PageBody(
        child: ListView(
          padding: EdgeInsets.only(
            top: 4,
            bottom: bottomInset(context, extra: 40),
          ),
          children: [
            for (final signer in unverifiedSigners)
              UnverifiedSignerCallout(
                key: Key('vault.unverified_signer.$signer'),
                name: memberLabel(
                  accountId: signer,
                  nickname: liso.contacts.nameFor(signer),
                  identity: ref.watch(memberIdentityProvider(signer)).value,
                ).title,
                onCompare: () => run(() => showSafety(signer), refresh: false),
              ),
            if (manage)
              SettingsSection(
                topPadding: 12,
                children: [
                  SettingsRow(
                    icon: Symbols.edit_rounded,
                    title: t('rename'),
                    showChevron: false,
                    onTap: () => run(() async {
                      final n = await textInputDialog(
                        context,
                        title: t('rename'),
                        label: t('name'),
                        initial: name,
                        textCapitalization: TextCapitalization.words,
                      );
                      if (n != null && n.trim().isNotEmpty) {
                        await repo.renameVault(vaultId, n.trim());
                      }
                    }, refresh: false),
                  ),
                ],
              ),
            if (!personal && !v.localOnly) ...[
              SettingsSection(
                title: t('members'),
                children: [
                  ...membersAsync.when(
                    loading: () => [
                      const Padding(
                        padding: EdgeInsets.symmetric(
                          horizontal: 20,
                          vertical: 8,
                        ),
                        child: Skeleton(height: 56, radius: 16),
                      ),
                    ],
                    error: (e, _) => [
                      SettingsNote(
                        describeError(e),
                        color: Theme.of(context).colorScheme.error,
                      ),
                    ],
                    data: (m) => [
                      for (final mem in m?.members ?? const <MemberInfo>[])
                        if (mem.status == MemberStatus.active ||
                            mem.status == MemberStatus.invited)
                          if (memberLabel(
                                accountId: mem.accountId,
                                nickname: liso.contacts.nameFor(mem.accountId),
                                identity: mem.accountId == liso.accountId
                                    ? null
                                    : ref
                                          .watch(
                                            memberIdentityProvider(
                                              mem.accountId,
                                            ),
                                          )
                                          .value,
                              )
                              case final label)
                            SettingsRow(
                              icon: Symbols.person_rounded,
                              showChevron: false,
                              leading: _TrustIcon(
                                trust: mem.accountId == liso.accountId
                                    ? IdentityTrust.verified
                                    : ref.watch(
                                        memberTrustProvider(mem.accountId),
                                      ),
                              ),
                              title: mem.accountId == liso.accountId
                                  ? t('you')
                                  : label.title,
                              subtitle: [
                                if (mem.accountId != liso.accountId)
                                  ?label.lisoId,
                                roleLabel(mem.role.wire),
                                if (mem.status == MemberStatus.invited)
                                  t('invited'),
                                if (mem.accountId != liso.accountId)
                                  if (ref.watch(
                                        memberTrustProvider(mem.accountId),
                                      )
                                      case final tr?)
                                    trustLabel(tr),
                              ].join(' · '),
                              trailing: mem.accountId == liso.accountId
                                  ? null
                                  : PopupMenuButton<String>(
                                      onSelected: (a) => run(() async {
                                        if (a == 'nickname') {
                                          final current =
                                              liso.contacts.nameFor(
                                                mem.accountId,
                                              ) ??
                                              '';
                                          final next = await textInputDialog(
                                            context,
                                            title: t('set_nickname'),
                                            label: t('contact_nickname'),
                                            initial: current,
                                            textCapitalization:
                                                TextCapitalization.words,
                                          );
                                          if (next != null) {
                                            await liso.contacts.set(
                                              mem.accountId,
                                              name: next,
                                            );
                                          }
                                          return;
                                        }
                                        if (a == 'role') {
                                          final role =
                                              await showAdaptiveSheet<VaultRole>(
                                                context,
                                                title: t('choose_role'),
                                                builder: (c) => ListView(
                                                  shrinkWrap: true,
                                                  padding: const EdgeInsets.only(
                                                    bottom: 12,
                                                  ),
                                                  children: [
                                                    for (final r in [
                                                      VaultRole.viewer,
                                                      VaultRole.editor,
                                                      VaultRole.admin,
                                                    ])
                                                      ListTile(
                                                        title: Text(
                                                          roleLabel(r.wire),
                                                        ),
                                                        onTap: () =>
                                                            Navigator.pop(c, r),
                                                      ),
                                                  ],
                                                ),
                                              );
                                          if (role != null) {
                                            await liso.sharing.setRole(
                                              vaultId,
                                              mem.accountId,
                                              role,
                                            );
                                            if (context.mounted) {
                                              showSnack(
                                                context,
                                                t('role_updated'),
                                                kind: SnackKind.success,
                                              );
                                            }
                                          }
                                          return;
                                        }
                                        if (a == 'safety') {
                                          return showSafety(mem.accountId);
                                        }
                                        final ok = await confirmDialog(
                                          context,
                                          title: t('remove_member'),
                                          message: t('remove_member_desc'),
                                          confirmLabel: t('remove'),
                                          destructive: true,
                                        );
                                        if (ok) {
                                          await liso.sharing.removeMember(
                                            vaultId,
                                            mem.accountId,
                                          );
                                        }
                                      }),
                                      itemBuilder: (_) => [
                                        PopupMenuItem(
                                          value: 'nickname',
                                          child: Text(t('set_nickname')),
                                        ),
                                        PopupMenuItem(
                                          value: 'safety',
                                          child: Text(t('safety_number')),
                                        ),
                                        if (manage &&
                                            mem.role != VaultRole.owner)
                                          PopupMenuItem(
                                            value: 'role',
                                            child: Text(t('change_role')),
                                          ),
                                        if (manage &&
                                            mem.role != VaultRole.owner)
                                          PopupMenuItem(
                                            value: 'remove',
                                            child: Text(t('remove_member')),
                                          ),
                                      ],
                                    ),
                            ),
                    ],
                  ),
                  if (manage) ...[
                    SettingsRow(
                      tileKey: const Key('vault.invite'),
                      icon: Symbols.person_add_rounded,
                      title: t('invite_member'),
                      showChevron: false,
                      onTap: () => run(invite),
                    ),
                    SettingsRow(
                      icon: Symbols.key_rounded,
                      badgeColor: SettingsAccent.amber(context),
                      title: t('rotate_vault_key'),
                      subtitle: t('rotate_vault_key_desc'),
                      showChevron: false,
                      onTap: () => run(() async {
                        final ok = await confirmDialog(
                          context,
                          title: t('rotate_vault_key'),
                          message: t('rotate_vault_key_desc'),
                          confirmLabel: t('continue'),
                        );
                        if (ok) await liso.sharing.rotateKey(vaultId);
                      }),
                    ),
                  ],
                ],
              ),
            ],
            if (!personal) ...[
              SettingsSection(
                title: t('danger_zone'),
                children: [
                  if (owner)
                    SettingsRow(
                      icon: Symbols.delete_forever_rounded,
                      badgeColor: SettingsAccent.rose(context),
                      titleColor: Theme.of(context).colorScheme.error,
                      title: t('delete_vault'),
                      showChevron: false,
                      onTap: () => run(() async {
                        final ok = await confirmDialog(
                          context,
                          title: t('delete_vault'),
                          message: t('delete_vault_desc'),
                          confirmLabel: t('delete'),
                          destructive: true,
                        );
                        if (!ok) return;
                        await repo.deleteVault(vaultId);
                        if (context.mounted) context.go('/settings/vaults');
                      }, refresh: false),
                    )
                  else
                    SettingsRow(
                      icon: Symbols.exit_to_app_rounded,
                      badgeColor: SettingsAccent.rose(context),
                      title: t('leave_vault'),
                      showChevron: false,
                      onTap: () => run(() async {
                        final ok = await confirmDialog(
                          context,
                          title: t('leave_vault'),
                          message: t('leave_vault_desc'),
                          confirmLabel: t('leave_vault'),
                          destructive: true,
                        );
                        if (!ok) return;
                        await liso.sharing.leave(vaultId);
                        if (context.mounted) context.go('/settings/vaults');
                      }, refresh: false),
                    ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }
}

String _shortId(String id) => id.length > 8 ? '${id.substring(0, 8)}…' : id;

class _TrustIcon extends StatelessWidget {
  const _TrustIcon({required this.trust});
  final IdentityTrust? trust;

  @override
  Widget build(BuildContext context) {
    return switch (trust) {
      IdentityTrust.verified => SettingsIconBadge(
        icon: Symbols.verified_user_rounded,
        color: SettingsAccent.emerald(context),
      ),
      IdentityTrust.changed => SettingsIconBadge(
        icon: Symbols.gpp_bad_rounded,
        color: Theme.of(context).colorScheme.error,
      ),
      _ => SettingsIconBadge(
        icon: Symbols.person_rounded,
        color: SettingsAccent.slate(context),
      ),
    };
  }
}
