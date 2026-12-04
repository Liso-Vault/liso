// SPDX-License-Identifier: AGPL-3.0-only
// Emergency access, view only (Bitwarden-style): trusted contacts who may read and export this
// account's vaults after a wait, and the accounts that named this one. See the SDK's
// EmergencyAccessService and crypto-spec §15.9.
import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:liso_contracts/liso_contracts.dart';
import 'package:liso_sdk/liso_sdk.dart';
import 'package:material_ui/material_ui.dart';
import 'package:material_symbols_icons/symbols.dart';

import '../../core/file_io.dart';
import '../../l10n/l10n.dart';
import '../../state/providers.dart';
import '../../state/vault_repository.dart';
import '../../ui/dialogs.dart';
import '../../ui/humane_time.dart';
import '../../ui/safety_number.dart';
import '../../ui/snack.dart';
import '../../ui/widgets.dart';
import '../cloud/cloud_plan.dart';
import '../shell/adaptive_shell.dart';
import '../vault/field_views.dart';

/// Width from which the page shows trusted contacts and "granted to me" side by side.
const double emergencyTwoColumnWidth = 840;

/// Where the page lives: under Settings on phones, under Account on wider screens.
String emergencyLocation(BuildContext context, {String? grantId}) {
  final base = isPhoneLayout(context)
      ? '/settings/emergency'
      : '/account/emergency';
  return grantId == null ? base : '$base/$grantId';
}

/// Runs [load]; on a transient network failure waits [delay] and tries once more. A reload
/// right after an action (for example Confirm Contact) used to surface a one-off connection
/// drop as "check your internet connection" while a manual retry worked.
Future<T> retryOnNetworkError<T>(
  Future<T> Function() load, {
  Duration delay = const Duration(milliseconds: 700),
}) async {
  try {
    return await load();
  } on LisoNetworkException {
    await Future<void>.delayed(delay);
    return load();
  }
}

/// [grants] with [updated] in place of the grant with the same id (appended when new).
List<EmergencyGrant> replaceGrant(
  List<EmergencyGrant> grants,
  EmergencyGrant updated,
) {
  final i = grants.indexWhere((g) => g.grantId == updated.grantId);
  if (i < 0) return [...grants, updated];
  return [...grants]..[i] = updated;
}

/// Grants where this account is the grantor. Loading them also uploads keys the server is
/// missing (vaults created or keys rotated since), so contacts stay current.
class EmergencyContacts extends AsyncNotifier<List<EmergencyGrant>> {
  @override
  Future<List<EmergencyGrant>> build() async {
    final liso = ref.watch(lisoOrNullProvider);
    if (liso == null || !liso.isUnlocked || liso.isLocalOnly) return const [];
    final grants = await retryOnNetworkError(liso.emergency.contacts);
    unawaited(
      liso.emergency.syncKeys(grants: grants).then((_) {}, onError: (_) {}),
    );
    return grants;
  }

  /// Shows [updated] (the server's answer to an action) at once, without waiting for a reload.
  void put(EmergencyGrant updated) {
    final current = state.value;
    if (current == null) return;
    state = AsyncData(replaceGrant(current, updated));
  }

  /// Confirms an accepted contact (seals the vault keys to them) and shows the confirmed
  /// grant the server returned.
  Future<EmergencyGrant> confirm(EmergencyGrant grant) async {
    final liso = ref.read(lisoProvider).requireValue;
    final out = await liso.emergency.confirm(grant);
    if (ref.mounted) put(out);
    return out;
  }
}

final emergencyContactsProvider =
    AsyncNotifierProvider.autoDispose<EmergencyContacts, List<EmergencyGrant>>(
      EmergencyContacts.new,
      retry: (_, _) => null,
    );

/// Grants where this account is the trusted contact.
final emergencyGrantedProvider =
    FutureProvider.autoDispose<List<EmergencyGrant>>((ref) async {
      final liso = ref.watch(lisoOrNullProvider);
      if (liso == null || !liso.isUnlocked || liso.isLocalOnly) return const [];
      return retryOnNetworkError(liso.emergency.granted);
    }, retry: (_, _) => null);

/// The pinned identity (Liso ID, trust) of the other side of a grant.
final emergencyIdentityProvider = FutureProvider.autoDispose
    .family<PinnedIdentity?, String>((ref, accountId) async {
      final liso = ref.watch(lisoOrNullProvider);
      if (liso == null || !liso.isUnlocked || liso.isLocalOnly) return null;
      try {
        return await liso.emergency.identity(accountId);
      } on LisoSdkException {
        return null;
      }
    });

/// Open requests from trusted contacts (for the grantor's banner).
final emergencyOpenRequestsProvider =
    Provider.autoDispose<List<EmergencyGrant>>(
      (ref) => [
        for (final g
            in ref.watch(emergencyContactsProvider).value ??
                const <EmergencyGrant>[])
          if (g.status == EmergencyStatus.recoveryRequested) g,
      ],
    );

String _date(int ms) => humaneDate(DateTime.fromMillisecondsSinceEpoch(ms));

void _refresh(WidgetRef ref) => ref
  ..invalidate(emergencyContactsProvider)
  ..invalidate(emergencyGrantedProvider);

Future<void> _guard(
  BuildContext context,
  WidgetRef ref,
  Future<void> Function() f,
) async {
  try {
    await f();
  } on Object catch (e) {
    if (!context.mounted) return;
    final reason = paywallReasonFor(e);
    if (reason != null) {
      openPremiumPaywall(context, reason);
    } else {
      showError(context, e);
    }
  } finally {
    _refresh(ref);
  }
}

/// Shows the Safety Number with [accountId]; true when the user confirms it matches (the
/// identity is then marked verified).
Future<bool> _compareSafetyNumber(
  BuildContext context,
  Liso liso,
  String accountId, {
  required String message,
  required String confirmLabel,
}) async {
  final n = await liso.emergency.safetyNumber(accountId);
  final id = await liso.emergency.identity(accountId);
  if (!context.mounted) return false;
  final ok = await showDialog<bool>(
    context: context,
    builder: (c) => AlertDialog(
      title: Text(t('safety_number')),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (id.trust == IdentityTrust.changed) ...[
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
          Text(message),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(c, false),
          child: Text(t('cancel')),
        ),
        FilledButton(
          key: const Key('emergency.safety_confirm'),
          onPressed: () => Navigator.pop(c, true),
          child: Text(confirmLabel),
        ),
      ],
    ),
  );
  if (ok != true) return false;
  await liso.emergency.markVerified(accountId);
  return true;
}

/// Asks for a wait period of 1–30 days.
Future<int?> _pickWaitDays(BuildContext context, {int initial = 7}) =>
    showDialog<int>(
      context: context,
      builder: (c) => SimpleDialog(
        title: Text(t('emergency_wait_period')),
        children: [
          for (final d in const [1, 2, 3, 5, 7, 14, 21, 30])
            SimpleDialogOption(
              onPressed: () => Navigator.pop(c, d),
              child: Row(
                children: [
                  Expanded(child: Text(tp('emergency_wait_days', d))),
                  if (d == initial) const Icon(Symbols.check_rounded),
                ],
              ),
            ),
        ],
      ),
    );

/// `/account/emergency` (wide) or `/settings/emergency` (phone).
class EmergencyAccessScreen extends ConsumerWidget {
  const EmergencyAccessScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final liso = ref.watch(lisoOrNullProvider);
    if (liso == null || !liso.isUnlocked) return const Scaffold();
    if (liso.isLocalOnly) {
      return Scaffold(
        appBar: AppBar(title: Text(t('emergency_access'))),
        body: EmptyState(
          icon: Symbols.emergency_home_rounded,
          title: t('emergency_access'),
          message: t('emergency_server_only'),
        ),
      );
    }
    final intro = Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
      child: Text(
        t('emergency_access_desc'),
        style: Theme.of(context).textTheme.bodyMedium
            ?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant),
      ),
    );
    return Scaffold(
      appBar: AppBar(
        title: Text(t('emergency_access')),
        actions: [
          IconButton(
            tooltip: t('emergency_refresh'),
            icon: const Icon(Symbols.refresh_rounded),
            onPressed: () => _refresh(ref),
          ),
          if (!isPhoneLayout(context)) const ShellActions(),
        ],
      ),
      body: LayoutBuilder(
        builder: (context, box) {
          if (box.maxWidth >= emergencyTwoColumnWidth) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                intro,
                Expanded(
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        child: ListView(children: const [_ContactsSection()]),
                      ),
                      const VerticalDivider(width: 1),
                      Expanded(
                        child: ListView(children: const [_GrantedSection()]),
                      ),
                    ],
                  ),
                ),
              ],
            );
          }
          return PageBody(
            child: RefreshIndicator(
              onRefresh: () async {
                _refresh(ref);
                await ref.read(emergencyContactsProvider.future);
              },
              child: ListView(
                children: [
                  intro,
                  const _ContactsSection(),
                  const SizedBox(height: 16),
                  const _GrantedSection(),
                  const SizedBox(height: 32),
                ],
              ),
            ),
          );
        },
      ),
    );
  }
}

class _ContactsSection extends ConsumerWidget {
  const _ContactsSection();

  Future<void> _add(BuildContext context, WidgetRef ref, Liso liso) async {
    final lisoId = await textInputDialog(
      context,
      title: t('emergency_add_contact'),
      label: t('liso_id'),
      confirmLabel: t('continue'),
      autocorrect: false,
      enableSuggestions: false,
      monospace: true,
    );
    if (lisoId == null || lisoId.trim().isEmpty || !context.mounted) return;
    final days = await _pickWaitDays(context);
    if (days == null || !context.mounted) return;
    await _guard(context, ref, () async {
      await liso.emergency.invite(lisoId.trim(), waitDays: days);
      if (context.mounted) {
        showSnack(context, t('emergency_invite_sent'), kind: SnackKind.success);
      }
    });
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final liso = ref.watch(lisoProvider).requireValue;
    final premium = ref.watch(premiumProvider);
    final async = ref.watch(emergencyContactsProvider);
    final grants = async.value ?? const <EmergencyGrant>[];
    final full = grants.length >= EmergencyLimits.maxContacts;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SectionTitle(
          '${t('emergency_trusted_contacts')} '
          '(${grants.length}/${EmergencyLimits.maxContacts})',
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Text(
            t('emergency_trusted_contacts_desc'),
            style: Theme.of(context).textTheme.bodySmall,
          ),
        ),
        const SizedBox(height: 8),
        if (!premium)
          Card(
            key: const Key('emergency.locked'),
            margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
            child: ListTile(
              leading: const Icon(Symbols.lock_rounded),
              title: Text(t('paywall_reason_emergency')),
              subtitle: Text(t('emergency_premium_desc')),
              trailing: FilledButton(
                key: const Key('emergency.see_plans'),
                onPressed: () =>
                    openPremiumPaywall(context, PaywallReason.emergency),
                child: Text(t('see_plans')),
              ),
            ),
          ),
        if (async.isLoading && !async.hasValue)
          const Padding(
            padding: EdgeInsets.all(24),
            child: Center(child: CircularProgressIndicator()),
          )
        else ...[
          if (async.hasError)
            ListTile(
              leading: const Icon(Symbols.error_rounded),
              title: Text(describeError(async.error!)),
              trailing: TextButton(
                onPressed: () => _refresh(ref),
                child: Text(t('retry')),
              ),
            ),
          // A failed reload keeps the last known list (including a grant an action just
          // updated) under the error instead of hiding it.
          for (final g in grants) _ContactTile(grant: g),
        ],
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
          child: Align(
            alignment: AlignmentDirectional.centerStart,
            child: FilledButton.tonalIcon(
              key: const Key('emergency.add'),
              icon: const Icon(Symbols.person_add_rounded),
              label: Text(t('emergency_add_contact')),
              onPressed: full || async.hasError
                  ? null
                  : () => premium
                        ? _add(context, ref, liso)
                        : openPremiumPaywall(context, PaywallReason.emergency),
            ),
          ),
        ),
      ],
    );
  }
}

String _statusLabel(EmergencyGrant g) => switch (g.status) {
  EmergencyStatus.invited => t('emergency_status_invited'),
  EmergencyStatus.accepted => t('emergency_status_accepted'),
  EmergencyStatus.confirmed => t('emergency_status_confirmed'),
  EmergencyStatus.recoveryRequested => t(
    'emergency_status_requested',
    args: {'date': _date(g.releaseAt ?? 0)},
  ),
  EmergencyStatus.recoveryApproved => t('emergency_status_approved'),
};

class _ContactTile extends ConsumerWidget {
  const _ContactTile({required this.grant});
  final EmergencyGrant grant;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.watch(vaultRevisionProvider);
    final liso = ref.watch(lisoProvider).requireValue;
    final id = ref.watch(emergencyIdentityProvider(grant.granteeAccountId));
    final lisoIdText = id.value == null
        ? (grant.granteeAccountId.length > 8
              ? grant.granteeAccountId.substring(0, 8)
              : grant.granteeAccountId)
        : displayLisoId(id.value!.lisoId);
    final nick = liso.contacts.nameFor(grant.granteeAccountId);
    final name = nick == null ? lisoIdText : '$nick ($lisoIdText)';
    final theme = Theme.of(context);
    final requested = grant.status == EmergencyStatus.recoveryRequested;

    Future<void> setNickname() async {
      final next = await textInputDialog(
        context,
        title: t('set_nickname'),
        label: t('contact_nickname'),
        initial: nick ?? '',
        textCapitalization: TextCapitalization.words,
      );
      if (next != null) {
        await liso.contacts.set(
          grant.granteeAccountId,
          name: next,
          lisoId: id.value?.lisoId,
        );
      }
    }

    Future<void> confirm() async {
      final ok = await _compareSafetyNumber(
        context,
        liso,
        grant.granteeAccountId,
        message: t('emergency_confirm_desc'),
        confirmLabel: t('emergency_confirm'),
      );
      if (!ok || !context.mounted) return;
      await _guard(context, ref, () async {
        await ref.read(emergencyContactsProvider.notifier).confirm(grant);
        if (context.mounted) {
          showSnack(context, t('emergency_confirmed'), kind: SnackKind.success);
        }
      });
    }

    Future<void> remove() async {
      final used = grant.status == EmergencyStatus.recoveryApproved;
      final ok = await confirmDialog(
        context,
        title: t('emergency_remove_contact'),
        message: t('emergency_remove_contact_desc'),
        confirmLabel: t('remove'),
        destructive: true,
      );
      if (!ok || !context.mounted) return;
      await _guard(context, ref, () => liso.emergency.revoke(grant.grantId));
      if (!used || !context.mounted) return;
      final rotate = await confirmDialog(
        context,
        title: t('emergency_rotate_title'),
        message: t('emergency_rotate_desc'),
        confirmLabel: t('emergency_rotate'),
      );
      if (!rotate || !context.mounted) return;
      await _guard(context, ref, () async {
        final failed = await liso.emergency.rotateOwnedVaults();
        if (!context.mounted) return;
        showSnack(
          context,
          failed.isEmpty
              ? t('emergency_rotated')
              : t('emergency_rotate_partial'),
          kind: failed.isEmpty ? SnackKind.success : SnackKind.error,
        );
      });
    }

    Future<void> reject() async {
      final ok = await confirmDialog(
        context,
        title: t('emergency_reject'),
        message: t('emergency_reject_desc'),
        confirmLabel: t('emergency_reject'),
        destructive: true,
      );
      if (ok && context.mounted) {
        await _guard(context, ref, () => liso.emergency.reject(grant.grantId));
      }
    }

    Future<void> approve() async {
      final ok = await confirmDialog(
        context,
        title: t('emergency_approve'),
        message: t('emergency_approve_desc'),
        confirmLabel: t('emergency_approve'),
      );
      if (ok && context.mounted) {
        await _guard(context, ref, () => liso.emergency.approve(grant.grantId));
      }
    }

    Future<void> changeWait() async {
      final d = await _pickWaitDays(context, initial: grant.waitDays);
      if (d != null && context.mounted) {
        await _guard(
          context,
          ref,
          () => liso.emergency.setWaitDays(grant.grantId, d),
        );
      }
    }

    return Card(
      key: Key('emergency.contact.${grant.grantId}'),
      margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
      color: requested ? theme.colorScheme.errorContainer : null,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 4, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Icon(Symbols.person_rounded),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(name, style: theme.textTheme.titleSmall),
                      Text(
                        '${_statusLabel(grant)} · '
                        '${tp('emergency_wait_days', grant.waitDays)}',
                        style: theme.textTheme.bodySmall,
                      ),
                    ],
                  ),
                ),
                PopupMenuButton<String>(
                  tooltip: t('more_options'),
                  onSelected: (a) => switch (a) {
                    'nickname' => setNickname(),
                    'wait' => changeWait(),
                    'safety' => _compareSafetyNumber(
                      context,
                      liso,
                      grant.granteeAccountId,
                      message: t('safety_number_desc'),
                      confirmLabel: t('mark_verified'),
                    ).then((_) => _refresh(ref)),
                    _ => remove(),
                  },
                  itemBuilder: (_) => [
                    PopupMenuItem(
                      value: 'nickname',
                      child: Text(t('set_nickname')),
                    ),
                    PopupMenuItem(
                      value: 'wait',
                      child: Text(t('emergency_change_wait')),
                    ),
                    PopupMenuItem(
                      value: 'safety',
                      child: Text(t('safety_number')),
                    ),
                    PopupMenuItem(
                      value: 'remove',
                      child: Text(t('emergency_remove_contact')),
                    ),
                  ],
                ),
              ],
            ),
            if (requested) ...[
              const SizedBox(height: 8),
              Padding(
                padding: const EdgeInsetsDirectional.only(end: 12),
                child: Text(
                  t(
                    'emergency_request_banner',
                    args: {'date': _date(grant.releaseAt ?? 0)},
                  ),
                ),
              ),
            ],
            if (grant.status == EmergencyStatus.accepted ||
                requested ||
                grant.status == EmergencyStatus.recoveryApproved) ...[
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                children: [
                  if (grant.status == EmergencyStatus.accepted)
                    FilledButton(
                      key: const Key('emergency.confirm'),
                      onPressed: confirm,
                      child: Text(t('emergency_confirm')),
                    ),
                  if (requested)
                    FilledButton(
                      key: const Key('emergency.reject'),
                      onPressed: reject,
                      child: Text(t('emergency_reject')),
                    ),
                  if (requested)
                    OutlinedButton(
                      key: const Key('emergency.approve'),
                      onPressed: approve,
                      child: Text(t('emergency_approve')),
                    ),
                  if (grant.status == EmergencyStatus.recoveryApproved)
                    OutlinedButton(
                      key: const Key('emergency.stop'),
                      onPressed: reject,
                      child: Text(t('emergency_stop_access')),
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

class _GrantedSection extends ConsumerWidget {
  const _GrantedSection();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final async = ref.watch(emergencyGrantedProvider);
    final grants = async.value ?? const <EmergencyGrant>[];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SectionTitle(t('emergency_granted_to_me')),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Text(
            t('emergency_granted_to_me_desc'),
            style: Theme.of(context).textTheme.bodySmall,
          ),
        ),
        const SizedBox(height: 8),
        if (async.isLoading && !async.hasValue)
          const Padding(
            padding: EdgeInsets.all(24),
            child: Center(child: CircularProgressIndicator()),
          )
        else if (async.hasError)
          ListTile(
            leading: const Icon(Symbols.error_rounded),
            title: Text(describeError(async.error!)),
          )
        else if (grants.isEmpty)
          ListTile(
            key: const Key('emergency.granted_empty'),
            leading: const Icon(Symbols.shield_person_rounded),
            title: Text(t('emergency_granted_empty')),
          )
        else
          for (final g in grants) _GrantedTile(grant: g),
      ],
    );
  }
}

class _GrantedTile extends ConsumerWidget {
  const _GrantedTile({required this.grant});
  final EmergencyGrant grant;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.watch(vaultRevisionProvider);
    final liso = ref.watch(lisoProvider).requireValue;
    final id = ref.watch(emergencyIdentityProvider(grant.grantorAccountId));
    final lisoIdText = id.value == null
        ? (grant.grantorAccountId.length > 8
              ? grant.grantorAccountId.substring(0, 8)
              : grant.grantorAccountId)
        : displayLisoId(id.value!.lisoId);
    final nick = liso.contacts.nameFor(grant.grantorAccountId);
    final name = nick == null ? lisoIdText : '$nick ($lisoIdText)';
    final theme = Theme.of(context);

    Future<void> accept() async {
      final ok = await _compareSafetyNumber(
        context,
        liso,
        grant.grantorAccountId,
        message: t('emergency_accept_desc'),
        confirmLabel: t('accept'),
      );
      if (ok && context.mounted) {
        await _guard(context, ref, () => liso.emergency.accept(grant.grantId));
      }
    }

    Future<void> request() async {
      final ok = await confirmDialog(
        context,
        title: t('emergency_request_access'),
        message: tp('emergency_request_access_desc', grant.waitDays),
        confirmLabel: t('emergency_request_access'),
      );
      if (ok && context.mounted) {
        await _guard(context, ref, () => liso.emergency.request(grant.grantId));
      }
    }

    Future<void> leave() async {
      final ok = await confirmDialog(
        context,
        title: t('emergency_leave'),
        message: t('emergency_leave_desc'),
        confirmLabel: t('emergency_leave'),
        destructive: true,
      );
      if (ok && context.mounted) {
        await _guard(context, ref, () => liso.emergency.leave(grant.grantId));
      }
    }

    final String status = switch (grant.status) {
      EmergencyStatus.invited => t('emergency_granted_status_invited'),
      EmergencyStatus.accepted => t('emergency_granted_status_accepted'),
      EmergencyStatus.confirmed => t('emergency_granted_status_confirmed'),
      EmergencyStatus.recoveryRequested => t(
        'emergency_granted_status_requested',
        args: {'date': _date(grant.releaseAt ?? 0)},
      ),
      EmergencyStatus.recoveryApproved => t('emergency_status_approved'),
    };

    return Card(
      key: Key('emergency.granted.${grant.grantId}'),
      margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 4, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Icon(Symbols.shield_person_rounded),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(name, style: theme.textTheme.titleSmall),
                      Text(status, style: theme.textTheme.bodySmall),
                    ],
                  ),
                ),
                IconButton(
                  tooltip: t('emergency_leave'),
                  icon: const Icon(Symbols.logout_rounded),
                  onPressed: leave,
                ),
              ],
            ),
            if (grant.status == EmergencyStatus.invited ||
                grant.status == EmergencyStatus.confirmed ||
                grant.status == EmergencyStatus.recoveryApproved) ...[
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                children: [
                  if (grant.status == EmergencyStatus.invited)
                    FilledButton(
                      key: const Key('emergency.accept'),
                      onPressed: accept,
                      child: Text(t('accept')),
                    ),
                  if (grant.status == EmergencyStatus.confirmed)
                    FilledButton(
                      key: const Key('emergency.request'),
                      onPressed: request,
                      child: Text(t('emergency_request_access')),
                    ),
                  if (grant.status == EmergencyStatus.recoveryApproved)
                    FilledButton.icon(
                      key: const Key('emergency.open'),
                      icon: const Icon(Symbols.lock_open_rounded),
                      label: Text(t('emergency_open_vaults')),
                      onPressed: () => context.go(
                        emergencyLocation(context, grantId: grant.grantId),
                      ),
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

// ---------------------------------------------------------------------- read-only viewer

/// The grantor's vaults, decrypted in memory for a released grant. Never stored.
final emergencySnapshotProvider = FutureProvider.autoDispose
    .family<EmergencySnapshot, String>((ref, grantId) async {
      final liso = ref.watch(lisoProvider).requireValue;
      final grants = await liso.emergency.granted();
      final grant = grants.where((g) => g.grantId == grantId).firstOrNull;
      if (grant == null) throw const LisoStateException('grant not found');
      return liso.emergency.open(grant);
    }, retry: (_, _) => null);

/// Read-only view of a grantor's vaults: browse, copy and export. There is no edit, delete or
/// create action anywhere on this page, and the data never enters this account's vaults.
class EmergencyVaultViewer extends ConsumerWidget {
  const EmergencyVaultViewer({super.key, required this.grantId});
  final String grantId;

  Future<void> _export(
    BuildContext context,
    WidgetRef ref,
    EmergencySnapshot snap,
  ) async {
    final pass = await textInputDialog(
      context,
      title: t('backup_passphrase'),
      obscure: true,
      confirmLabel: t('export'),
    );
    if (pass == null || !context.mounted) return;
    if (pass.length < 8) {
      showSnack(
        context,
        t('password_too_short', args: {'min': '8'}),
        kind: SnackKind.error,
      );
      return;
    }
    try {
      final liso = ref.read(lisoProvider).requireValue;
      final bytes = await liso.exports.encryptBundleAsync(
        snap.toExportBundle(),
        pass,
      );
      final stamp = DateTime.now().toIso8601String().substring(0, 10);
      if (await saveBytes('liso-emergency-$stamp.liso', bytes) &&
          context.mounted) {
        showSnack(context, t('export_successful'), kind: SnackKind.success);
      }
    } on Object catch (e) {
      if (context.mounted) showError(context, e);
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final async = ref.watch(emergencySnapshotProvider(grantId));
    final snap = async.value;
    return Scaffold(
      appBar: AppBar(
        title: Text(t('emergency_viewer_title')),
        actions: [
          if (snap != null)
            IconButton(
              key: const Key('emergency.export'),
              tooltip: t('export'),
              icon: const Icon(Symbols.file_upload_rounded),
              onPressed: () => _export(context, ref, snap),
            ),
        ],
      ),
      body: async.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (e, _) => EmptyState(
          icon: Symbols.lock_rounded,
          title: t('emergency_viewer_unavailable'),
          message: describeError(e),
        ),
        data: (s) => PageBody(
          child: ListView(
            children: [
              Card(
                margin: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                child: ListTile(
                  leading: const Icon(Symbols.visibility_rounded),
                  title: Text(
                    t(
                      'emergency_viewer_banner',
                      args: {'id': displayLisoId(s.grantor.lisoId)},
                    ),
                  ),
                  subtitle: Text(t('emergency_viewer_read_only')),
                ),
              ),
              for (final v in s.vaults) ...[
                SectionTitle(v.name ?? t('vault')),
                if (v.items.isEmpty)
                  ListTile(title: Text(t('no_items')))
                else
                  for (final i in v.items)
                    ListTile(
                      leading: const Icon(Symbols.key_rounded),
                      title: Text(i.title),
                      trailing: const Icon(Symbols.chevron_right_rounded),
                      onTap: () => Navigator.of(context).push(
                        MaterialPageRoute<void>(
                          builder: (_) => _ReadOnlyItemScreen(item: i),
                        ),
                      ),
                    ),
                if (v.unreadable > 0)
                  ListTile(
                    leading: const Icon(Symbols.warning_rounded),
                    title: Text(
                      tp('emergency_unreadable_records', v.unreadable),
                    ),
                  ),
              ],
              const SizedBox(height: 32),
            ],
          ),
        ),
      ),
    );
  }
}

/// One of the grantor's items, fields only: copy and reveal, nothing else.
class _ReadOnlyItemScreen extends ConsumerWidget {
  const _ReadOnlyItemScreen({required this.item});
  final ItemRecord item;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tmpl = ref
        .watch(vaultRepositoryProvider)
        ?.template(item.template.templateId);
    final fields = [
      for (final f in item.fields)
        if (!fieldIsEmpty(f)) f,
    ];
    return Scaffold(
      appBar: AppBar(title: Text(item.title)),
      body: PageBody(
        child: ListView(
          children: [
            const SizedBox(height: 8),
            if (fields.isNotEmpty)
              FieldGroup(
                children: [
                  for (final f in fields) FieldView(field: f, template: tmpl),
                ],
              ),
            if (item.notes.isNotEmpty) ...[
              SectionTitle(t('notes')),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: SelectableText(item.notes),
              ),
            ],
            const SizedBox(height: 32),
          ],
        ),
      ),
    );
  }
}

/// A note on the vault list when a trusted contact asked for emergency access, so the
/// grantor can reject it before the wait ends.
class EmergencyRequestBanner extends ConsumerWidget {
  const EmergencyRequestBanner({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final open = ref.watch(emergencyOpenRequestsProvider);
    if (open.isEmpty) return const SizedBox(width: double.infinity);
    final c = Theme.of(context).colorScheme;
    final first = open.first;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
      child: Material(
        key: const Key('emergency_request_banner'),
        color: c.errorContainer,
        borderRadius: BorderRadius.circular(20),
        child: InkWell(
          borderRadius: BorderRadius.circular(20),
          onTap: () => context.go(emergencyLocation(context)),
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Row(
              children: [
                Icon(Symbols.emergency_home_rounded, color: c.onErrorContainer),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    t(
                      'emergency_request_banner',
                      args: {'date': _date(first.releaseAt ?? 0)},
                    ),
                    style: TextStyle(color: c.onErrorContainer),
                  ),
                ),
                Icon(Symbols.chevron_right_rounded, color: c.onErrorContainer),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
