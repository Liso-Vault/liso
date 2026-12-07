// SPDX-License-Identifier: AGPL-3.0-only
// Liso Families (Liso Cloud only): the organizer invites up to five people (by Liso ID or with
// a code they share; Liso keeps no emails), members accept here, the organizer removes members
// or ends the family, members leave. Optionally the organizer creates a shared "Family" vault
// with the normal sharing flow (Safety Numbers included). Only HTTP calls to the hosted
// server's /cloud/v1/family/* routes: the open client never imports closed cloud code.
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
import '../../ui/humane_time.dart' show formatCount;
import '../../ui/display_text.dart';
import '../../ui/snack.dart';
import '../../ui/widgets.dart';
import '../settings/settings_tiles.dart';
import 'billing.dart';
import 'cloud_plan.dart';
import 'paywall_widgets.dart';
import '../../ui/insets.dart';

/// Width from which the Family page shows the family beside the actions.
const double familyTwoColumnWidth = 860;

DateTime? _at(Object? v) =>
    v is num ? DateTime.fromMillisecondsSinceEpoch(v.toInt()) : null;

String? _str(Object? v) => v is String ? v : null;

class FamilyMember {
  const FamilyMember({
    required this.accountId,
    required this.role,
    this.lisoId,
    this.joinedAt,
  });
  factory FamilyMember.fromJson(Map<Object?, Object?> j) => FamilyMember(
    accountId: _str(j['account_id']) ?? '',
    lisoId: _str(j['liso_id']),
    role: j['role'] == 'organizer' ? 'organizer' : 'member',
    joinedAt: _at(j['joined_at']),
  );
  final String accountId;
  final String? lisoId;
  final String role;
  final DateTime? joinedAt;
  bool get isOrganizer => role == 'organizer';
}

/// A pending invite the organizer sent (Liso ID invites name the invitee; code invites don't).
class FamilyInvite {
  const FamilyInvite({
    required this.inviteId,
    this.inviteeLisoId,
    this.expiresAt,
  });
  factory FamilyInvite.fromJson(Map<Object?, Object?> j) => FamilyInvite(
    inviteId: _str(j['invite_id']) ?? '',
    inviteeLisoId: _str(j['invitee_liso_id']),
    expiresAt: _at(j['expires_at']),
  );
  final String inviteId;
  final String? inviteeLisoId;
  final DateTime? expiresAt;
}

/// An invite sent to this account's Liso ID.
class FamilyInviteForMe {
  const FamilyInviteForMe({required this.inviteId, this.organizerLisoId});
  factory FamilyInviteForMe.fromJson(Map<Object?, Object?> j) =>
      FamilyInviteForMe(
        inviteId: _str(j['invite_id']) ?? '',
        organizerLisoId: _str(j['organizer_liso_id']),
      );
  final String inviteId;
  final String? organizerLisoId;
}

class FamilyGroup {
  const FamilyGroup({
    required this.role,
    required this.active,
    required this.maxAccounts,
    required this.seatsUsed,
    required this.members,
    required this.invites,
    this.organizerLisoId,
  });
  factory FamilyGroup.fromJson(Map<Object?, Object?> j) {
    final organizer = j['organizer'];
    List<Map<Object?, Object?>> list(Object? v) => [
      if (v is List)
        for (final x in v)
          if (x is Map) x,
    ];
    return FamilyGroup(
      role: j['role'] == 'organizer' ? 'organizer' : 'member',
      active: j['active'] == true,
      organizerLisoId: organizer is Map ? _str(organizer['liso_id']) : null,
      maxAccounts: j['max_accounts'] is num
          ? (j['max_accounts']! as num).toInt()
          : 6,
      seatsUsed: j['seats_used'] is num ? (j['seats_used']! as num).toInt() : 0,
      members: list(j['members']).map(FamilyMember.fromJson).toList(),
      invites: list(j['invites']).map(FamilyInvite.fromJson).toList(),
    );
  }
  final String role;
  final bool active;
  final String? organizerLisoId;
  final int maxAccounts;
  final int seatsUsed;
  final List<FamilyMember> members;
  final List<FamilyInvite> invites;
  bool get isOrganizer => role == 'organizer';
  bool get full => seatsUsed >= maxAccounts;
}

/// `GET /cloud/v1/family` (also returned by every family action).
class FamilyState {
  const FamilyState({
    this.family,
    this.invitesForMe = const [],
    this.canOrganize = false,
    this.maxAccounts = 6,
  });
  factory FamilyState.fromJson(Map<String, Object?> j) {
    final f = j['family'];
    final mine = j['invites_for_me'];
    return FamilyState(
      family: f is Map ? FamilyGroup.fromJson(f) : null,
      invitesForMe: [
        if (mine is List)
          for (final x in mine)
            if (x is Map) FamilyInviteForMe.fromJson(x),
      ],
      canOrganize: j['can_organize'] == true,
      maxAccounts: j['max_accounts'] is num
          ? (j['max_accounts']! as num).toInt()
          : 6,
    );
  }
  final FamilyGroup? family;
  final List<FamilyInviteForMe> invitesForMe;

  /// The account has an active Liso Families plan and may invite.
  final bool canOrganize;
  final int maxAccounts;
}

/// A new invite: the code is shown once (the server keeps only its hash).
class FamilyInviteCreated {
  const FamilyInviteCreated({required this.code, this.inviteeLisoId});
  final String code;
  final String? inviteeLisoId;
}

/// HTTP client for the hosted server's `/cloud/v1/family/*` routes.
class FamilyApi {
  const FamilyApi(this.api);
  final ApiClient api;

  static const String base = '/cloud/v1/family';

  Future<FamilyState> load() async =>
      FamilyState.fromJson(await api.extensionJson('GET', base));

  Future<FamilyInviteCreated> invite({String? lisoId}) async {
    final r = await api.extensionJson(
      'POST',
      '$base/invites',
      body: {'liso_id': ?lisoId},
    );
    return FamilyInviteCreated(
      code: _str(r['code']) ?? '',
      inviteeLisoId: _str(r['invitee_liso_id']),
    );
  }

  Future<FamilyState> _post(String path, [Map<String, Object?>? body]) async =>
      FamilyState.fromJson(
        await api.extensionJson('POST', '$base$path', body: body),
      );

  Future<FamilyState> join({String? code, String? inviteId}) =>
      _post('/join', {'code': ?code, 'invite_id': ?inviteId});
  Future<FamilyState> decline(String inviteId) =>
      _post('/invites/$inviteId/decline');
  Future<FamilyState> revoke(String inviteId) =>
      _post('/invites/$inviteId/revoke');
  Future<FamilyState> remove(String accountId) =>
      _post('/members/$accountId/remove');
  Future<FamilyState> leave() => _post('/leave');
  Future<FamilyState> end() => _post('/end');
}

/// Null when billing is hidden (self-hosted, This Device Only, unofficial builds): Liso
/// Families exists only on Liso Cloud. Not retried automatically.
final familyApiProvider = Provider.autoDispose<FamilyApi?>((ref) {
  if (ref.watch(billingProvider) == null) return null;
  final api = ref.watch(lisoOrNullProvider)?.api;
  return api == null ? null : FamilyApi(api);
});

final familyProvider = FutureProvider.autoDispose<FamilyState?>((ref) async {
  final api = ref.watch(familyApiProvider);
  return api?.load();
}, retry: (_, _) => null);

/// The message for a family action's error (the server's `error.details.reason`).
String familyErrorMessage(Object e) {
  if (e is LisoApiException) {
    if (e.wireCode == 'invalid_invite_code') {
      return t('family_error_invalid_code');
    }
    final d = e.details;
    final reason = d is Map ? d['reason'] : null;
    switch (reason) {
      case 'already_in_family':
        return t('family_error_already_in_family');
      case 'family_full':
        return t('family_error_full');
      case 'family_inactive':
        return t('family_error_inactive');
      case 'already_invited':
        return t('family_error_already_invited');
      case 'already_member':
        return t('family_error_already_member');
      case 'needs_plan_families':
        return t('family_error_needs_plan');
    }
    if (e.status == 404) return t('family_error_not_found');
  }
  return describeError(e);
}

/// The Family page: members, invites and joining (Account on tablets and desktops, Settings
/// on phones).
class FamilyScreen extends ConsumerStatefulWidget {
  const FamilyScreen({super.key});

  @override
  ConsumerState<FamilyScreen> createState() => _FamilyScreenState();
}

class _FamilyScreenState extends ConsumerState<FamilyScreen> {
  bool _busy = false;

  /// Runs a family action, then refreshes the page and the plan (Premium may have changed).
  Future<void> _run(
    Future<void> Function(FamilyApi api) action, {
    String? success,
  }) async {
    final api = ref.read(familyApiProvider);
    if (api == null || _busy) return;
    setState(() => _busy = true);
    try {
      await action(api);
      ref
        ..invalidate(familyProvider)
        ..invalidate(cloudPlanProvider);
      if (success != null && mounted) {
        showSnack(context, success, kind: SnackKind.success);
      }
    } on Object catch (e) {
      if (!mounted) return;
      if (e is LisoApiException && familyNeedsPlan(e)) {
        context.go(paywallLocation(context, families: true));
        return;
      }
      showSnack(context, familyErrorMessage(e), kind: SnackKind.error);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  static bool familyNeedsPlan(LisoApiException e) {
    final d = e.details;
    return d is Map && d['reason'] == 'needs_plan_families';
  }

  Future<void> _inviteByLisoId() async {
    final id = await textInputDialog(
      context,
      title: t('family_invite_liso_id'),
      label: t('liso_id'),
      confirmLabel: t('family_send_invite'),
      autocorrect: false,
      enableSuggestions: false,
      monospace: true,
    );
    if (id == null || id.trim().isEmpty) return;
    await _run(
      (api) => api.invite(lisoId: id.trim()),
      success: t('family_invite_sent'),
    );
  }

  Future<void> _inviteByCode() async {
    FamilyInviteCreated? created;
    await _run((api) async => created = await api.invite());
    final c = created;
    if (c == null || !mounted) return;
    await showResponsiveDialog<void>(
      context,
      builder: (d, isSheet) => AdaptiveDialogSurface(
        isSheet: isSheet,
        dialogKey: const Key('family.code_dialog'),
        title: Text(t('family_code_title')),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: SelectableText(
                c.code,
                key: const Key('family.code'),
                style: const TextStyle(
                  fontFamily: 'monospace',
                  fontWeight: FontWeight.w600,
                ),
              ),
              trailing: CopyButton(value: c.code, sensitive: false),
            ),
            const SizedBox(height: 8),
            Text(t('family_code_hint')),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(d), child: Text(t('done'))),
        ],
      ),
    );
  }

  Future<void> _joinWithCode() async {
    final code = await textInputDialog(
      context,
      title: t('family_join_code'),
      label: t('family_code'),
      confirmLabel: t('family_join'),
      textCapitalization: TextCapitalization.characters,
      autocorrect: false,
      enableSuggestions: false,
      monospace: true,
    );
    if (code == null || code.trim().isEmpty) return;
    await _run(
      (api) => api.join(code: code.trim()),
      success: t('family_joined'),
    );
  }

  Future<void> _remove(FamilyMember m) async {
    final ok = await confirmDialog(
      context,
      title: t('family_remove_title'),
      message: t(
        'family_remove_desc',
        args: {'id': displayLisoId(m.lisoId.orPlaceholder())},
      ),
      confirmLabel: t('remove'),
      destructive: true,
    );
    if (ok) {
      await _run(
        (api) => api.remove(m.accountId),
        success: t('family_member_removed'),
      );
    }
  }

  Future<void> _leave() async {
    final ok = await confirmDialog(
      context,
      title: t('family_leave'),
      message: t('family_leave_desc'),
      confirmLabel: t('family_leave'),
      destructive: true,
    );
    if (ok) await _run((api) => api.leave(), success: t('family_left'));
  }

  Future<void> _end() async {
    final ok = await confirmDialog(
      context,
      title: t('family_end'),
      message: t('family_end_desc'),
      confirmLabel: t('family_end'),
      destructive: true,
    );
    if (ok) await _run((api) => api.end(), success: t('family_ended'));
  }

  /// Creates a normal shared vault and invites every member to it with the existing sharing
  /// flow; members accept it under Vaults after comparing Safety Numbers. No new crypto.
  Future<void> _createFamilyVault(FamilyGroup g) async {
    final liso = ref.read(lisoOrNullProvider);
    final repo = ref.read(vaultRepositoryProvider);
    if (liso == null || repo == null) return;
    final others = [
      for (final m in g.members)
        if (m.accountId != liso.accountId && m.lisoId != null) m,
    ];
    final ok = await confirmDialog(
      context,
      title: t('family_vault_create'),
      message: t('family_vault_create_desc'),
      confirmLabel: t('create'),
    );
    if (!ok || !mounted) return;
    setState(() => _busy = true);
    var failed = 0;
    String? vaultId;
    try {
      vaultId = await repo.createVault(t('family_vault_name'));
      for (final m in others) {
        try {
          await liso.sharing.invite(vaultId, m.lisoId!, role: VaultRole.editor);
        } on Object catch (_) {
          failed++;
        }
      }
    } on Object catch (e) {
      if (mounted) showError(context, e);
      return;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
    if (!mounted) return;
    showSnack(
      context,
      failed == 0
          ? t('family_vault_created')
          : tp('family_vault_invites_failed', failed),
      kind: failed == 0 ? SnackKind.success : SnackKind.error,
    );
    context.go('/settings/vaults/$vaultId');
  }

  @override
  Widget build(BuildContext context) {
    final api = ref.watch(familyApiProvider);
    if (api == null) {
      return Scaffold(
        appBar: SettingsAppBar(title: t('family_title')),
        body: EmptyState(
          icon: Symbols.cloud_off_rounded,
          title: t('cloud_unavailable'),
        ),
      );
    }
    final state = ref.watch(familyProvider);
    final myId = ref.watch(lisoOrNullProvider)?.accountId;
    final Widget body;
    if (state.isLoading && !state.hasValue) {
      body = const SkeletonList(count: 4);
    } else if (state.hasError && !state.hasValue) {
      body = EmptyState(
        icon: Symbols.cloud_off_rounded,
        title: familyErrorMessage(state.error!),
        action: FilledButton.tonalIcon(
          onPressed: () => ref.invalidate(familyProvider),
          icon: const Icon(Symbols.refresh_rounded),
          label: Text(t('retry')),
        ),
      );
    } else {
      body = _content(state.value ?? const FamilyState(), myId);
    }
    return Scaffold(
      appBar: SettingsAppBar(
        title: t('family_title'),
        bottom: _busy
            ? const PreferredSize(
                preferredSize: Size.fromHeight(2),
                child: LinearProgressIndicator(minHeight: 2),
              )
            : null,
      ),
      body: RefreshIndicator(
        onRefresh: () async {
          ref.invalidate(familyProvider);
          await ref.read(familyProvider.future).catchError((Object _) => null);
        },
        child: body,
      ),
    );
  }

  Widget _content(FamilyState s, String? myId) {
    final g = s.family;
    final canInvite = g == null ? s.canOrganize : g.isOrganizer && g.active;
    final primary = <Widget>[
      SettingsBlock(child: _Header(state: s)),
      if (g != null && !g.active)
        SettingsCallout(
          key: const Key('family.inactive'),
          icon: Symbols.info_rounded,
          color: SettingsAccent.amber(context),
          title: t(
            g.isOrganizer
                ? 'family_inactive_organizer'
                : 'family_inactive_member',
          ),
          action: g.isOrganizer
              ? TextButton(
                  onPressed: () =>
                      context.go(paywallLocation(context, families: true)),
                  child: Text(t('family_renew')),
                )
              : null,
        ),
      if (g != null) ...[
        SettingsSection(
          title: t('family_members'),
          children: [for (final m in g.members) _memberTile(g, m, myId)],
        ),
        if (g.isOrganizer && g.invites.isNotEmpty)
          SettingsSection(
            title: t('family_pending_invites'),
            children: [
              for (final i in g.invites)
                SettingsRow(
                  tileKey: Key('family.invite.${i.inviteId}'),
                  icon: Symbols.schedule_send_rounded,
                  badgeColor: SettingsAccent.slate(context),
                  showChevron: false,
                  title: i.inviteeLisoId == null
                      ? t('family_invite_code_pending')
                      : displayLisoId(i.inviteeLisoId!),
                  subtitle: i.expiresAt == null
                      ? null
                      : t(
                          'family_invite_expires',
                          args: {
                            'date': MaterialLocalizations.of(context)
                                .formatMediumDate(i.expiresAt!),
                          },
                        ),
                  trailing: TextButton(
                    onPressed: _busy
                        ? null
                        : () => _run(
                            (api) => api.revoke(i.inviteId),
                            success: t('family_invite_revoked'),
                          ),
                    child: Text(t('family_revoke')),
                  ),
                ),
            ],
          ),
      ],
    ];
    final actions = <Widget>[
      if (s.invitesForMe.isNotEmpty) ...[
        SettingsSectionHeader(t('family_invites_for_you')),
        for (final i in s.invitesForMe)
          _InviteForMeCard(
            invite: i,
            busy: _busy,
            onAccept: () => _run(
              (api) => api.join(inviteId: i.inviteId),
              success: t('family_joined'),
            ),
            onDecline: () => _run((api) => api.decline(i.inviteId)),
          ),
      ],
      if (canInvite) ...[
        SettingsSectionHeader(t('family_invite_title')),
        SettingsNote(
          tp('family_seats_left', _seatsLeft(s)),
          key: const Key('family.seats_left'),
          top: 0,
        ),
        SettingsSection(
          children: [
            _row(
              enabled: !_busy && _seatsLeft(s) > 0,
              child: SettingsRow(
                tileKey: const Key('family.invite_liso_id'),
                icon: Symbols.person_add_rounded,
                title: t('family_invite_liso_id'),
                subtitle: t('family_invite_liso_id_desc'),
                onTap: !_busy && _seatsLeft(s) > 0 ? _inviteByLisoId : null,
              ),
            ),
            _row(
              enabled: !_busy && _seatsLeft(s) > 0,
              child: SettingsRow(
                tileKey: const Key('family.invite_code'),
                icon: Symbols.qr_code_2_rounded,
                title: t('family_invite_code'),
                subtitle: t('family_invite_code_desc'),
                onTap: !_busy && _seatsLeft(s) > 0 ? _inviteByCode : null,
              ),
            ),
            if (g != null && g.isOrganizer && g.active && g.members.length > 1)
              _row(
                enabled: !_busy,
                child: SettingsRow(
                  tileKey: const Key('family.vault'),
                  icon: Symbols.family_home_rounded,
                  badgeColor: SettingsAccent.emerald(context),
                  title: t('family_vault_create'),
                  subtitle: t('family_vault_create_hint'),
                  onTap: _busy ? null : () => _createFamilyVault(g),
                ),
              ),
          ],
        ),
      ],
      if (g == null && !s.canOrganize) ...[
        SettingsSectionHeader(t('family_get_title')),
        SettingsBlock(
          top: 4,
          child: FilledButton.icon(
            key: const Key('family.get'),
            icon: const Icon(Symbols.workspace_premium_rounded),
            label: Text(t('family_get')),
            onPressed: () =>
                context.go(paywallLocation(context, families: true)),
          ),
        ),
      ],
      if (g == null)
        SettingsSection(
          title: t('family_join_title'),
          children: [
            _row(
              enabled: !_busy,
              child: SettingsRow(
                tileKey: const Key('family.join'),
                icon: Symbols.key_rounded,
                badgeColor: SettingsAccent.amber(context),
                title: t('family_join_code'),
                subtitle: t('family_join_code_desc'),
                onTap: _busy ? null : _joinWithCode,
              ),
            ),
          ],
        ),
      if (g != null)
        SettingsSection(
          title: t('danger_zone'),
          children: [
            if (g.isOrganizer)
              _dangerTile(
                const Key('family.end'),
                t('family_end'),
                t('family_end_hint'),
                _end,
              )
            else
              _dangerTile(
                const Key('family.leave'),
                t('family_leave'),
                t('family_leave_hint'),
                _leave,
              ),
          ],
        ),
    ];
    return LayoutBuilder(
      builder: (context, box) {
        if (box.maxWidth >= familyTwoColumnWidth) {
          return SingleChildScrollView(
            physics: const AlwaysScrollableScrollPhysics(),
            padding: EdgeInsets.only(
              top: 4,
              bottom: bottomInset(context, extra: 40),
            ),
            child: PageBody(
              maxWidth: 1080,
              child: Row(
                key: const Key('family.wide'),
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: primary,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: actions,
                    ),
                  ),
                ],
              ),
            ),
          );
        }
        return PageBody(
          child: ListView(
            physics: const AlwaysScrollableScrollPhysics(),
            padding: EdgeInsets.only(
              top: 4,
              bottom: bottomInset(context, extra: 40),
            ),
            children: [...primary, ...actions],
          ),
        );
      },
    );
  }

  /// Dims a row that cannot be used right now (busy, or no seats left), like a disabled tile.
  static Widget _row({required bool enabled, required Widget child}) =>
      enabled ? child : Opacity(opacity: 0.5, child: child);

  static int _seatsLeft(FamilyState s) {
    final g = s.family;
    // Before the first invite the family is just the organizer.
    final used = g?.seatsUsed ?? 1;
    final max = g?.maxAccounts ?? s.maxAccounts;
    return (max - used).clamp(0, max);
  }

  Widget _memberTile(FamilyGroup g, FamilyMember m, String? myId) {
    final me = m.accountId == myId;
    final id = m.lisoId == null
        ? t('family_unknown_member')
        : displayLisoId(m.lisoId!);
    final nick = ref.read(lisoOrNullProvider)?.contacts.nameFor(m.accountId);
    final label = (nick != null && nick.isNotEmpty) ? '$nick ($id)' : id;
    return SettingsRow(
      tileKey: Key('family.member.${m.accountId}'),
      icon: m.isOrganizer
          ? Symbols.shield_person_rounded
          : Symbols.person_rounded,
      badgeColor: m.isOrganizer ? null : SettingsAccent.blue(context),
      showChevron: false,
      title: me ? t('family_you', args: {'id': label}) : label,
      subtitle: t(
        m.isOrganizer ? 'family_role_organizer' : 'family_role_member',
      ),
      trailing: g.isOrganizer && !m.isOrganizer
          ? IconButton(
              key: Key('family.remove.${m.accountId}'),
              tooltip: t('remove'),
              icon: const Icon(Symbols.person_remove_rounded),
              onPressed: _busy ? null : () => _remove(m),
            )
          : null,
    );
  }

  Widget _dangerTile(Key key, String title, String subtitle, VoidCallback f) {
    return _row(
      enabled: !_busy,
      child: SettingsRow(
        tileKey: key,
        icon: Symbols.logout_rounded,
        badgeColor: SettingsAccent.rose(context),
        titleColor: Theme.of(context).colorScheme.error,
        showChevron: false,
        title: title,
        subtitle: subtitle,
        onTap: _busy ? null : f,
      ),
    );
  }
}

/// What the family is and where this account stands in it.
class _Header extends StatelessWidget {
  const _Header({required this.state});
  final FamilyState state;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final c = theme.colorScheme;
    final g = state.family;
    final String title;
    final String body;
    if (g == null) {
      title = t('family_title');
      body = t(state.canOrganize ? 'family_ready_desc' : 'family_intro_desc');
    } else if (g.isOrganizer) {
      title = t('family_organizer_title');
      body = t(
        'family_seats_used',
        args: {
          'used': formatCount(g.seatsUsed),
          'total': formatCount(g.maxAccounts),
        },
      );
    } else {
      title = t(
        'family_member_title',
        args: {'id': displayLisoId(g.organizerLisoId.orPlaceholder())},
      );
      body = t(g.active ? 'family_member_desc' : 'family_inactive_member');
    }
    return Container(
      key: const Key('family.header'),
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(28),
        color: c.surfaceContainerLow,
        border: Border.all(color: c.outlineVariant.withValues(alpha: 0.4)),
      ),
      child: Row(
        children: [
          const PaywallArt(
            PaywallAssets.share,
            icon: Symbols.family_restroom_rounded,
            width: 64,
            height: 64,
            radius: 18,
          ),
          const SizedBox(width: 16),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Semantics(
                  header: true,
                  child: Text(title, style: theme.textTheme.titleLarge),
                ),
                const SizedBox(height: 4),
                Text(
                  body,
                  key: const Key('family.status'),
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: c.onSurfaceVariant,
                  ),
                ),
                if (g == null) ...[
                  const SizedBox(height: 10),
                  InfoPill(
                    icon: Symbols.group_rounded,
                    label: t('paywall_families_benefit_title'),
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

class _InviteForMeCard extends StatelessWidget {
  const _InviteForMeCard({
    required this.invite,
    required this.busy,
    required this.onAccept,
    required this.onDecline,
  });
  final FamilyInviteForMe invite;
  final bool busy;
  final VoidCallback onAccept;
  final VoidCallback onDecline;

  @override
  Widget build(BuildContext context) => SettingsCallout(
    key: Key('family.invite_for_me.${invite.inviteId}'),
    icon: Symbols.mail_rounded,
    title: t(
      'family_invite_from',
      args: {'id': displayLisoId(invite.organizerLisoId.orPlaceholder())},
    ),
    message: t('family_invite_from_desc'),
    action: Row(
      mainAxisAlignment: MainAxisAlignment.end,
      children: [
        TextButton(
          onPressed: busy ? null : onDecline,
          child: Text(t('decline')),
        ),
        const SizedBox(width: 8),
        FilledButton(
          key: Key('family.accept.${invite.inviteId}'),
          onPressed: busy ? null : onAccept,
          child: Text(t('accept')),
        ),
      ],
    ),
  );
}
