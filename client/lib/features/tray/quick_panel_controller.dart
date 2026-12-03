// SPDX-License-Identifier: AGPL-3.0-only
import 'dart:async';
import 'dart:ui' show Rect;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:liso_sdk/liso_sdk.dart';

import '../../app/router.dart' show routerProvider;
import '../../l10n/l10n.dart';
import '../../state/providers.dart';
import 'desktop_bridge.dart';
import 'panel_geometry.dart';

/// The OS layer (tray, window, shortcut). Tests override it with a fake.
final desktopBridgeProvider = Provider<DesktopBridge>((ref) {
  final b = createDesktopBridge();
  ref.onDispose(b.dispose);
  return b;
});

/// Quick panel and desktop settings as the UI sees them.
class QuickPanelState {
  const QuickPanelState({
    this.visible = false,
    this.session = 0,
    this.trayHost = TrayHost.unknown,
    this.keepInTray = true,
    this.openAtLogin = false,
    this.shortcut = '',
    this.shortcutResult,
    this.passwordAuth = false,
  });

  /// The window currently is the quick panel.
  final bool visible;

  /// Bumps on every open, so the panel starts fresh (empty search, first row, nothing kept).
  final int session;
  final TrayHost trayHost;
  final bool keepInTray;
  final bool openAtLogin;
  final String shortcut;
  final ShortcutResult? shortcutResult;
  final bool passwordAuth;

  QuickPanelState copyWith({
    bool? visible,
    int? session,
    TrayHost? trayHost,
    bool? keepInTray,
    bool? openAtLogin,
    String? shortcut,
    ShortcutResult? shortcutResult,
    bool? passwordAuth,
  }) => QuickPanelState(
    visible: visible ?? this.visible,
    session: session ?? this.session,
    trayHost: trayHost ?? this.trayHost,
    keepInTray: keepInTray ?? this.keepInTray,
    openAtLogin: openAtLogin ?? this.openAtLogin,
    shortcut: shortcut ?? this.shortcut,
    shortcutResult: shortcutResult ?? this.shortcutResult,
    passwordAuth: passwordAuth ?? this.passwordAuth,
  );
}

final quickPanelProvider =
    NotifierProvider<QuickPanelController, QuickPanelState>(
      QuickPanelController.new,
    );

/// Runs the tray icon, the global shortcut and the quick panel. The panel is the main window
/// in "quick mode" (one window, one engine, one unlocked [Liso]): there is never a second copy
/// of the keys, and the lock state, auto-lock and clipboard are the app's own.
class QuickPanelController extends Notifier<QuickPanelState> {
  DesktopBridge get _bridge => ref.read(desktopBridgeProvider);

  bool _started = false;
  int _hold = 0;
  bool _mainWasVisible = false;
  Rect? _savedBounds;
  DateTime? _shownAt;
  DateTime? _blurHiddenAt;

  /// Clock for the blur / click debouncing; tests replace it.
  DateTime Function() now = DateTime.now;

  @override
  QuickPanelState build() {
    final bridge = ref.watch(desktopBridgeProvider);
    final prefs = ref.read(prefsProvider);
    if (!bridge.isSupported) return const QuickPanelState(keepInTray: false);
    final sub = bridge.events.listen(_onEvent);
    ref.onDispose(sub.cancel);
    return QuickPanelState(
      keepInTray: prefs.keepInTray,
      openAtLogin: prefs.openAtLogin,
      shortcut: prefs.quickPanelShortcut,
      passwordAuth: prefs.quickPanelPasswordAuth,
    );
  }

  bool get _supported => _bridge.isSupported;

  /// Called once the UI (and its translations) is up.
  Future<void> start() async {
    if (_started || !_supported) return;
    _started = true;
    await _bridge.init();
    await _applyTray();
    final r = await _bridge.setShortcut(state.shortcut);
    state = state.copyWith(shortcutResult: r);
    if (_bridge.launchAtLoginSupported) {
      state = state.copyWith(openAtLogin: _bridge.launchAtLogin);
    }
    final args = desktopLaunchArguments;
    if (args.contains(quickPanelArg)) {
      await show();
    } else if (args.contains(hiddenArg) && _canHide) {
      await _bridge.hideMainWindow();
    }
  }

  /// The window can go to the tray only when something can bring it back.
  bool get _canHide => state.keepInTray && state.trayHost != TrayHost.missing;

  TrayLabels get _labels => TrayLabels(
    tooltip: t('app_name'),
    openLiso: t('open_liso'),
    quickPanel: t('quick_panel'),
    lock: t('lock'),
    quit: t('quit_liso'),
  );

  /// Re-translates the tray menu (locale change).
  Future<void> refreshLabels() async {
    if (_started && state.keepInTray) await _applyTray();
  }

  Future<void> _applyTray() async {
    if (state.keepInTray) {
      final host = await _bridge.showTray(_labels);
      state = state.copyWith(trayHost: host);
    } else {
      await _bridge.hideTray();
    }
    _bridge.setInterceptClose(_canHide);
  }

  // ------------------------------------------------------------------ events

  void _onEvent(DesktopEvent e) {
    switch (e) {
      case TrayIconClicked():
        // A click on the icon first blurs the open panel (which hides it): do not reopen.
        final blurred = _blurHiddenAt;
        if (blurred != null &&
            now().difference(blurred) < const Duration(milliseconds: 400)) {
          _blurHiddenAt = null;
          return;
        }
        unawaited(toggle());
      case TrayMenuSelected(:final action):
        switch (action) {
          case TrayAction.openLiso:
            unawaited(openMain());
          case TrayAction.quickPanel:
            unawaited(show());
          case TrayAction.lock:
            unawaited(lock());
          case TrayAction.quit:
            unawaited(quit());
        }
      case ShortcutPressed():
        unawaited(toggle());
      case WindowBlurred():
        final shown = _shownAt;
        if (!state.visible || _hold > 0) return;
        if (shown != null &&
            now().difference(shown) < const Duration(milliseconds: 250)) {
          return;
        }
        _blurHiddenAt = now();
        unawaited(hide());
      case WindowCloseIntercepted():
        if (state.visible) {
          unawaited(hide());
        } else {
          unawaited(_bridge.hideMainWindow());
        }
      case SecondInstance(:final arguments):
        if (arguments.contains(quickPanelArg)) {
          unawaited(show());
        } else {
          unawaited(openMain());
        }
    }
  }

  // ------------------------------------------------------------------ panel

  Future<void> toggle() => state.visible ? hide() : show();

  Future<void> show() async {
    if (!_supported || state.visible) return;
    _mainWasVisible = _bridge.windowVisible;
    _savedBounds = _bridge.windowBounds;
    final tray = _bridge.trayIconBounds;
    final rect = quickPanelRect(
      size: quickPanelSize,
      workAreas: _bridge.workAreas,
      trayIcon: tray,
      cursor: tray == null ? _bridge.cursorPosition : null,
    );
    _shownAt = now();
    state = state.copyWith(visible: true, session: state.session + 1);
    await _bridge.enterQuickMode(rect, hideDock: !_mainWasVisible);
  }

  /// Hides the panel. The panel's widgets are disposed with it: search text, selection and
  /// anything shown are gone. The window returns to what it was ([showMain] forces the main
  /// window).
  Future<void> hide({bool showMain = false}) async {
    if (!state.visible) return;
    state = state.copyWith(visible: false);
    await _bridge.exitQuickMode(
      restoreBounds: _savedBounds,
      showWindow: showMain || _mainWasVisible || !_canHide,
    );
  }

  /// Keeps the panel open while [action] runs (a Touch ID or passkey prompt takes focus).
  Future<T> holdOpen<T>(Future<T> Function() action) async {
    _hold++;
    try {
      return await action();
    } finally {
      _hold--;
    }
  }

  /// Shows the main window, at [location] when given.
  Future<void> openMain({String? location}) async {
    if (state.visible) {
      await hide(showMain: true);
    } else {
      await _bridge.showMainWindow();
    }
    if (location != null) ref.read(routerProvider).go(location);
  }

  Future<void> lock() async {
    final liso = ref.read(lisoOrNullProvider);
    if (liso != null && liso.isUnlocked) await liso.lock();
  }

  Future<void> quit() async {
    _bridge.setInterceptClose(false);
    try {
      await lock();
    } on Object {
      // quit anyway
    }
    await _bridge.quit();
  }

  // ------------------------------------------------------------------ settings

  Future<void> setKeepInTray(bool on) async {
    ref.read(prefsProvider).keepInTray = on;
    state = state.copyWith(keepInTray: on);
    await _applyTray();
    if (!on && !state.visible && !_bridge.windowVisible) {
      await _bridge.showMainWindow();
    }
  }

  Future<bool> setOpenAtLogin(bool on) async {
    final ok = await _bridge.setLaunchAtLogin(on);
    final now = _bridge.launchAtLoginSupported ? _bridge.launchAtLogin : on;
    ref.read(prefsProvider).openAtLogin = ok ? on : now;
    state = state.copyWith(openAtLogin: ok ? on : now);
    return ok;
  }

  /// Registers [accelerator] (empty = none). The preference changes only when it worked.
  Future<ShortcutResult> setShortcut(String accelerator) async {
    final r = await _bridge.setShortcut(accelerator);
    if (r == ShortcutResult.registered || r == ShortcutResult.cleared) {
      ref.read(prefsProvider).quickPanelShortcut = accelerator;
      state = state.copyWith(shortcut: accelerator, shortcutResult: r);
    } else {
      // Put the previous one back.
      final back = await _bridge.setShortcut(state.shortcut);
      state = state.copyWith(shortcutResult: back);
    }
    return r;
  }

  /// While the settings record a new shortcut, the current one must not open the panel.
  Future<void> suspendShortcut() => _bridge.setShortcut(null);

  Future<void> resumeShortcut() async {
    final r = await _bridge.setShortcut(state.shortcut);
    state = state.copyWith(shortcutResult: r);
  }

  void setPasswordAuth(bool on) {
    ref.read(prefsProvider).quickPanelPasswordAuth = on;
    state = state.copyWith(passwordAuth: on);
  }
}

/// Items copied from the quick panel in this session (`vaultId/itemId`, newest first), for its
/// Recent tab. Memory only; forgotten on lock.
final quickRecentProvider = NotifierProvider<QuickRecent, List<String>>(
  QuickRecent.new,
);

class QuickRecent extends Notifier<List<String>> {
  @override
  List<String> build() {
    ref.watch(lisoStateProvider.select((s) => s == LisoState.unlocked));
    return const [];
  }

  void used(String key) =>
      state = [key, ...state.where((k) => k != key)].take(20).toList();
}
