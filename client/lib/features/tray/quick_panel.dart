// SPDX-License-Identifier: AGPL-3.0-only
import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart' show DateFormat;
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
import '../agents/agents_controller.dart';
import '../vault/field_views.dart';
import 'quick_item_view.dart';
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
class QuickPanel extends ConsumerStatefulWidget {
  const QuickPanel({super.key});

  @override
  ConsumerState<QuickPanel> createState() => _QuickPanelState();
}

class _QuickPanelState extends ConsumerState<QuickPanel> {
  bool _lockedWhileOpen = false;

  @override
  Widget build(BuildContext context) {
    ref.listen(lisoStateProvider, (prev, next) {
      if (prev == LisoState.unlocked && next == LisoState.locked) {
        if (!_lockedWhileOpen) setState(() => _lockedWhileOpen = true);
      } else if (next == LisoState.unlocked && _lockedWhileOpen) {
        setState(() => _lockedWhileOpen = false);
      }
    });
    final state = ref.watch(lisoStateProvider);
    return Scaffold(
      key: const Key('quick.panel'),
      body: Column(
        children: [
          const _AgentTrustBanner(),
          Expanded(
            child: switch (state) {
              LisoState.unlocked => const QuickPanelBody(),
              LisoState.locked => QuickUnlockView(
                autoPrompt: !_lockedWhileOpen,
              ),
              _ => const QuickSetUpView(),
            },
          ),
        ],
      ),
    );
  }
}

/// "Profile "agent" is trusted until 18:00 · Revoke" while an agent is trusted, so silent agent
/// access is visible from the menu bar too.
class _AgentTrustBanner extends ConsumerWidget {
  const _AgentTrustBanner();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final trusts = ref.watch(
      agentsProvider.select((s) => s.snapshot?.trusts ?? const []),
    );
    if (trusts.isEmpty) return const SizedBox.shrink();
    final scheme = Theme.of(context).colorScheme;
    final fmt = DateFormat.Hm();
    return Material(
      color: scheme.secondaryContainer,
      child: Column(
        children: [
          for (final tr in trusts)
            ListTile(
              key: ValueKey('quick.trust.${tr.profile}'),
              dense: true,
              leading: Icon(
                Symbols.verified_user_rounded,
                color: scheme.onSecondaryContainer,
              ),
              title: Text(
                t(
                  'agents_trusted_until',
                  args: {'profile': tr.profile, 'time': fmt.format(tr.until)},
                ),
                style: TextStyle(color: scheme.onSecondaryContainer),
              ),
              trailing: TextButton(
                onPressed: () {
                  if (ref
                      .read(agentsProvider.notifier)
                      .revokeTrust(tr.profile)) {
                    showSnack(context, t('agents_trust_revoked'));
                  }
                },
                child: Text(t('agents_trust_revoke')),
              ),
            ),
        ],
      ),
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
  final _itemFocus = FocusNode(debugLabel: 'quick.item');
  late QuickTab _tab;
  int _selected = 0;
  bool _busy = false;
  String? _status;

  /// The title of the item just copied: a "Copied" confirmation covers the panel for a moment
  /// before it closes.
  String? _copied;

  /// The item open in the panel (a click on a row), or null for the list.
  QuickEntry? _detail;

  /// The item the user authenticated for while it is open (protected items, the password
  /// setting): its copies and reveals do not ask again. Forgotten when it closes.
  String? _authedKey;

  static const double _rowHeight = 56;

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
    _itemFocus.dispose();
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
    final detail = _detail;
    final current =
        detail ??
        (entries.isEmpty
            ? null
            : entries[_selected.clamp(0, entries.length - 1)]);
    final key = e.logicalKey;
    if (detail != null) {
      if (key == LogicalKeyboardKey.escape) {
        _closeDetail();
        return KeyEventResult.handled;
      }
    } else if (key == LogicalKeyboardKey.arrowRight &&
        current != null &&
        _search.selection.isCollapsed &&
        _search.selection.baseOffset == _search.text.length) {
      // → opens the selected item (the caret at the end of the search, so editing still works).
      _openDetail(current);
      return KeyEventResult.handled;
    }
    if (detail != null &&
        (key == LogicalKeyboardKey.arrowDown ||
            key == LogicalKeyboardKey.arrowUp)) {
      return KeyEventResult.ignored;
    }
    if (key == LogicalKeyboardKey.arrowDown) {
      _select(_selected + 1, entries.length);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowUp) {
      _select(_selected - 1, entries.length);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.escape) {
      // Esc clears a search first, then closes (like Spotlight).
      if (_search.text.isNotEmpty) {
        _clearSearch();
      } else {
        unawaited(ref.read(quickPanelProvider.notifier).hide());
      }
      return KeyEventResult.handled;
    }
    if (e is KeyRepeatEvent) return KeyEventResult.ignored;
    if (detail == null && _primaryModifier()) {
      // ⌘1–⌘4 / Ctrl+1–4: the tabs.
      const digits = [
        LogicalKeyboardKey.digit1,
        LogicalKeyboardKey.digit2,
        LogicalKeyboardKey.digit3,
        LogicalKeyboardKey.digit4,
      ];
      final i = digits.indexOf(key);
      if (i >= 0) {
        _setTab(QuickTab.values[i]);
        return KeyEventResult.handled;
      }
    }
    if (key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter) {
      final p = current?.primary;
      if (current != null && p != null) unawaited(_copy(current, p));
      return KeyEventResult.handled;
    }
    if (_primaryModifier()) {
      if (key == LogicalKeyboardKey.keyC) {
        // Copying selected search text keeps working.
        if (detail == null && !_search.selection.isCollapsed) {
          return KeyEventResult.ignored;
        }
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

  /// The item in the main window (⌘O / Ctrl+O, the open button of an opened item).
  Future<void> _open(QuickEntry e) => ref
      .read(quickPanelProvider.notifier)
      .openMain(location: '/vault/item/${e.vi.vaultId}/${e.item.id}');

  void _clearSearch() => setState(() {
    _search.clear();
    _selected = 0;
    if (_scroll.hasClients) _scroll.jumpTo(0);
    _searchFocus.requestFocus();
  });

  void _openDetail(QuickEntry e) {
    setState(() {
      _detail = e;
      _authedKey = null;
      _status = null;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _detail != null) _itemFocus.requestFocus();
    });
  }

  void _closeDetail() {
    setState(() {
      _detail = null;
      _authedKey = null;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _searchFocus.requestFocus();
    });
  }

  /// Fresh re-authentication for a protected item while it is open.
  Future<void> _authenticateDetail() async {
    final e = _detail;
    if (e == null || _busy) return;
    final ok = await ref
        .read(quickPanelProvider.notifier)
        .holdOpen(
          () => reauthenticate(context, ref, reason: t('authenticate_to_view')),
        );
    if (ok && mounted && _detail?.key == e.key) {
      setState(() => _authedKey = e.itemKey);
    }
  }

  /// Before a hidden value of the open item shows: the password setting asks.
  Future<bool> _revealAuth() async {
    final e = _detail;
    if (e == null) return false;
    if (!ref.read(quickPanelProvider).passwordAuth) return true;
    final ok = await ref
        .read(quickPanelProvider.notifier)
        .holdOpen(_passwordAuth);
    if (ok && mounted) setState(() => _authedKey = e.itemKey);
    return ok;
  }

  /// A line of the open item: the same checks as a row's copy buttons.
  Future<void> _copyField(QuickEntry e, QuickField f) async {
    if (f.isCode && !e.codesAllowed) {
      await _upgrade();
      return;
    }
    await _copyValue(
      e,
      secret: f.sensitive,
      read: () async {
        if (f.totp != null) return Otp.totp(f.totp!);
        if (f.hotp != null) {
          return ref.read(vaultRepositoryProvider)?.nextHotp(f.hotp!);
        }
        return f.text;
      },
    );
  }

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
    if (kind == QuickCopy.code && e.codeLocked) {
      await _upgrade();
      return;
    }
    await _copyValue(
      e,
      secret: kind == QuickCopy.password,
      read: () => _value(e, kind),
    );
  }

  /// Copies what [read] returns, then closes the panel and hands the keyboard back to the
  /// app the user came from (the main window never comes forward for a copy). A protected
  /// item asks for a fresh re-authentication first (unless the user just authenticated for
  /// it while it is open); a [secret] asks when the password setting is on.
  Future<void> _copyValue(
    QuickEntry e, {
    required bool secret,
    required Future<String?> Function() read,
  }) async {
    if (_busy) return;
    final ctl = ref.read(quickPanelProvider.notifier);
    setState(() => _busy = true);
    try {
      final authed = _authedKey == e.itemKey;
      if (e.protected && !authed) {
        final ok = await ctl.holdOpen(
          () => reauthenticate(context, ref, reason: t('authenticate_to_view')),
        );
        if (!ok || !mounted) return;
      } else if (secret &&
          !authed &&
          ref.read(quickPanelProvider).passwordAuth) {
        final ok = await ctl.holdOpen(_passwordAuth);
        if (!ok || !mounted) return;
      }
      final value = await read();
      if (value == null || value.isEmpty || !mounted) return;
      await ref.read(clipboardProvider).copy(value);
      ref.read(quickRecentProvider.notifier).used(e.itemKey);
      if (!mounted) return;
      setState(() {
        _status = null;
        _copied = e.title;
      });
      // A moment to see it worked, then back to the app the user came from.
      await Future<void>.delayed(const Duration(milliseconds: 600));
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

  List<Widget> _list(
    ThemeData theme,
    ColorScheme scheme,
    List<QuickEntry> entries,
    int selected,
  ) => [
    Padding(
      padding: const EdgeInsets.fromLTRB(10, 10, 10, 8),
      child: TextField(
        key: const Key('quick.search'),
        controller: _search,
        focusNode: _searchFocus,
        autofocus: true,
        autocorrect: false,
        textInputAction: TextInputAction.search,
        style: theme.textTheme.bodyMedium,
        decoration:
            InputDecoration(
                  isDense: true,
                  contentPadding: const EdgeInsets.symmetric(vertical: 10),
                  prefixIcon: const Icon(Symbols.search_rounded, size: 20),
                  prefixIconConstraints: const BoxConstraints(minWidth: 40),
                  // The same height with and without the clear button.
                  suffixIconConstraints: const BoxConstraints(
                    minWidth: 36,
                    minHeight: 20,
                  ),
                  suffixIcon: _search.text.isEmpty
                      ? null
                      : IconButton(
                          key: const Key('quick.search.clear'),
                          style: IconButton.styleFrom(
                            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                          ),
                          tooltip: t('clear'),
                          iconSize: 18,
                          padding: EdgeInsets.zero,
                          constraints: const BoxConstraints.tightFor(
                            width: 32,
                            height: 20,
                          ),
                          onPressed: _clearSearch,
                          icon: const Icon(Symbols.close_rounded),
                        ),
                  hintText: t('search_items'),
                )
                .pill(context)
                .copyWith(
                  // Always focused: a permanent ring adds nothing.
                  focusedBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(999),
                    borderSide: BorderSide.none,
                  ),
                ),
        onChanged: (_) => setState(() {
          _selected = 0;
          if (_scroll.hasClients) _scroll.jumpTo(0);
        }),
      ),
    ),
    Padding(
      padding: const EdgeInsets.symmetric(horizontal: 10),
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
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    _search.text.trim().isNotEmpty
                        ? Symbols.search_off_rounded
                        : switch (_tab) {
                            QuickTab.favorites => Symbols.star_rounded,
                            QuickTab.recent => Symbols.history_rounded,
                            QuickTab.otp => Symbols.pin_rounded,
                            QuickTab.all => Symbols.key_rounded,
                          },
                    size: 36,
                    color: scheme.onSurfaceVariant.withValues(alpha: 0.6),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    _search.text.trim().isEmpty
                        ? t('quick_panel_empty')
                        : t('no_results'),
                    key: const Key('quick.empty'),
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ],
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
                onHover: () {
                  if (_selected != i) setState(() => _selected = i);
                },
                onTap: () {
                  setState(() => _selected = i);
                  _openDetail(entries[i]);
                },
                onCopy: (kind) {
                  setState(() => _selected = i);
                  unawaited(_copy(entries[i], kind));
                },
              ),
            ),
    ),
  ];

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final entries = ref.watch(quickEntriesProvider((_tab, _search.text)));
    final selected = entries.isEmpty
        ? -1
        : _selected.clamp(0, entries.length - 1);
    final open = _detail;
    final detail = open == null
        ? null
        : entries.where((x) => x.key == open.key).firstOrNull ?? open;
    final current = detail ?? (selected >= 0 ? entries[selected] : null);
    return Focus(
      onKeyEvent: _onKey,
      child: Stack(
        children: [
          Column(
            children: [
              if (detail != null)
                Expanded(
                  child: Focus(
                    focusNode: _itemFocus,
                    autofocus: true,
                    child: QuickItemView(
                      key: ValueKey('quick.detail.${detail.key}'),
                      entry: detail,
                      authenticated: _authedKey == detail.itemKey,
                      onBack: _closeDetail,
                      onOpen: () => unawaited(_open(detail)),
                      onAuthenticate: _authenticateDetail,
                      onCopy: (f) => unawaited(_copyField(detail, f)),
                      onRevealAuth: _revealAuth,
                      onUpgrade: () => unawaited(_upgrade()),
                    ),
                  ),
                )
              else
                ..._list(theme, scheme, entries, selected),
              const Divider(height: 1),
              _Footer(
                status: _status,
                primary: current?.primary,
                codeLocked: current?.codeLocked ?? false,
                canOpen: detail == null && current != null,
                onOpenLiso: () =>
                    ref.read(quickPanelProvider.notifier).openMain(),
                onLock: () =>
                    ref.read(quickPanelProvider.notifier).lockAndHide(),
              ),
            ],
          ),
          if (_copied != null)
            Positioned.fill(child: _CopiedOverlay(title: _copied!)),
        ],
      ),
    );
  }
}

/// A key cap in the footer hints.
class _KeyCap extends StatelessWidget {
  const _KeyCap(this.label, {this.icon});
  final String label;

  /// Drawn instead of [label] (glyphs like ↵ are missing from some fonts).
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(4),
        border: Border.all(color: scheme.outlineVariant),
      ),
      child: icon != null
          ? Icon(
              icon,
              size: 13,
              color: scheme.onSurfaceVariant,
              semanticLabel: label,
            )
          : Text(
              label,
              style: Theme.of(context).textTheme.labelSmall
                  ?.copyWith(color: scheme.onSurfaceVariant, height: 1.3),
            ),
    );
  }
}

/// The footer: what Enter and → do for the selected row (or an error), Open Liso and Lock.
class _Footer extends StatelessWidget {
  const _Footer({
    required this.status,
    required this.primary,
    required this.codeLocked,
    required this.canOpen,
    required this.onOpenLiso,
    required this.onLock,
  });

  final String? status;
  final QuickCopy? primary;
  final bool codeLocked;
  final bool canOpen;
  final VoidCallback onOpenLiso;
  final VoidCallback onLock;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final hint = theme.textTheme.labelSmall?.copyWith(
      color: scheme.onSurfaceVariant,
    );
    final p = primary;
    final enterLabel = switch (p) {
      QuickCopy.password => t('copy_password'),
      QuickCopy.username => t('copy_username'),
      QuickCopy.code => codeLocked ? t('upgrade') : t('copy_code'),
      null => null,
    };
    return SizedBox(
      height: 40,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10),
        child: Row(
          children: [
            Expanded(
              child: status != null
                  ? Text(
                      status!,
                      key: const Key('quick.status'),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.labelMedium?.copyWith(
                        color: scheme.error,
                      ),
                    )
                  : ClipRect(
                      child: Row(
                        key: const Key('quick.hints'),
                        children: [
                          if (enterLabel != null) ...[
                            const _KeyCap(
                              '↵',
                              icon: Symbols.keyboard_return_rounded,
                            ),
                            const SizedBox(width: 4),
                            Flexible(
                              child: Text(
                                enterLabel,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: hint,
                              ),
                            ),
                          ],
                          if (canOpen) ...[
                            const SizedBox(width: 10),
                            const _KeyCap(
                              '→',
                              icon: Symbols.arrow_forward_rounded,
                            ),
                            const SizedBox(width: 4),
                            Text(t('open'), style: hint),
                          ],
                        ],
                      ),
                    ),
            ),
            IconButton(
              key: const Key('quick.open_liso'),
              tooltip: t('open_liso'),
              iconSize: 18,
              visualDensity: VisualDensity.compact,
              onPressed: onOpenLiso,
              icon: const Icon(Symbols.open_in_new_rounded),
            ),
            IconButton(
              key: const Key('quick.lock'),
              tooltip: t('lock'),
              iconSize: 18,
              visualDensity: VisualDensity.compact,
              onPressed: onLock,
              icon: const Icon(Symbols.lock_rounded),
            ),
          ],
        ),
      ),
    );
  }
}

/// "Copied to Clipboard" over the panel for the moment before it closes.
class _CopiedOverlay extends StatelessWidget {
  const _CopiedOverlay({required this.title});
  final String title;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: 1),
      duration: const Duration(milliseconds: 160),
      curve: Curves.easeOutCubic,
      builder: (context, v, child) => Opacity(
        opacity: v,
        child: Transform.scale(scale: 0.96 + 0.04 * v, child: child),
      ),
      child: ColoredBox(
        key: const Key('quick.copied'),
        color: scheme.surface.withValues(alpha: 0.92),
        child: Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  Symbols.check_circle_rounded,
                  fill: 1,
                  size: 48,
                  color: scheme.primary,
                ),
                const SizedBox(height: 10),
                Text(
                  t('copied_to_clipboard'),
                  style: theme.textTheme.titleMedium,
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 2),
                Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// One row: avatar, title and account (never for protected items). On the 2FA tab, the live
/// code with its countdown. The copy buttons show on the selected (or hovered) row only, so
/// titles keep their room.
class QuickRow extends ConsumerWidget {
  const QuickRow({
    super.key,
    required this.entry,
    required this.selected,
    required this.onTap,
    required this.onCopy,
    this.onHover,
  });

  final QuickEntry entry;
  final bool selected;
  final VoidCallback onTap;
  final ValueChanged<QuickCopy> onCopy;

  /// The pointer moved over the row (not a scroll under a still pointer): it selects it.
  final VoidCallback? onHover;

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
      iconSize: 18,
      onPressed: () => onCopy(kind),
      icon: Icon(icon),
    );
    final showCode =
        e.otpRow && e.otp?.totp != null && !e.protected && !e.codeLocked;
    return MouseRegion(
      onHover: (_) => onHover?.call(),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
        child: Material(
          color: selected
              ? scheme.primary.withValues(alpha: 0.12)
              : Colors.transparent,
          borderRadius: BorderRadius.circular(10),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onTap,
            child: Padding(
              padding: const EdgeInsets.only(left: 8, right: 4),
              child: Row(
                children: [
                  ItemAvatar(
                    template: repo?.templateFor(e.item),
                    title: e.item.title,
                    item: e.item,
                    vaultId: e.vi.vaultId,
                    issuer: e.otp?.totp?.issuer,
                    size: 32,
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
                          Row(
                            children: [
                              if (e.protected) ...[
                                Icon(
                                  Symbols.shield_lock_rounded,
                                  size: 13,
                                  color: scheme.onSurfaceVariant,
                                ),
                                const SizedBox(width: 3),
                              ],
                              Flexible(
                                child: Text(
                                  subtitle,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: theme.textTheme.bodySmall?.copyWith(
                                    color: scheme.onSurfaceVariant,
                                  ),
                                ),
                              ),
                            ],
                          ),
                      ],
                    ),
                  ),
                  if (showCode) _LiveCode(value: e.otp!.totp!),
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
                  if (selected) ...[
                    if (!e.otpRow && e.can(QuickCopy.username))
                      button(
                        QuickCopy.username,
                        Symbols.person_rounded,
                        t('copy_username'),
                      ),
                    if (!e.otpRow && e.can(QuickCopy.password))
                      button(
                        QuickCopy.password,
                        Symbols.key_rounded,
                        t('copy_password'),
                      ),
                    if (e.can(QuickCopy.code))
                      button(
                        QuickCopy.code,
                        Symbols.pin_rounded,
                        t('copy_code'),
                      ),
                  ] else
                    Icon(
                      Symbols.chevron_right_rounded,
                      size: 18,
                      color: scheme.onSurfaceVariant.withValues(alpha: 0.5),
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
