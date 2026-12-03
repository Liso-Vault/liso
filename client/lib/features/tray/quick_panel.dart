// SPDX-License-Identifier: AGPL-3.0-only
import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:liso_contracts/liso_contracts.dart' show TotpValue;
import 'package:liso_sdk/liso_sdk.dart';
import 'package:material_ui/material_ui.dart';
import 'package:material_symbols_icons/symbols.dart';

import '../../l10n/l10n.dart';
import '../../state/providers.dart';
import '../../state/vault_repository.dart';
import '../../ui/dialogs.dart';
import '../../ui/icons.dart';
import '../../ui/segmented.dart';
import '../../ui/snack.dart';
import '../../ui/widgets.dart';
import '../vault/field_views.dart';
import 'quick_panel_controller.dart';
import 'quick_panel_entries.dart';
import 'quick_unlock_view.dart';

/// The quick panel window's content: its own navigator (re-authentication dialogs open inside
/// the panel) and messenger, on the app theme.
class QuickPanelWindow extends StatelessWidget {
  const QuickPanelWindow({super.key});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return ColoredBox(
      color: scheme.surface,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(12),
        child: ScaffoldMessenger(
          child: Navigator(
            onGenerateRoute: (_) => PageRouteBuilder<void>(
              transitionDuration: Duration.zero,
              pageBuilder: (_, _, _) => const QuickPanel(),
            ),
          ),
        ),
      ),
    );
  }
}

/// Locked: only the unlock view, no items. Unlocked: search, tabs, rows and the footer.
class QuickPanel extends ConsumerWidget {
  const QuickPanel({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(lisoStateProvider);
    return Scaffold(
      key: const Key('quick.panel'),
      body: switch (state) {
        LisoState.unlocked => const QuickPanelBody(),
        LisoState.locked => const QuickUnlockView(),
        _ => const QuickSetUpView(),
      },
    );
  }
}

/// Is the shortcut modifier (⌘ on macOS, Ctrl elsewhere) down?
bool _primaryModifier() => defaultTargetPlatform == TargetPlatform.macOS
    ? HardwareKeyboard.instance.isMetaPressed
    : HardwareKeyboard.instance.isControlPressed;

class QuickPanelBody extends ConsumerStatefulWidget {
  const QuickPanelBody({super.key});

  @override
  ConsumerState<QuickPanelBody> createState() => _QuickPanelBodyState();
}

class _QuickPanelBodyState extends ConsumerState<QuickPanelBody> {
  final _search = TextEditingController();
  final _searchFocus = FocusNode(debugLabel: 'quick.search');
  final _scroll = ScrollController();
  late QuickTab _tab;
  int _selected = 0;
  bool _busy = false;
  String? _status;

  static const double _rowHeight = 64;

  @override
  void initState() {
    super.initState();
    final hasFavorites = ref
        .read(itemsProvider(const ItemFilter(favorites: true)))
        .isNotEmpty;
    _tab = hasFavorites ? QuickTab.favorites : QuickTab.all;
  }

  @override
  void dispose() {
    _search.dispose();
    _searchFocus.dispose();
    _scroll.dispose();
    super.dispose();
  }

  List<QuickEntry> get _entries =>
      ref.read(quickEntriesProvider((_tab, _search.text)));

  void _select(int i, int count) {
    if (count == 0) return;
    final next = i.clamp(0, count - 1);
    setState(() => _selected = next);
    if (!_scroll.hasClients) return;
    final top = next * _rowHeight;
    final view = _scroll.position.viewportDimension;
    final off = _scroll.offset;
    if (top < off) {
      _scroll.jumpTo(top);
    } else if (top + _rowHeight > off + view) {
      _scroll.jumpTo(top + _rowHeight - view);
    }
  }

  KeyEventResult _onKey(FocusNode _, KeyEvent e) {
    if (e is! KeyDownEvent && e is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final entries = _entries;
    final current = entries.isEmpty
        ? null
        : entries[_selected.clamp(0, entries.length - 1)];
    final key = e.logicalKey;
    if (key == LogicalKeyboardKey.arrowDown) {
      _select(_selected + 1, entries.length);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowUp) {
      _select(_selected - 1, entries.length);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.escape) {
      unawaited(ref.read(quickPanelProvider.notifier).hide());
      return KeyEventResult.handled;
    }
    if (e is KeyRepeatEvent) return KeyEventResult.ignored;
    if (key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter) {
      final p = current?.primary;
      if (current != null && p != null) unawaited(_copy(current, p));
      return KeyEventResult.handled;
    }
    if (_primaryModifier()) {
      if (key == LogicalKeyboardKey.keyC) {
        // Copying selected search text keeps working.
        if (!_search.selection.isCollapsed) return KeyEventResult.ignored;
        if (current != null && current.can(QuickCopy.password)) {
          unawaited(_copy(current, QuickCopy.password));
        }
        return KeyEventResult.handled;
      }
      if (key == LogicalKeyboardKey.keyB) {
        if (current != null && current.can(QuickCopy.username)) {
          unawaited(_copy(current, QuickCopy.username));
        }
        return KeyEventResult.handled;
      }
      if (key == LogicalKeyboardKey.keyO) {
        if (current != null) unawaited(_open(current));
        return KeyEventResult.handled;
      }
    }
    return KeyEventResult.ignored;
  }

  /// 2FA codes are Premium on Liso Cloud Free: the paywall, in the main window.
  Future<void> _upgrade() => ref
      .read(quickPanelProvider.notifier)
      .openMain(location: quickCodesPaywallLocation);

  Future<void> _open(QuickEntry e) => ref
      .read(quickPanelProvider.notifier)
      .openMain(location: '/vault/item/${e.vi.vaultId}/${e.item.id}');

  /// Touch ID / Windows Hello before a password copy (setting); without biometrics on this
  /// device, the usual re-authentication.
  Future<bool> _passwordAuth() async {
    final liso = ref.read(lisoProvider).requireValue;
    if (liso.biometricUsable) {
      try {
        return await liso.verifyBiometric(reason: t('authenticate'));
      } on Object {
        return false;
      }
    }
    if (!mounted) return false;
    return reauthenticate(context, ref, reason: t('authenticate'));
  }

  Future<void> _copy(QuickEntry e, QuickCopy kind) async {
    if (_busy) return;
    final ctl = ref.read(quickPanelProvider.notifier);
    if (kind == QuickCopy.code && e.codeLocked) {
      await _upgrade();
      return;
    }
    setState(() => _busy = true);
    try {
      if (e.protected) {
        // Protected items: fresh re-authentication before any copy, every time.
        final ok = await ctl.holdOpen(
          () => reauthenticate(context, ref, reason: t('authenticate_to_view')),
        );
        if (!ok || !mounted) return;
      } else if (kind == QuickCopy.password &&
          ref.read(quickPanelProvider).passwordAuth) {
        final ok = await ctl.holdOpen(_passwordAuth);
        if (!ok || !mounted) return;
      }
      final value = await _value(e, kind);
      if (value == null || value.isEmpty || !mounted) return;
      await ref.read(clipboardProvider).copy(value);
      ref.read(quickRecentProvider.notifier).used(e.itemKey);
      if (!mounted) return;
      setState(() => _status = t('copied_to_clipboard'));
      // A moment to see it worked, then back to the app the user came from.
      await Future<void>.delayed(const Duration(milliseconds: 450));
      if (mounted) await ctl.hide();
    } on Object catch (err) {
      if (mounted) setState(() => _status = describeError(err));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<String?> _value(QuickEntry e, QuickCopy kind) async {
    switch (kind) {
      case QuickCopy.username:
        return e.username;
      case QuickCopy.password:
        return e.password;
      case QuickCopy.code:
        final otp = e.otp;
        if (otp == null) return null;
        if (otp.totp != null) return Otp.totp(otp.totp!);
        return ref.read(vaultRepositoryProvider)?.nextHotp(otp);
    }
  }

  void _setTab(QuickTab tab) => setState(() {
    _tab = tab;
    _selected = 0;
    if (_scroll.hasClients) _scroll.jumpTo(0);
    _searchFocus.requestFocus();
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final entries = ref.watch(quickEntriesProvider((_tab, _search.text)));
    final selected = entries.isEmpty
        ? -1
        : _selected.clamp(0, entries.length - 1);
    return Focus(
      onKeyEvent: _onKey,
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 12, 12, 8),
            child: TextField(
              key: const Key('quick.search'),
              controller: _search,
              focusNode: _searchFocus,
              autofocus: true,
              autocorrect: false,
              textInputAction: TextInputAction.search,
              decoration: InputDecoration(
                isDense: true,
                prefixIcon: const Icon(Symbols.search_rounded),
                hintText: t('search_items'),
              ),
              onChanged: (_) => setState(() {
                _selected = 0;
                if (_scroll.hasClients) _scroll.jumpTo(0);
              }),
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Segmented<QuickTab>(
              key: const Key('quick.tabs'),
              segments: {
                QuickTab.favorites: t('favorites'),
                QuickTab.recent: t('sort_recent'),
                QuickTab.all: t('all'),
                QuickTab.otp: t('two_factor'),
              },
              value: _tab,
              onChanged: _setTab,
            ),
          ),
          const SizedBox(height: 6),
          Expanded(
            child: entries.isEmpty
                ? Center(
                    child: Text(
                      _search.text.trim().isEmpty
                          ? t('quick_panel_empty')
                          : t('no_results'),
                      key: const Key('quick.empty'),
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  )
                : ListView.builder(
                    key: const Key('quick.list'),
                    controller: _scroll,
                    itemExtent: _rowHeight,
                    itemCount: entries.length,
                    itemBuilder: (context, i) => QuickRow(
                      key: ValueKey('quick.row.${entries[i].key}'),
                      entry: entries[i],
                      selected: i == selected,
                      onTap: () {
                        setState(() => _selected = i);
                        final p = entries[i].primary;
                        if (p != null) unawaited(_copy(entries[i], p));
                      },
                      onCopy: (kind) {
                        setState(() => _selected = i);
                        unawaited(_copy(entries[i], kind));
                      },
                    ),
                  ),
          ),
          const Divider(height: 1),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
            child: Row(
              children: [
                TextButton.icon(
                  key: const Key('quick.open_liso'),
                  onPressed: () =>
                      ref.read(quickPanelProvider.notifier).openMain(),
                  icon: const Icon(Symbols.open_in_new_rounded, size: 18),
                  label: Text(t('open_liso')),
                ),
                Expanded(
                  child: Text(
                    _status ?? '',
                    key: const Key('quick.status'),
                    textAlign: TextAlign.center,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.labelMedium?.copyWith(
                      color: scheme.primary,
                    ),
                  ),
                ),
                TextButton.icon(
                  key: const Key('quick.lock'),
                  onPressed: () => ref.read(quickPanelProvider.notifier).lock(),
                  icon: const Icon(Symbols.lock_rounded, size: 18),
                  label: Text(t('lock')),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// One row: avatar, title, account (never for protected items), the live code with its
/// countdown when the item has one, and copy buttons.
class QuickRow extends ConsumerWidget {
  const QuickRow({
    super.key,
    required this.entry,
    required this.selected,
    required this.onTap,
    required this.onCopy,
  });

  final QuickEntry entry;
  final bool selected;
  final VoidCallback onTap;
  final ValueChanged<QuickCopy> onCopy;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final repo = ref.watch(vaultRepositoryProvider);
    final e = entry;
    final subtitle = e.protected ? t('protected') : (e.username ?? '');
    Widget button(QuickCopy kind, IconData icon, String tip) => IconButton(
      key: Key('quick.copy.${kind.name}.${e.key}'),
      tooltip: tip,
      visualDensity: VisualDensity.compact,
      iconSize: 20,
      onPressed: () => onCopy(kind),
      icon: Icon(icon),
    );
    return Material(
      color: selected
          ? scheme.primary.withValues(alpha: 0.12)
          : Colors.transparent,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: Row(
            children: [
              ItemAvatar(
                template: repo?.templateFor(e.item),
                title: e.item.title,
                size: 36,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      e.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    if (subtitle.isNotEmpty)
                      Text(
                        subtitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                  ],
                ),
              ),
              if (e.otp?.totp != null && !e.protected && !e.codeLocked)
                _LiveCode(value: e.otp!.totp!),
              // Liso Cloud Free: no code, a lock and "Upgrade" (2FA tab rows).
              if (e.codeLocked && e.otpRow) ...[
                Icon(
                  Symbols.lock_rounded,
                  key: Key('quick.code_locked.${e.key}'),
                  size: 18,
                  color: scheme.onSurfaceVariant,
                ),
                TextButton(
                  key: Key('quick.upgrade.${e.key}'),
                  onPressed: () => onCopy(QuickCopy.code),
                  child: Text(t('upgrade')),
                ),
              ],
              if (e.protected && e.hasCode && !e.codeLocked)
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                  child: Icon(
                    Symbols.shield_lock_rounded,
                    size: 18,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              if (e.can(QuickCopy.username))
                button(
                  QuickCopy.username,
                  Symbols.person_rounded,
                  t('copy_username'),
                ),
              if (e.can(QuickCopy.password))
                button(
                  QuickCopy.password,
                  Symbols.key_rounded,
                  t('copy_password'),
                ),
              if (e.can(QuickCopy.code))
                button(QuickCopy.code, Symbols.pin_rounded, t('copy_code')),
            ],
          ),
        ),
      ),
    );
  }
}

class _LiveCode extends StatelessWidget {
  const _LiveCode({required this.value});
  final TotpValue value;

  @override
  Widget build(BuildContext context) => Ticker(
    builder: (context) {
      String code;
      try {
        code = Otp.totp(value);
      } on Object {
        return const SizedBox();
      }
      final left = Otp.secondsRemaining(value);
      final theme = Theme.of(context);
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            TotpTile.group(code),
            style: otpCodeStyle(theme, urgent: left <= 5, fontSize: 15),
          ),
          const SizedBox(width: 6),
          OtpCountdown(left: left, period: value.period, size: 22),
          const SizedBox(width: 2),
        ],
      );
    },
  );
}
