// SPDX-License-Identifier: AGPL-3.0-only
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:liso_contracts/liso_contracts.dart';
import 'package:liso_sdk/liso_sdk.dart';
import 'package:material_ui/material_ui.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../../l10n/l10n.dart';
import '../../state/providers.dart';
import '../../state/vault_repository.dart';
import '../../ui/adaptive_sheet.dart';
import '../../ui/dialogs.dart';
import '../../ui/humane_time.dart';
import '../../ui/icons.dart';
import '../../ui/list_header.dart';
import '../../ui/floating_tab_bar.dart';
import '../../ui/snack.dart';
import '../../ui/widgets.dart';
import '../cloud/cloud_plan.dart';
import '../cloud/upsell.dart' show TitleWithTrialTag, noteTrialOtpUse;
import '../shell/adaptive_shell.dart';
import '../vault/field_views.dart';
import 'otp_setup.dart';
import '../../ui/insets.dart';

/// Live 2FA codes across vaults, like an authenticator app: tap a code to copy it; hold it (or
/// use the side panel on wide screens) to rename, transfer, open or delete it. Add by scanning
/// the QR code or typing the setup key. On Liso Cloud Free the list, adding, renaming and QR
/// transfer all work, but codes are Premium: rows show a lock ([premiumProvider]).
class OtpScreen extends ConsumerStatefulWidget {
  const OtpScreen({super.key});

  @override
  ConsumerState<OtpScreen> createState() => _OtpScreenState();
}

String _entryKey(OtpEntry e) => '${e.item.id}/${e.fieldId}';

/// The 2FA list's sort order (`view.otp_sort`): name or recently added.
final _otpSortProvider = NotifierProvider<_OtpSort, String>(_OtpSort.new);

class _OtpSort extends Notifier<String> {
  @override
  String build() => ref.read(prefsProvider).viewPref('otp_sort', 'name');

  void set(String v) {
    ref.read(prefsProvider).setViewPref('otp_sort', v);
    state = v;
  }
}

class _OtpScreenState extends ConsumerState<OtpScreen> {
  final _search = TextEditingController();
  String _q = '';
  String? _selected;

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Future<void> _add() async {
    final auths = await showOtpSetupMany(context);
    if (auths.isEmpty || !mounted) return;
    try {
      final liso = ref.read(lisoProvider).requireValue;
      final added = <ItemRecord>[];
      for (final a in auths) {
        added.add(await createOtpItem(liso, a));
      }
      if (!mounted) return;
      if (added.length == 1) {
        showSnack(
          context,
          t('otp_added', args: {'name': added.first.title}),
          kind: SnackKind.success,
        );
      } else {
        showSnack(
          context,
          tp('otp_imported_count', added.length),
          kind: SnackKind.success,
        );
      }
    } on Object catch (e) {
      if (mounted) showError(context, e);
    }
  }

  void _onLongPress(OtpEntry e) {
    if (isWide(context)) {
      setState(() => _selected = _entryKey(e));
    } else {
      showOtpActions(context, ref, e);
    }
  }

  @override
  Widget build(BuildContext context) {
    final sort = ref.watch(_otpSortProvider);
    final all = [...ref.watch(otpEntriesProvider)];
    if (sort == 'added') {
      all.sort((a, b) => b.item.createdAt.compareTo(a.item.createdAt));
    } else {
      all.sort(
        (a, b) => _name(a).toLowerCase().compareTo(_name(b).toLowerCase()),
      );
    }
    final q = _q.trim().toLowerCase();
    final entries = q.isEmpty
        ? all
        : all
              .where(
                (e) =>
                    _name(e).toLowerCase().contains(q) ||
                    (_account(e)?.toLowerCase().contains(q) ?? false),
              )
              .toList();
    final wide = isWide(context);
    final premium = ref.watch(premiumProvider);
    final selected = all.where((e) => _entryKey(e) == _selected).firstOrNull;
    final list = CustomScrollView(
      controller: TabReselect.controllerFor(ShellBranch.otp),
      slivers: [
        SliverFloatingHeader(
          snapMode: FloatingHeaderSnapMode.overlay,
          child: ListSearchField(
            fieldKey: const Key('otp.search'),
            controller: _search,
            query: _q,
            hintText: t('search_2fa'),
            onChanged: (v) => setState(() => _q = v),
            onClear: () {
              _search.clear();
              setState(() => _q = '');
            },
          ),
        ),
        PinnedHeaderSliver(
          child: ListMetaBar(
            countKey: const Key('otp.count'),
            countLabel: tp('codes_count', entries.length),
            sort: SortMenuButton<String>(
              buttonKey: const Key('otp.sort'),
              value: sort,
              options: [
                ('name', t('sort_name')),
                ('added', t('sort_date_added')),
              ],
              onSelected: ref.read(_otpSortProvider.notifier).set,
            ),
          ),
        ),
        if (entries.isEmpty)
          SliverFillRemaining(
            hasScrollBody: false,
            child: Padding(
              padding: const EdgeInsets.all(32),
              child: Center(child: Text(t('no_results'))),
            ),
          )
        else
          SliverPadding(
            padding: EdgeInsets.only(bottom: FloatingTabBar.listInset(context)),
            sliver: SliverList.builder(
              itemCount: entries.length,
              itemBuilder: (context, i) {
                final e = entries[i];
                if (!premium) {
                  return _PremiumRow(
                    key: ValueKey(_entryKey(e)),
                    entry: e,
                    selected: wide && _entryKey(e) == _selected,
                    onSelect: wide
                        ? () => setState(() => _selected = _entryKey(e))
                        : null,
                    onLongPress: () => _onLongPress(e),
                  );
                }
                if (e.item.protected) {
                  return _LockedRow(
                    key: ValueKey(_entryKey(e)),
                    entry: e,
                    selected: wide && _entryKey(e) == _selected,
                    onLongPress: () => _onLongPress(e),
                  );
                }
                if (e.totp != null) {
                  return _TotpRow(
                    key: ValueKey(_entryKey(e)),
                    entry: e,
                    selected: wide && _entryKey(e) == _selected,
                    onSelect: wide
                        ? () => setState(() => _selected = _entryKey(e))
                        : null,
                    onLongPress: () => _onLongPress(e),
                  );
                }
                return _HotpRow(
                  key: ValueKey(_entryKey(e)),
                  entry: e,
                  selected: wide && _entryKey(e) == _selected,
                  onLongPress: () => _onLongPress(e),
                );
              },
            ),
          ),
      ],
    );
    return PrimaryScrollController(
      // iOS status-bar taps scroll the same list the tab's reselect does.
      controller: TabReselect.controllerFor(ShellBranch.otp),
      child: Scaffold(
        appBar: AppBar(
          title: TitleWithTrialTag(t('two_factor')),
          actions: const [ShellActions()],
        ),
        floatingActionButtonLocation: FloatingTabBar.fabLocation(context),
        floatingActionButton: GradientFab(
          key: const Key('otp.add'),
          onPressed: _add,
          icon: const Icon(Symbols.add_rounded),
          label: Text(t('add_2fa')),
        ),
        body: all.isEmpty
            ? EmptyState(
                icon: Symbols.shield_lock_rounded,
                title: t('no_2fa'),
                message: t('no_2fa_desc'),
                action: FilledButton.icon(
                  key: const Key('otp.empty_add'),
                  onPressed: _add,
                  icon: const Icon(Symbols.add_rounded),
                  label: Text(t('add_2fa')),
                ),
              )
            : wide
            ? Row(
                children: [
                  SizedBox(width: masterListWidth, child: list),
                  const VerticalDivider(width: 1),
                  Expanded(
                    child: selected == null
                        ? EmptyState(
                            icon: Symbols.pin_rounded,
                            title: t('select_a_code'),
                            message: t('select_a_code_desc'),
                          )
                        : _OtpDetail(key: ValueKey(_selected), entry: selected),
                  ),
                ],
              )
            : PageBody(child: list),
      ),
    );
  }
}

String _name(OtpEntry e) => e.item.title.isEmpty ? t('untitled') : e.item.title;

/// The account a code belongs to: the name in its QR code, else the item's account or username.
String? _account(OtpEntry e) {
  final fromCode = e.totp?.label;
  if (fromCode != null && fromCode.isNotEmpty) return fromCode;
  for (final key in ['account', 'username', 'email']) {
    final f = e.item.fields.where((f) => f.id == key).firstOrNull;
    final v = f == null ? null : fieldValue(f);
    if (v is String && v.isNotEmpty) return v;
  }
  return null;
}

class _Row extends ConsumerWidget {
  const _Row({
    required this.entry,
    required this.code,
    required this.trailing,
    this.onTap,
    this.onLongPress,
    this.codeStyle,
    this.selected = false,
  });
  final OtpEntry entry;
  final Widget code;
  final Widget trailing;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final TextStyle? codeStyle;
  final bool selected;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final repo = ref.watch(vaultRepositoryProvider);
    final account = _account(entry);
    return Material(
      color: selected
          ? theme.colorScheme.primary.withValues(alpha: 0.10)
          : Colors.transparent,
      child: InkWell(
        onTap: onTap,
        onLongPress: onLongPress,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
          child: Row(
            children: [
              ItemAvatar(
                template: repo?.templateFor(entry.item),
                title: _name(entry),
                item: entry.item,
                vaultId: entry.vaultId,
                issuer: entry.totp?.issuer,
                size: 44,
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text.rich(
                      TextSpan(
                        children: [
                          TextSpan(
                            text: _name(entry),
                            style: const TextStyle(fontWeight: FontWeight.w600),
                          ),
                          if (account != null)
                            TextSpan(
                              text: '  $account',
                              style: TextStyle(
                                color: theme.colorScheme.onSurfaceVariant,
                              ),
                            ),
                        ],
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodyMedium,
                    ),
                    const SizedBox(height: 2),
                    DefaultTextStyle.merge(style: codeStyle, child: code),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              trailing,
            ],
          ),
        ),
      ),
    );
  }
}

/// Liso Cloud Free: the entry is listed, its code is Premium. A tap opens the paywall.
class _PremiumRow extends StatelessWidget {
  const _PremiumRow({
    super.key,
    required this.entry,
    this.selected = false,
    this.onSelect,
    this.onLongPress,
  });
  final OtpEntry entry;
  final bool selected;
  final VoidCallback? onSelect;
  final VoidCallback? onLongPress;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return _Row(
      entry: entry,
      selected: selected,
      onLongPress: onLongPress,
      onTap: () {
        onSelect?.call();
        openPremiumPaywall(context, PaywallReason.totp);
      },
      code: const LockedCodeValue(textKey: Key('otp.locked_code')),
      trailing: Tooltip(
        message: t('premium_feature'),
        child: Icon(
          Symbols.lock_rounded,
          color: theme.colorScheme.onSurfaceVariant,
        ),
      ),
    );
  }
}

/// A protected item's code: hidden until the user authenticates, then copied.
class _LockedRow extends ConsumerWidget {
  const _LockedRow({
    super.key,
    required this.entry,
    this.selected = false,
    this.onLongPress,
  });
  final OtpEntry entry;
  final bool selected;
  final VoidCallback? onLongPress;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    return _Row(
      entry: entry,
      selected: selected,
      onLongPress: onLongPress,
      onTap: () async {
        if (!await reauthenticate(
          context,
          ref,
          reason: t('authenticate_to_view'),
        )) {
          return;
        }
        if (!context.mounted) return;
        try {
          final code = entry.totp != null
              ? Otp.totp(entry.totp!)
              : await ref.read(vaultRepositoryProvider)!.nextHotp(entry);
          if (context.mounted) {
            noteTrialOtpUse(ref);
            await copyValue(context, ref, code);
          }
        } on Object catch (e) {
          if (context.mounted) showError(context, e);
        }
      },
      code: const Text('••• •••'),
      codeStyle: otpCodeStyle(
        theme,
        fontSize: 28,
      )?.copyWith(color: theme.colorScheme.onSurfaceVariant),
      trailing: Tooltip(
        message: t('protected'),
        child: Icon(
          Symbols.shield_lock_rounded,
          color: theme.colorScheme.onSurfaceVariant,
        ),
      ),
    );
  }
}

class _TotpRow extends ConsumerWidget {
  const _TotpRow({
    super.key,
    required this.entry,
    this.selected = false,
    this.onSelect,
    this.onLongPress,
  });
  final OtpEntry entry;
  final bool selected;

  /// Wide screens: a tap also shows the code in the side panel.
  final VoidCallback? onSelect;
  final VoidCallback? onLongPress;

  @override
  Widget build(BuildContext context, WidgetRef ref) => Ticker(
    builder: (context) {
      final v = entry.totp!;
      String code;
      try {
        code = Otp.totp(v);
      } on Object {
        code = '';
      }
      final left = code.isEmpty ? 0 : Otp.secondsRemaining(v);
      final nextCode = code.isNotEmpty && left <= 5 ? Otp.nextTotp(v) : null;
      final theme = Theme.of(context);
      return _Row(
        entry: entry,
        selected: selected,
        onLongPress: onLongPress,
        onTap: () {
          onSelect?.call();
          if (code.isNotEmpty) {
            noteTrialOtpUse(ref);
            copyValue(context, ref, code);
          }
        },
        code: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(code.isEmpty ? t('invalid_otp_secret') : TotpTile.group(code)),
            if (nextCode != null)
              Text(
                t(
                  'next_code_preview',
                  args: {'code': TotpTile.group(nextCode)},
                ),
                style: theme.textTheme.labelSmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
          ],
        ),
        codeStyle: code.isEmpty
            ? TextStyle(color: theme.colorScheme.error)
            : otpCodeStyle(theme, urgent: left <= 5, fontSize: 28),
        trailing: code.isEmpty
            ? const SizedBox()
            : OtpCountdown(left: left, period: v.period),
      );
    },
  );
}

class _HotpRow extends ConsumerStatefulWidget {
  const _HotpRow({
    super.key,
    required this.entry,
    this.selected = false,
    this.onLongPress,
  });
  final OtpEntry entry;
  final bool selected;
  final VoidCallback? onLongPress;

  @override
  ConsumerState<_HotpRow> createState() => _HotpRowState();
}

class _HotpRowState extends ConsumerState<_HotpRow> {
  String? _code;
  bool _busy = false;

  /// Advances the counter (a write): one at a time, with errors shown.
  Future<void> _next() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final code = await ref
          .read(vaultRepositoryProvider)!
          .nextHotp(widget.entry);
      if (!mounted) return;
      setState(() => _code = code);
      noteTrialOtpUse(ref);
      await copyValue(context, ref, code);
    } on Object catch (e) {
      if (mounted) showError(context, e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    // Next code writes the new counter, which viewers of a shared vault cannot do.
    final writable =
        ref.watch(vaultRepositoryProvider)?.canWrite(widget.entry.vaultId) ==
        true;
    return _Row(
      entry: widget.entry,
      selected: widget.selected,
      onLongPress: widget.onLongPress,
      onTap: _code == null ? null : () => copyValue(context, ref, _code!),
      code: Text(
        _code == null
            ? t('hotp_counter', args: {'n': '${widget.entry.hotp!.counter}'})
            : TotpTile.group(_code!),
      ),
      codeStyle: _code == null
          ? theme.textTheme.bodyMedium?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            )
          : otpCodeStyle(theme, fontSize: 28),
      trailing: FilledButton.tonal(
        // Tonal, not the gradient of primary filled buttons.
        style: ButtonStyle(
          backgroundBuilder: (_, _, child) => child!,
          backgroundColor: WidgetStatePropertyAll(
            theme.colorScheme.primary.withValues(alpha: 0.16),
          ),
          foregroundColor: WidgetStatePropertyAll(theme.colorScheme.primary),
          minimumSize: const WidgetStatePropertyAll(Size(0, 40)),
        ),
        onPressed: writable && !_busy ? _next : null,
        child: Text(t('next_code')),
      ),
    );
  }
}

/// The otpauth:// link of an entry, named after the item, for moving it to another app.
String otpUri(OtpEntry e) {
  final account = _account(e);
  if (e.totp != null) {
    final v = e.totp!;
    return Otp.formatTotpUri(
      TotpValue(
        secret: v.secret,
        algorithm: v.algorithm,
        digits: v.digits,
        period: v.period,
        issuer: (v.issuer?.isNotEmpty ?? false) ? v.issuer : _name(e),
        label: (v.label?.isNotEmpty ?? false) ? v.label : account,
      ),
    );
  }
  return Otp.formatHotpUri(e.hotp!, issuer: _name(e), label: account);
}

bool _isAuthenticatorItem(OtpEntry e) =>
    e.item.template.templateId == 'liso.authenticator';

/// Rename / Show QR Code / Open Item / Delete, from a long-press on phones and the side
/// panel on wide screens. Returns after the chosen action finished.
Future<void> runOtpAction(
  BuildContext context,
  WidgetRef ref,
  OtpEntry e,
  String action,
) async {
  final liso = ref.read(lisoProvider).requireValue;
  try {
    switch (action) {
      case 'copy':
        if (!ref.read(premiumProvider)) {
          openPremiumPaywall(context, PaywallReason.totp);
          return;
        }
        if (e.item.protected &&
            !await reauthenticate(
              context,
              ref,
              reason: t('authenticate_to_view'),
            )) {
          return;
        }
        if (!context.mounted) return;
        final code = e.totp != null
            ? Otp.totp(e.totp!)
            : await ref.read(vaultRepositoryProvider)!.nextHotp(e);
        if (context.mounted) {
          noteTrialOtpUse(ref);
          await copyValue(context, ref, code);
        }
      case 'rename':
        if (!_isAuthenticatorItem(e)) {
          await context.push('/vault/edit/${e.vaultId}/${e.item.id}');
          return;
        }
        final r = await _renameDialog(context, _name(e), _account(e) ?? '');
        if (r == null) return;
        final fields = [
          for (final f in e.item.fields)
            switch (f.id) {
              'issuer' => {...f.toJson(), 'value': r.$1},
              'account' => {...f.toJson(), 'value': r.$2},
              _ => f.toJson(),
            },
        ];
        await liso.items.save(
          e.vaultId,
          patchItem(e.item, {'title': r.$1, 'fields': fields}),
        );
      case 'qr':
        if (!await reauthenticate(context, ref, reason: t('show_qr_code'))) {
          return;
        }
        if (!context.mounted) return;
        await showResponsiveDialog<void>(
          context,
          builder: (c, isSheet) => AdaptiveDialogSurface(
            isSheet: isSheet,
            title: Text(t('transfer_2fa')),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(t('transfer_2fa_desc')),
                  const SizedBox(height: 16),
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(16),
                    ),
                    child: QrImageView(
                      key: const Key('otp.qr'),
                      data: otpUri(e),
                      size: 220,
                      backgroundColor: Colors.white,
                    ),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(c),
                child: Text(t('done')),
              ),
            ],
          ),
        );
      case 'open':
        context.go('/vault/item/${e.vaultId}/${e.item.id}');
      case 'delete':
        final authenticator = _isAuthenticatorItem(e);
        final ok = await confirmDialog(
          context,
          title: authenticator ? t('delete_2fa') : t('remove_2fa'),
          message: authenticator
              ? t('delete_2fa_desc', args: {'name': _name(e)})
              : t('remove_2fa_desc', args: {'name': _name(e)}),
          confirmLabel: authenticator ? t('delete') : t('remove'),
          destructive: true,
        );
        if (!ok) return;
        if (authenticator) {
          await liso.items.trash(e.vaultId, e.item.id);
          if (context.mounted) {
            showSnack(
              context,
              t('moved_to_trash'),
              onAction: () => liso.items.restore(e.vaultId, e.item.id),
            );
          }
        } else {
          await liso.items.setField(e.vaultId, e.item.id, e.fieldId, null);
        }
    }
  } on Object catch (err) {
    if (context.mounted) showError(context, err);
  }
}

Future<(String, String)?> _renameDialog(
  BuildContext context,
  String name,
  String account,
) {
  return showResponsiveDialog<(String, String)>(
    context,
    builder: (c, isSheet) =>
        _RenameDialog(isSheet: isSheet, name: name, account: account),
  );
}

class _RenameDialog extends StatefulWidget {
  const _RenameDialog({
    required this.isSheet,
    required this.name,
    required this.account,
  });
  final bool isSheet;
  final String name;
  final String account;

  @override
  State<_RenameDialog> createState() => _RenameDialogState();
}

class _RenameDialogState extends State<_RenameDialog> {
  late final _name = TextEditingController(text: widget.name);
  late final _account = TextEditingController(text: widget.account);

  @override
  void dispose() {
    _name.dispose();
    _account.dispose();
    super.dispose();
  }

  void _done() {
    if (_name.text.trim().isEmpty) return;
    Navigator.pop(context, (_name.text.trim(), _account.text.trim()));
  }

  @override
  Widget build(BuildContext context) => AdaptiveDialogSurface(
    isSheet: widget.isSheet,
    title: Text(t('rename')),
    content: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        TextField(
          key: const Key('otp.rename.name'),
          controller: _name,
          autofocus: true,
          textCapitalization: TextCapitalization.words,
          textInputAction: TextInputAction.next,
          decoration: InputDecoration(labelText: t('otp_service')),
        ),
        const SizedBox(height: 12),
        TextField(
          key: const Key('otp.rename.account'),
          controller: _account,
          keyboardType: TextInputType.emailAddress,
          autocorrect: false,
          enableSuggestions: false,
          textCapitalization: TextCapitalization.none,
          textInputAction: TextInputAction.done,
          decoration: InputDecoration(labelText: t('account')),
          onSubmitted: (_) => _done(),
        ),
      ],
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: Text(t('cancel')),
      ),
      FilledButton(
        key: const Key('otp.rename.save'),
        onPressed: _done,
        child: Text(t('save')),
      ),
    ],
  );
}

/// The actions sheet for a code (long-press on phones).
Future<void> showOtpActions(
  BuildContext context,
  WidgetRef ref,
  OtpEntry e,
) async {
  final writable =
      ref.read(vaultRepositoryProvider)?.canWrite(e.vaultId) ?? false;
  final action = await showAdaptiveSheet<String>(
    context,
    title: _name(e),
    builder: (c) => ListView(
      shrinkWrap: true,
      padding: const EdgeInsets.only(bottom: 16),
      children: [
        for (final (key, icon, label) in _otpActions(e, writable))
          ListTile(
            key: Key('otp.action.$key'),
            leading: Icon(
              icon,
              color: key == 'delete' ? Theme.of(c).colorScheme.error : null,
            ),
            title: Text(
              label,
              style: key == 'delete'
                  ? TextStyle(color: Theme.of(c).colorScheme.error)
                  : null,
            ),
            onTap: () => Navigator.pop(c, key),
          ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
          child: Row(
            children: [
              Expanded(
                child: Tooltip(
                  message: fullDateTime(e.item.updatedAt),
                  child: Text(
                    '${t('modified')}: ${timeAgo(e.item.updatedAt)}',
                    style: Theme.of(c).textTheme.bodySmall?.copyWith(
                      color: Theme.of(c).colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
              ),
              Tooltip(
                message: fullDateTime(e.item.createdAt),
                child: Text(
                  '${t('created')}: ${humaneDate(DateTime.fromMillisecondsSinceEpoch(e.item.createdAt))}',
                  style: Theme.of(c).textTheme.bodySmall?.copyWith(
                    color: Theme.of(c).colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    ),
  );
  if (action != null && context.mounted) {
    await runOtpAction(context, ref, e, action);
  }
}

List<(String, IconData, String)> _otpActions(OtpEntry e, bool writable) => [
  ('copy', Symbols.content_copy_rounded, t('copy_code')),
  if (writable)
    (
      'rename',
      Symbols.edit_rounded,
      _isAuthenticatorItem(e) ? t('rename') : t('edit'),
    ),
  ('qr', Symbols.qr_code_2_rounded, t('show_qr_code')),
  ('open', Symbols.open_in_new_rounded, t('open_item')),
  if (writable)
    (
      'delete',
      Symbols.delete_rounded,
      _isAuthenticatorItem(e) ? t('delete') : t('remove_2fa'),
    ),
];

/// The side panel on wide screens: a large live code and everything about it.
class _OtpDetail extends ConsumerWidget {
  const _OtpDetail({super.key, required this.entry});
  final OtpEntry entry;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final e = entry;
    final repo = ref.watch(vaultRepositoryProvider);
    final writable = repo?.canWrite(e.vaultId) ?? false;
    final account = _account(e);
    final locked = e.item.protected;
    final premium = ref.watch(premiumProvider);
    final algorithm = (e.totp?.algorithm ?? e.hotp!.algorithm).name
        .toUpperCase()
        .replaceAll('SHA', 'SHA-');
    return ListView(
      padding: EdgeInsets.fromLTRB(24, 24, 24, bottomInset(context, extra: 32)),
      children: [
        Row(
          children: [
            ItemAvatar(
              template: repo?.templateFor(e.item),
              title: _name(e),
              item: e.item,
              vaultId: e.vaultId,
              issuer: e.totp?.issuer,
              size: 64,
            ),
            const SizedBox(width: 18),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    _name(e),
                    style: theme.textTheme.headlineSmall?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  if (account != null)
                    Text(
                      account,
                      style: theme.textTheme.bodyLarge?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
        const SizedBox(height: 24),
        FieldGroup(
          children: [
            if (locked)
              FieldRow(
                label: t('protected'),
                value: Text(t('protected_item_desc')),
                valueStyle: theme.textTheme.bodyMedium,
              )
            else if (!premium)
              LockedOtpRow(label: t('one_time_code'))
            else if (e.totp != null)
              Ticker(
                builder: (context) {
                  final v = e.totp!;
                  String code;
                  try {
                    code = Otp.totp(v);
                  } on Object {
                    code = '';
                  }
                  final left = code.isEmpty ? 0 : Otp.secondsRemaining(v);
                  final nextCode = code.isNotEmpty && left <= 5
                      ? Otp.nextTotp(v)
                      : null;
                  return Padding(
                    padding: const EdgeInsets.fromLTRB(20, 20, 20, 20),
                    child: Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                code.isEmpty
                                    ? t('invalid_otp_secret')
                                    : TotpTile.group(code),
                                key: const Key('otp.detail.code'),
                                style: otpCodeStyle(
                                  theme,
                                  urgent: left <= 5,
                                  fontSize: 44,
                                ),
                              ),
                              if (nextCode != null)
                                Text(
                                  t(
                                    'next_code_preview',
                                    args: {'code': TotpTile.group(nextCode)},
                                  ),
                                  style: theme.textTheme.labelMedium?.copyWith(
                                    color: scheme.onSurfaceVariant,
                                    fontFeatures: const [
                                      FontFeature.tabularFigures(),
                                    ],
                                  ),
                                ),
                            ],
                          ),
                        ),
                        if (code.isNotEmpty)
                          OtpCountdown(left: left, period: v.period, size: 52),
                      ],
                    ),
                  );
                },
              )
            else
              FieldRow(
                label: t('one_time_code'),
                value: Text(
                  t('hotp_counter', args: {'n': '${e.hotp!.counter}'}),
                ),
              ),
          ],
        ),
        const SizedBox(height: 16),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final (key, icon, label) in _otpActions(e, writable))
              if (key == 'copy')
                FilledButton.icon(
                  key: Key('otp.detail.$key'),
                  onPressed: () => runOtpAction(context, ref, e, key),
                  icon: Icon(icon),
                  label: Text(label),
                )
              else
                OutlinedButton.icon(
                  key: Key('otp.detail.$key'),
                  style: key == 'delete'
                      ? OutlinedButton.styleFrom(foregroundColor: scheme.error)
                      : null,
                  onPressed: () => runOtpAction(context, ref, e, key),
                  icon: Icon(icon),
                  label: Text(label),
                ),
          ],
        ),
        const SizedBox(height: 24),
        FieldGroup(
          children: [
            FieldRow(
              label: t('otp_type'),
              value: Text(
                e.totp != null ? t('otp_time_based') : t('otp_counter_based'),
              ),
            ),
            FieldRow(
              label: t('otp_digits'),
              value: Text('${e.totp?.digits ?? e.hotp!.digits}'),
            ),
            if (e.totp != null)
              FieldRow(
                label: t('otp_interval'),
                value: Text(tp('seconds_n', e.totp!.period)),
              ),
            FieldRow(label: t('otp_algorithm'), value: Text(algorithm)),
            if ((repo?.vaults().length ?? 0) > 1)
              FieldRow(
                label: t('vault'),
                value: Text(repo!.vaultName(e.vaultId)),
              ),
            Tooltip(
              message: fullDateTime(e.item.updatedAt),
              child: FieldRow(
                label: t('modified'),
                value: Text(timeAgo(e.item.updatedAt)),
              ),
            ),
            Tooltip(
              message: fullDateTime(e.item.createdAt),
              child: FieldRow(
                label: t('created'),
                value: Text(
                  humaneDate(
                    DateTime.fromMillisecondsSinceEpoch(e.item.createdAt),
                  ),
                ),
              ),
            ),
          ],
        ),
      ],
    );
  }
}

/// Creates an Authenticator item (`liso.authenticator`) for a code set up in [showOtpSetup].
Future<ItemRecord> createOtpItem(Liso liso, OtpAuth a, {String? vaultId}) {
  final targetVault =
      vaultId ??
      (liso.travelMode.isEnabled &&
              !liso.travelMode.isVaultSafe(liso.personalVaultId)
          ? (liso.travelMode.visibleVaultIds().firstOrNull ??
                liso.personalVaultId)
          : liso.personalVaultId);
  return liso.items.create(
    vaultId: targetVault,
    templateId: 'liso.authenticator',
    title: a.issuer ?? a.label ?? t('two_factor'),
    values: {
      'issuer': a.issuer ?? '',
      'account': a.label ?? '',
      if (a.totp != null) 'totp': a.totp!.toJson(),
      if (a.hotp != null) 'hotp': a.hotp!.toJson(),
    },
  );
}

/// Creates an Authenticator item from an `otpauth://` URI, or from a bare base32 secret (the
/// "enter this key manually" text sites show next to the QR code).
Future<ItemRecord> addOtpFromUri(Liso liso, String uri) =>
    createOtpItem(liso, parseOtpInput(uri));
