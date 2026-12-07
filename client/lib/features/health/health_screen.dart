// SPDX-License-Identifier: AGPL-3.0-only
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:liso_contracts/liso_contracts.dart';
import 'package:liso_sdk/liso_sdk.dart';
import 'package:material_ui/material_ui.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/strength.dart';
import '../../l10n/l10n.dart';
import '../../state/providers.dart';
import '../../state/vault_repository.dart';
import '../../ui/dialogs.dart';
import '../../ui/adaptive_sheet.dart';
import '../../ui/humane_time.dart';
import '../../ui/icons.dart';
import '../../ui/snack.dart';
import '../../ui/widgets.dart';
import '../cloud/cloud_plan.dart';
import '../cloud/upsell.dart' show TitleWithTrialTag;
import '../shell/adaptive_shell.dart';
import '../vault/field_views.dart';
import '../vault/item_extras.dart' show bestPasswordChangeUrl;
import 'guided_rotation.dart';
import '../vault/vault_state.dart';
import '../../ui/insets.dart';

/// Null while locked. Runs on Liso Cloud Free too: the checks are on-device, and Free shows
/// only the count per category (PLAN §10.2); the affected items and the breach scan stay
/// Premium.
final healthReportProvider = Provider<HealthReport?>((ref) {
  ref.watch(vaultRevisionProvider);
  ref.watch(
    strengthReadyProvider,
  ); // recompute once the zxcvbn dictionaries have loaded
  final liso = ref.watch(lisoOrNullProvider);
  if (liso == null || !liso.isUnlocked) return null;
  return liso.health.report(
    vaultIds: liso.travelMode.isEnabled ? liso.travelMode.safeVaultIds : null,
    estimator: Strength.score,
  );
});

/// A breached item from the HIBP range check.
class BreachHit {
  const BreachHit(
    this.vaultId,
    this.itemId,
    this.title,
    this.count, {
    this.updatedAt,
    this.fieldId,
  });
  final String vaultId;
  final String itemId;
  final String title;
  final int count;

  /// The item's `updatedAt` when it was scanned; a later edit drops the hit until a rescan.
  final int? updatedAt;
  final String? fieldId;
}

/// Checks every password with the HIBP range API (k-anonymity: only 5 hex chars of the SHA-1
/// leave the device, with `Add-Padding: true`). Duplicate passwords are checked once.
Future<List<BreachHit>> checkBreaches(Liso liso, {HibpClient? client}) async {
  final hibp = client ?? HibpClient(userAgent: 'liso-app');
  final cache = <String, int>{};
  final hits = <BreachHit>[];
  final allowedVaults = liso.travelMode.isEnabled
      ? liso.travelMode.safeVaultIds
      : null;
  try {
    for (final vi in liso.items.list()) {
      if (allowedVaults != null && !allowedVaults.contains(vi.vaultId)) {
        continue;
      }
      for (final f in vi.item.fields) {
        if (f is! ItemFieldPassword || f.value.isEmpty) continue;
        final n = cache[f.value] ??= await hibp.pwnedCount(f.value);
        if (n > 0) {
          hits.add(
            BreachHit(
              vi.vaultId,
              vi.item.id,
              vi.item.title,
              n,
              updatedAt: vi.item.updatedAt,
              fieldId: f.id,
            ),
          );
          break;
        }
      }
    }
  } finally {
    if (client == null) hibp.close();
  }
  return hits;
}

class HealthScreen extends ConsumerStatefulWidget {
  const HealthScreen({super.key, this.startRotation = false});

  final bool startRotation;

  @override
  ConsumerState<HealthScreen> createState() => _HealthScreenState();
}

/// A health category: an issue kind, or the breach scan results ("breaches").
String _kindKey(HealthIssueKind k) => switch (k) {
  HealthIssueKind.reused => 'health_reused',
  HealthIssueKind.weak => 'weak_passwords',
  HealthIssueKind.old => 'health_old',
  HealthIssueKind.missing2fa => 'health_missing_2fa',
  HealthIssueKind.insecureUrl => 'health_insecure_url',
  HealthIssueKind.audit => 'health_pack_audits',
};

IconData _kindIcon(HealthIssueKind k) => switch (k) {
  HealthIssueKind.reused => Symbols.content_copy_rounded,
  HealthIssueKind.weak => Symbols.lock_open_rounded,
  HealthIssueKind.old => Symbols.history_rounded,
  HealthIssueKind.missing2fa => Symbols.pin_rounded,
  HealthIssueKind.insecureUrl => Symbols.link_off_rounded,
  HealthIssueKind.audit => Symbols.fact_check_rounded,
};

/// One row of a category's detail list.
class _Affected {
  const _Affected(
    this.vaultId,
    this.itemId,
    this.title,
    this.detail,
    this.target,
  );
  final RotationTarget? target;
  final String vaultId;
  final String itemId;
  final String title;
  final String? detail;
}

class _HealthScreenState extends ConsumerState<HealthScreen> {
  List<BreachHit>? _breaches;
  bool _scanning = false;
  bool _confirmingScan = false;

  /// Wide screens: the category shown on the right (a kind name, or 'breaches').
  String? _selected;

  bool _startedRotation = false;

  @override
  void didUpdateWidget(covariant HealthScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.startRotation) _startedRotation = false;
  }

  List<RotationTarget> _rotationQueue(HealthReport report) {
    final repo = ref.read(vaultRepositoryProvider);
    if (repo == null) return [];
    final seen = <(String, String, String)>{};
    return [
      for (final (vault, id, field) in [
        for (final b in _visibleBreaches() ?? const <BreachHit>[])
          (b.vaultId, b.itemId, b.fieldId),
        for (final kind in [HealthIssueKind.reused, HealthIssueKind.weak])
          for (final i in report.of(kind)) (i.vaultId, i.itemId, i.fieldId),
      ])
        if (canRotate(repo, (vault, id, field)))
          if (rotationField(repo.find(vault, id)!.item, field)
              case final actual?)
            if (seen.add((vault, id, actual.id))) (vault, id, actual.id),
    ];
  }

  Future<void> _checkBreaches() async {
    if (_scanning || _confirmingScan) return;
    if (!ref.read(premiumProvider)) {
      openPremiumPaywall(context, PaywallReason.health);
      return;
    }
    _confirmingScan = true;
    final bool ok;
    try {
      ok = await confirmDialog(
        context,
        title: t('breach_scanner'),
        message: t('breach_scanner_desc'),
        confirmLabel: t('scan'),
      );
    } finally {
      _confirmingScan = false;
    }
    if (!ok || !mounted) return;
    setState(() => _scanning = true);
    try {
      final hits = await checkBreaches(ref.read(lisoProvider).requireValue);
      if (mounted) {
        setState(() {
          _breaches = hits;
          _selected = 'breaches';
        });
      }
    } on Object catch (e) {
      if (mounted) showError(context, e);
    } finally {
      if (mounted) setState(() => _scanning = false);
    }
  }

  List<BreachHit>? _visibleBreaches() {
    final raw = _breaches;
    if (raw == null) return null;
    final liso = ref.read(lisoOrNullProvider);
    if (liso == null) return raw;
    final travel = liso.travelMode.isEnabled;
    return [
      for (final b in raw)
        if ((!travel || liso.travelMode.isVaultSafe(b.vaultId)) &&
            _stillBreached(liso, b))
          b,
    ];
  }

  /// False once the item was deleted or edited after the scan (it may no longer use the
  /// breached password); "Scan again" re-checks it.
  bool _stillBreached(Liso liso, BreachHit b) {
    final item = liso.items.get(b.vaultId, b.itemId);
    if (item == null) return false;
    return b.updatedAt == null || item.updatedAt == b.updatedAt;
  }

  (String, IconData, List<_Affected>) _category(HealthReport r, String key) {
    if (key == 'breaches') {
      return (
        t('breached_passwords'),
        Symbols.gpp_bad_rounded,
        [
          for (final b in _visibleBreaches() ?? const <BreachHit>[])
            _Affected(
              b.vaultId,
              b.itemId,
              b.title,
              t('breach_count', args: {'n': formatCount(b.count)}),
              (b.vaultId, b.itemId, b.fieldId),
            ),
        ],
      );
    }
    final kind = HealthIssueKind.values.byName(key);
    return (
      t(_kindKey(kind)),
      _kindIcon(kind),
      [
        for (final i in r.of(kind))
          _Affected(
            i.vaultId,
            i.itemId,
            i.title,
            i.detail,
            kind == HealthIssueKind.weak || kind == HealthIssueKind.reused
                ? (i.vaultId, i.itemId, i.fieldId)
                : null,
          ),
      ],
    );
  }

  void _openItem(_Affected a) {
    if (isWide(context)) {
      // Opens in the vault's detail panel.
      ref.read(selectedItemProvider.notifier).select((a.vaultId, a.itemId));
      context.go('/vault');
    } else {
      context.go('/vault/item/${a.vaultId}/${a.itemId}');
    }
  }

  void _openCategory(HealthReport r, String key) {
    if (isWide(context)) {
      setState(() => _selected = key);
      return;
    }
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => Consumer(
          builder: (context, ref, _) {
            // Watch the live report so fixed items drop off this page right away.
            ref.watch(vaultRevisionProvider);
            final live = ref.watch(healthReportProvider) ?? r;
            final (title, icon, rows) = _category(live, key);
            return Scaffold(
              appBar: AppBar(title: Text(title)),
              body: _AffectedList(icon: icon, rows: rows, onOpen: _openItem),
            );
          },
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (!ref.watch(premiumProvider)) return const _LockedHealth();
    final r = ref.watch(healthReportProvider);
    if (r == null) return const Scaffold();
    final theme = Theme.of(context);
    final score = r.score;
    final color = score >= 80
        ? Colors.green
        : (score >= 50 ? Colors.orange : theme.colorScheme.error);
    final wide = isWide(context);
    final kinds = [
      for (final k in HealthIssueKind.values)
        if (r.of(k).isNotEmpty) k,
    ];
    final selected =
        _selected ?? (wide && kinds.isNotEmpty ? kinds.first.name : null);

    final visibleBreaches = _visibleBreaches();
    final queue = _rotationQueue(r);
    if (widget.startRotation && !_startedRotation) {
      _startedRotation = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && queue.isNotEmpty) showGuidedRotation(context, queue);
      });
    }
    // The Health tab's own list (not the copy under Settings) scrolls to the top on reselect.
    final overview = ListView(
      controller: GoRouterState.of(context).matchedLocation == '/health'
          ? TabReselect.controllerFor(ShellBranch.health)
          : null,
      padding: EdgeInsets.only(bottom: bottomInset(context, extra: 32)),
      children: [
        if (queue.isNotEmpty)
          ListTile(
            leading: const Icon(Symbols.password_rounded),
            title: Text(t('guided_rotation')),
            trailing: Text('${queue.length}'),
            onTap: () => showGuidedRotation(context, queue),
          ),
        ListTile(
          leading: const Icon(Symbols.fact_check_rounded),
          title: Text(t('smart_cleanup')),
          onTap: () => context.push('/vault/cleanup'),
        ),
        Padding(
          padding: const EdgeInsets.all(24),
          child: Row(
            children: [
              SizedBox.square(
                dimension: 88,
                child: Stack(
                  alignment: Alignment.center,
                  children: [
                    SizedBox.expand(
                      child: CircularProgressIndicator(
                        value: score / 100,
                        strokeWidth: 8,
                        color: color,
                        backgroundColor: color.withValues(alpha: 0.15),
                      ),
                    ),
                    Text(
                      '$score',
                      key: const Key('health.score'),
                      style: theme.textTheme.headlineMedium,
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 24),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      r.issues.isEmpty
                          ? t('no_fragile_passwords_detected')
                          : t('fragile_passwords_detected'),
                      style: theme.textTheme.titleMedium,
                    ),
                    const SizedBox(height: 4),
                    Text(
                      tp('items_checked', r.itemsChecked),
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        if (kinds.isNotEmpty)
          FieldGroup(
            children: [
              for (final k in kinds)
                _CategoryRow(
                  key: Key('health.${k.name}'),
                  icon: _kindIcon(k),
                  title: t(_kindKey(k)),
                  count: r.of(k).length,
                  selected: wide && selected == k.name,
                  onTap: () => _openCategory(r, k.name),
                ),
            ],
          ),
        SectionTitle(t('breach_scanner')),
        FieldGroup(
          children: [
            _CategoryRow(
              key: const Key('health.breaches'),
              icon: Symbols.travel_explore_rounded,
              title: t('check_breaches'),
              subtitle: visibleBreaches == null
                  ? t('check_breaches_desc')
                  : visibleBreaches.isEmpty
                  ? t('no_breaches_found')
                  : tp('breached_items', visibleBreaches.length),
              count: visibleBreaches?.length,
              selected: wide && selected == 'breaches',
              trailing: _scanning
                  ? const SizedBox.square(
                      dimension: 20,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : visibleBreaches == null
                  ? OutlinedButton(
                      onPressed: _checkBreaches,
                      child: Text(t('scan')),
                    )
                  : IconButton(
                      key: const Key('health.breaches.rescan'),
                      tooltip: t('scan'),
                      icon: const Icon(Symbols.refresh_rounded),
                      onPressed: _checkBreaches,
                    ),
              onTap: _scanning
                  ? null
                  : visibleBreaches == null
                  ? _checkBreaches
                  : () => _openCategory(r, 'breaches'),
            ),
          ],
        ),
      ],
    );
    return Scaffold(
      appBar: AppBar(
        title: TitleWithTrialTag(t('password_health')),
        actions: [if (!isPhoneLayout(context)) const ShellActions()],
      ),
      body: wide
          ? Row(
              children: [
                SizedBox(width: 420, child: overview),
                const VerticalDivider(width: 1),
                Expanded(
                  child: selected == null
                      ? EmptyState(
                          icon: Symbols.verified_user_rounded,
                          title: t('no_fragile_passwords_detected'),
                        )
                      : Builder(
                          builder: (context) {
                            final (title, icon, rows) = _category(r, selected);
                            return Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                Padding(
                                  padding: const EdgeInsets.fromLTRB(
                                    24,
                                    20,
                                    24,
                                    8,
                                  ),
                                  child: Text(
                                    title,
                                    style: theme.textTheme.titleLarge?.copyWith(
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                ),
                                Expanded(
                                  child: _AffectedList(
                                    icon: icon,
                                    rows: rows,
                                    onOpen: _openItem,
                                  ),
                                ),
                              ],
                            );
                          },
                        ),
                ),
              ],
            )
          : PageBody(child: overview),
    );
  }
}

class _CategoryRow extends StatelessWidget {
  const _CategoryRow({
    super.key,
    required this.icon,
    required this.title,
    required this.onTap,
    this.subtitle,
    this.count,
    this.selected = false,
    this.trailing,
  });
  final IconData icon;
  final String title;
  final String? subtitle;
  final int? count;
  final bool selected;
  final VoidCallback? onTap;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final bad = (count ?? 0) > 0;
    return Material(
      color: selected
          ? scheme.primary.withValues(alpha: 0.10)
          : Colors.transparent,
      child: ListTile(
        onTap: onTap,
        leading: Container(
          width: 40,
          height: 40,
          decoration: BoxDecoration(
            color: (bad ? scheme.error : scheme.primary).withValues(
              alpha: 0.12,
            ),
            borderRadius: BorderRadius.circular(12),
          ),
          child: Icon(
            icon,
            color: bad ? scheme.error : scheme.primary,
            size: 22,
          ),
        ),
        title: Text(title, style: const TextStyle(fontWeight: FontWeight.w600)),
        subtitle: subtitle == null ? null : Text(subtitle!),
        trailing:
            trailing ??
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (count != null)
                  Text(
                    formatCount(count!),
                    style: theme.textTheme.titleMedium?.copyWith(
                      color: bad ? scheme.error : scheme.onSurfaceVariant,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                const SizedBox(width: 4),
                Icon(
                  Symbols.chevron_right_rounded,
                  color: scheme.onSurfaceVariant,
                ),
              ],
            ),
      ),
    );
  }
}

class _AffectedList extends ConsumerWidget {
  const _AffectedList({
    required this.icon,
    required this.rows,
    required this.onOpen,
  });
  final IconData icon;
  final List<_Affected> rows;
  final ValueChanged<_Affected> onOpen;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (rows.isEmpty) {
      return EmptyState(
        icon: Symbols.verified_rounded,
        title: t('no_breaches_found'),
      );
    }
    final repo = ref.watch(vaultRepositoryProvider);
    final packs = ref.watch(packsProvider);
    return ListView(
      padding: EdgeInsets.only(bottom: bottomInset(context, extra: 32)),
      children: [
        for (final a in rows)
          Builder(
            builder: (context) {
              final item = repo?.find(a.vaultId, a.itemId)?.item;
              final changeUrl = item == null
                  ? null
                  : bestPasswordChangeUrl(item, packs);
              final target = a.target;
              final canFix =
                  target != null && repo != null && canRotate(repo, target);
              return ListTile(
                leading: item == null
                    ? ItemAvatar(
                        template: null,
                        title: a.title,
                        vaultId: a.vaultId,
                        size: 40,
                      )
                    : ItemAvatar(
                        template: repo?.templateFor(item),
                        title: item.title,
                        item: item,
                        vaultId: a.vaultId,
                        size: 40,
                      ),
                title: Text(a.title.isEmpty ? t('untitled') : a.title),
                subtitle: a.detail == null ? null : Text(a.detail!),
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (canFix)
                      IconButton(
                        tooltip: t('guided_rotation'),
                        icon: const Icon(Symbols.password_rounded, size: 20),
                        onPressed: () => showGuidedRotation(context, [target]),
                      ),
                    if (!canFix && changeUrl != null)
                      IconButton(
                        tooltip: t('change_password_site'),
                        icon: const Icon(Symbols.open_in_new_rounded, size: 20),
                        onPressed: () => launchUrl(
                          changeUrl,
                          mode: LaunchMode.externalApplication,
                        ),
                      ),
                    const Icon(Symbols.chevron_right_rounded),
                  ],
                ),
                onTap: () => onOpen(a),
              );
            },
          ),
      ],
    );
  }
}

/// Liso Cloud Free: what Password Health checks, with the real count per category from the
/// on-device checks (nothing is sent) and no item list or fixes; the breach scan needs the
/// network and stays Premium. Every row and the button open the paywall.
class _LockedHealth extends ConsumerWidget {
  const _LockedHealth();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final c = theme.colorScheme;
    final r = ref.watch(healthReportProvider);
    final affected = r == null
        ? 0
        : r.issues
              .where((i) => i.kind != HealthIssueKind.audit)
              .map((i) => '${i.vaultId}/${i.itemId}')
              .toSet()
              .length;
    final lock = Icon(
      Symbols.lock_rounded,
      color: c.onSurfaceVariant,
      semanticLabel: t('premium_feature'),
    );
    Widget trailing(int count) => count == 0
        ? lock
        : Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                formatCount(count),
                style: theme.textTheme.titleSmall?.copyWith(
                  color: c.error,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(width: 10),
              lock,
            ],
          );
    void upgrade() => openPremiumPaywall(context, PaywallReason.health);
    return Scaffold(
      appBar: AppBar(
        title: Text(t('password_health')),
        actions: [if (!isPhoneLayout(context)) const ShellActions()],
      ),
      body: PageBody(
        child: ListView(
          key: const Key('health.locked'),
          padding: EdgeInsets.only(bottom: bottomInset(context, extra: 32)),
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 24, 24, 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    affected > 0
                        ? tp('health_free_found', affected)
                        : t('health_locked_title'),
                    key: const Key('health.locked_title'),
                    style: theme.textTheme.titleLarge,
                  ),
                  const SizedBox(height: 6),
                  Text(
                    affected > 0
                        ? t('health_free_found_desc')
                        : t('health_premium_desc'),
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: c.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
            FieldGroup(
              children: [
                for (final k in HealthIssueKind.values)
                  if (k != HealthIssueKind.audit)
                    ListTile(
                      key: Key('health.locked.${k.name}'),
                      leading: Icon(_kindIcon(k), color: c.onSurfaceVariant),
                      title: Text(t(_kindKey(k))),
                      trailing: trailing(r?.of(k).length ?? 0),
                      onTap: upgrade,
                    ),
                ListTile(
                  leading: Icon(
                    Symbols.travel_explore_rounded,
                    color: c.onSurfaceVariant,
                  ),
                  title: Text(t('check_breaches')),
                  trailing: lock,
                  onTap: upgrade,
                ),
              ],
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 16, 24, 0),
              child: FilledButton.icon(
                key: const Key('health.upgrade'),
                icon: const Icon(Symbols.workspace_premium_rounded),
                label: Text(t('upgrade_to_premium')),
                onPressed: upgrade,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
