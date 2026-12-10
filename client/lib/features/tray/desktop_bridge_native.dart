// SPDX-License-Identifier: AGPL-3.0-only
// The desktop OS layer of the quick panel, on libnativeapi (MIT). Compiled into every non-web
// build, but only called on macOS, Windows and Linux: the native library is not built for
// Android and iOS (pubspec `hooks.user_defines.cnativeapi.skip_platforms`).
import 'dart:async';
import 'dart:io';
import 'dart:ui' show Offset, Rect;

import 'package:flutter/services.dart' show MethodChannel;
import 'package:nativeapi/nativeapi.dart' as na;

import 'desktop_bridge.dart';

DesktopBridge createPlatformBridge() => NativeDesktopBridge();

/// Windows and Linux: a second launch passes its arguments to the running Liso and exits.
/// macOS LaunchServices already keeps one instance.
void claimSingleInstance(List<String> args) {
  if (!(Platform.isWindows || Platform.isLinux)) return;
  try {
    if (!na.Application.instance.requestSingleInstanceLock(
      'com.liso.app',
      args,
    )) {
      exit(0);
    }
  } on Object {
    // no lock support: run as a separate instance
  }
}

class NativeDesktopBridge implements DesktopBridge {
  static const _windowChannel = MethodChannel('com.liso.app/window');

  final _events = StreamController<DesktopEvent>.broadcast();
  na.Window? _window;
  na.TrayIcon? _tray;
  na.Menu? _menu;
  final List<na.MenuItem> _menuItems = [];
  // Held so the registration's native handle lives as long as it is registered.
  // ignore: unused_field
  na.Shortcut? _shortcut;
  String? _accelerator;
  bool _interceptClose = false;
  bool _initialized = false;
  String? _tooltip;
  int _badgeCount = 0;
  String? _badgeTooltip;

  // Window state saved while it is the quick panel.
  na.TitleBarStyle? _savedTitleBar;
  na.Size? _savedMinSize;
  bool? _savedResizable;
  bool? _savedMovable;
  bool _hidDockForPanel = false;

  @override
  bool get isSupported => true;

  @override
  Stream<DesktopEvent> get events => _events.stream;

  void _emit(DesktopEvent e) {
    if (!_events.isClosed) _events.add(e);
  }

  na.Window? get _win {
    final w = _window;
    if (w != null) return w;
    try {
      _window =
          na.WindowManager.instance.getCurrent() ??
          na.Application.instance.getPrimaryWindow();
      final w2 = _window;
      if (w2 != null) w2.addListener(_onWindowEvent);
    } on Object {
      _window = null;
    }
    return _window;
  }

  @override
  Future<void> init() async {
    if (_initialized) return;
    _initialized = true;
    _win;
    if (Platform.isMacOS || Platform.isWindows) {
      _windowChannel.setMethodCallHandler((call) async {
        if (call.method == 'windowCloseIntercepted' && _interceptClose) {
          _emit(const WindowCloseIntercepted());
        }
      });
    }
    try {
      na.Application.instance.addListener((e) {
        if (e is na.ApplicationSecondInstanceEvent) {
          _emit(SecondInstance(List.unmodifiable(e.arguments)));
        }
      });
    } on Object {
      // no application events on this platform
    }
  }

  void _onWindowEvent(na.WindowEvent e) {
    switch (e) {
      case na.WindowBlurredEvent():
        _emit(const WindowBlurred());
      case na.WindowCloseRequestedEvent(:final request):
        if (_interceptClose && request.isCancelable) {
          request.cancel();
          _emit(const WindowCloseIntercepted());
        }
      default:
        break;
    }
  }

  // ------------------------------------------------------------------ tray

  @override
  Future<TrayHost> showTray(TrayLabels labels) async {
    final host = await _trayHost();
    var tray = _tray;
    if (tray == null) {
      tray = na.TrayIcon.createWithIdentifier('com.liso.app.tray');
      if (tray == null) return TrayHost.missing;
      _tray = tray;
      final icon = na.Image.fromFile(_assetPath(_iconAsset));
      if (icon != null) tray.icon = icon;
      if (Platform.isMacOS) {
        tray.isIconTemplate = true;
        tray.iconSize = const na.Size(width: 18, height: 18);
      }
      // Left click opens the panel; the menu is on the right click (Linux hosts that only
      // send "Activate" on a double click show the menu on a single click instead).
      tray.setContextMenuTrigger(na.ContextMenuTrigger.rightClicked);
      tray.addListener((e) {
        if (e is na.TrayIconClickedEvent ||
            e is na.TrayIconDoubleClickedEvent) {
          _emit(const TrayIconClicked());
        }
      });
    }
    _tooltip = labels.tooltip;
    _applyBadge(tray);
    _setMenu(tray, labels);
    tray.setVisible(true);
    return host;
  }

  @override
  Future<void> setTrayBadge(int count, {String? tooltip}) async {
    _badgeCount = count < 0 ? 0 : count;
    _badgeTooltip = _badgeCount > 0 ? tooltip : null;
    final tray = _tray;
    if (tray != null) _applyBadge(tray);
  }

  void _applyBadge(na.TrayIcon tray) {
    try {
      tray.setTooltip(_badgeTooltip ?? _tooltip);
      // Only the count: the menu bar title is readable by accessibility APIs, like the menu.
      if (Platform.isMacOS) {
        tray.setTitle(_badgeCount > 0 ? '$_badgeCount' : null);
      }
    } on Object {
      // no tooltip or title on this host
    }
  }

  void _setMenu(na.TrayIcon tray, TrayLabels labels) {
    final menu = na.Menu.create();
    if (menu == null) return;
    final items = <na.MenuItem>[];
    void add(String label, TrayAction action) {
      final item = na.MenuItem.createWithLabelAndType(
        label,
        na.MenuItemType.normal,
      );
      if (item == null) return;
      item.addListener((e) {
        if (e is na.MenuItemClickedEvent) _emit(TrayMenuSelected(action));
      });
      items.add(item);
      menu.addItem(item);
    }

    // Only these entries (and the app version): never item titles, usernames or codes (accessibility APIs
    // can read native menus).
    add(labels.openLiso, TrayAction.openLiso);
    add(labels.quickPanel, TrayAction.quickPanel);
    menu.addSeparator();
    add(labels.lock, TrayAction.lock);
    menu.addSeparator();
    final version = labels.version;
    if (version != null) {
      final item = na.MenuItem.createWithLabelAndType(
        version,
        na.MenuItemType.normal,
      );
      if (item != null) {
        item.isEnabled = false;
        items.add(item);
        menu.addItem(item);
      }
    }
    add(labels.quit, TrayAction.quit);
    tray.setContextMenu(menu);
    final old = _menu;
    final oldItems = [..._menuItems];
    _menu = menu;
    _menuItems
      ..clear()
      ..addAll(items);
    for (final i in oldItems) {
      i.dispose();
    }
    old?.dispose();
  }

  @override
  Future<void> hideTray() async {
    final tray = _tray;
    _tray = null;
    if (tray == null) return;
    tray.setVisible(false);
    tray.setContextMenu(null);
    tray.dispose();
  }

  String get _iconAsset => Platform.isMacOS
      ? 'assets/tray/tray_template.png'
      : Platform.isWindows
      ? 'assets/tray/tray_windows.png'
      : 'assets/tray/tray_linux.png';

  /// Where Flutter puts a bundled asset on disk (macOS: inside App.framework).
  static String _assetPath(String name) {
    final exe = File(Platform.resolvedExecutable).parent;
    final sep = Platform.pathSeparator;
    if (Platform.isMacOS) {
      return [
        exe.parent.path,
        'Frameworks',
        'App.framework',
        'Resources',
        'flutter_assets',
        name,
      ].join(sep);
    }
    return [exe.path, 'data', 'flutter_assets', name].join(sep);
  }

  /// Linux: is there a StatusNotifierItem host? Stock GNOME has none without the
  /// AppIndicator extension. Asks D-Bus with `gdbus` (part of GLib); unknown when it is
  /// missing.
  Future<TrayHost> _trayHost() async {
    if (!Platform.isLinux) return TrayHost.available;
    try {
      for (final watcher in const [
        'org.kde.StatusNotifierWatcher',
        'org.freedesktop.StatusNotifierWatcher',
      ]) {
        final r = await Process.run('gdbus', [
          'call',
          '--session',
          '--dest',
          'org.freedesktop.DBus',
          '--object-path',
          '/org/freedesktop/DBus',
          '--method',
          'org.freedesktop.DBus.NameHasOwner',
          watcher,
        ]).timeout(const Duration(seconds: 2));
        if (r.exitCode != 0) return TrayHost.unknown;
        if ('${r.stdout}'.contains('true')) return TrayHost.available;
      }
      return TrayHost.missing;
    } on Object {
      return TrayHost.unknown;
    }
  }

  @override
  Rect? get trayIconBounds {
    final tray = _tray;
    if (tray == null) return null;
    try {
      final b = tray.getBounds();
      if (b.width <= 0 || b.height <= 0) return null;
      return Rect.fromLTWH(b.x, b.y, b.width, b.height);
    } on Object {
      return null;
    }
  }

  @override
  Offset? get cursorPosition {
    try {
      final p = na.DisplayManager.instance.getCursorPosition();
      return Offset(p.x, p.y);
    } on Object {
      return null;
    }
  }

  @override
  List<Rect> get workAreas {
    try {
      return [
        for (final d in na.DisplayManager.instance.getAll())
          Rect.fromLTWH(
            d.workArea.x,
            d.workArea.y,
            d.workArea.width,
            d.workArea.height,
          ),
      ];
    } on Object {
      return const [];
    }
  }

  // ------------------------------------------------------------------ window

  @override
  Rect? get windowBounds {
    final w = _win;
    if (w == null) return null;
    final b = w.bounds;
    return Rect.fromLTWH(b.x, b.y, b.width, b.height);
  }

  @override
  bool get windowVisible => _win?.isVisible ?? true;

  @override
  bool get windowFocused => _win?.isFocused ?? false;

  @override
  Future<void> focusWindow() async {
    final w = _win;
    if (w == null || w.isFocused) return;
    w.focus();
  }

  @override
  void setInterceptClose(bool on) {
    _interceptClose = on;
    _win; // make sure the listener is attached
    if (Platform.isMacOS || Platform.isWindows) {
      unawaited(
        _windowChannel
            .invokeMethod<void>('setInterceptClose', on)
            .catchError((Object _) {}),
      );
    }
  }

  @override
  Future<void> enterQuickMode(Rect bounds, {required bool hideDock}) async {
    final w = _win;
    if (w == null) return;
    _hidDockForPanel = Platform.isMacOS && hideDock;
    if (_hidDockForPanel) {
      na.Application.instance.setDockIconVisible(false);
    }
    _savedTitleBar ??= w.titleBarStyle;
    _savedMinSize ??= w.minimumSize;
    _savedResizable ??= w.isResizable;
    _savedMovable ??= w.isMovable;
    w
      ..minimumSize = const na.Size(width: 1, height: 1)
      ..titleBarStyle = na.TitleBarStyle.hidden
      ..isWindowControlButtonsVisible = false
      ..isResizable = false
      ..isMovable = false
      ..isAlwaysOnTop = true
      ..isVisibleOnAllWorkspaces = true
      ..isVisibleInTaskbar = false;
    // Over full-screen apps too, like a menu bar popover.
    if (na.Window.isVisibleOnFullScreenSupported()) {
      w.setVisibleOnFullScreen(true);
    }
    if (!Platform.isMacOS) w.setFrameless(true);
    if (Platform.isWindows && na.Window.isCornerPreferenceSupported()) {
      w.setCornerPreference(na.WindowCornerPreference.round);
    }
    // macOS NSWindow.sharingType = .none; Windows WDA_EXCLUDEFROMCAPTURE. Linux has no
    // equivalent (documented in SUPPORT.md).
    if (na.Window.isContentProtectionSupported()) w.setContentProtection(true);
    w.bounds = na.Rectangle(
      x: bounds.left,
      y: bounds.top,
      width: bounds.width,
      height: bounds.height,
    );
    w
      ..show()
      ..focus();
  }

  @override
  Future<void> exitQuickMode({
    required Rect? restoreBounds,
    required PanelExit to,
  }) async {
    final w = _win;
    if (w == null) return;
    final hidDock = _hidDockForPanel;
    _hidDockForPanel = false;
    // Hide first so the frame change does not flash.
    if (to == PanelExit.hide) w.hide();
    // On macOS, return focus while the panel is still key. Restoring its window
    // style can resign key status, in which case libnativeapi's blur is a no-op.
    if (Platform.isMacOS && to == PanelExit.background) w.blur();
    if (na.Window.isContentProtectionSupported()) {
      w.setContentProtection(false);
    }
    if (!Platform.isMacOS) w.setFrameless(false);
    if (na.Window.isVisibleOnFullScreenSupported()) {
      w.setVisibleOnFullScreen(false);
    }
    w
      ..isAlwaysOnTop = false
      ..isVisibleOnAllWorkspaces = false
      ..isVisibleInTaskbar = true
      ..titleBarStyle = _savedTitleBar ?? na.TitleBarStyle.normal
      ..isWindowControlButtonsVisible = true
      ..isResizable = _savedResizable ?? true
      ..isMovable = _savedMovable ?? true;
    final min = _savedMinSize;
    if (min != null) w.minimumSize = min;
    _savedTitleBar = null;
    _savedMinSize = null;
    _savedResizable = null;
    _savedMovable = null;
    if (restoreBounds != null) {
      w.bounds = na.Rectangle(
        x: restoreBounds.left,
        y: restoreBounds.top,
        width: restoreBounds.width,
        height: restoreBounds.height,
      );
    }
    switch (to) {
      case PanelExit.front:
        if (Platform.isMacOS) na.Application.instance.setDockIconVisible(true);
        w
          ..show()
          ..focus();
      case PanelExit.background:
        if (Platform.isMacOS) {
          if (hidDock) na.Application.instance.setDockIconVisible(true);
          // Returning keyboard focus does not undo the panel's window ordering.
          await _windowChannel.invokeMethod<void>('orderMainWindowBack');
        } else {
          w.blur();
        }
      case PanelExit.hide:
        if (Platform.isMacOS) {
          // Give focus back to the app the user came from.
          na.Application.instance.hide();
        }
    }
  }

  @override
  Future<void> showMainWindow() async {
    final w = _win;
    if (w == null) return;
    if (Platform.isMacOS) na.Application.instance.setDockIconVisible(true);
    if (w.isMinimized) w.restore();
    w
      ..show()
      ..focus();
  }

  @override
  Future<void> hideMainWindow() async {
    _win?.hide();
    if (Platform.isMacOS) na.Application.instance.setDockIconVisible(false);
  }

  // ------------------------------------------------------------------ shortcut

  @override
  bool get shortcutsLimited =>
      Platform.isLinux &&
      ((Platform.environment['XDG_SESSION_TYPE'] ?? '').toLowerCase() ==
              'wayland' ||
          (Platform.environment['WAYLAND_DISPLAY'] ?? '').isNotEmpty);

  @override
  Future<ShortcutResult> setShortcut(String? accelerator) async {
    final m = na.ShortcutManager.instance;
    try {
      if (!m.isSupported()) return ShortcutResult.unsupported;
      final old = _accelerator;
      if (old != null) {
        m.unregisterWithAccelerator(old);
        _shortcut = null;
        _accelerator = null;
      }
      if (accelerator == null || accelerator.isEmpty) {
        return ShortcutResult.cleared;
      }
      if (!m.isValidAccelerator(accelerator)) return ShortcutResult.invalid;
      final s = m.registerWithAcceleratorAndCallback(
        accelerator,
        () => _emit(const ShortcutPressed()),
      );
      if (s == null) return ShortcutResult.unavailable;
      _shortcut = s;
      _accelerator = accelerator;
      return ShortcutResult.registered;
    } on Object {
      return ShortcutResult.unsupported;
    }
  }

  // ------------------------------------------------------------------ launch at login

  na.LaunchAtLogin? _login;

  na.LaunchAtLogin? get _launch {
    if (_login != null) return _login;
    try {
      if (!na.LaunchAtLogin.isSupported()) return null;
      final l = na.LaunchAtLogin.createWithIdAndDisplayName(
        'com.liso.app',
        'Liso',
      );
      // Windows and Linux start in the tray; macOS (SMAppService) opens the app as is.
      if (l != null && !Platform.isMacOS) {
        l.setProgram(Platform.resolvedExecutable, const [hiddenArg]);
      }
      return _login = l;
    } on Object {
      return null;
    }
  }

  @override
  bool get launchAtLoginSupported => _launch != null;

  @override
  bool get launchAtLogin => _launch?.isEnabled ?? false;

  @override
  Future<bool> setLaunchAtLogin(bool on) async {
    final l = _launch;
    if (l == null) return false;
    try {
      return on ? l.enable() : l.disable();
    } on Object {
      return false;
    }
  }

  @override
  Future<void> quit() async {
    try {
      na.Application.instance.quit(0);
    } on Object {
      exit(0);
    }
    // Hosts where the Flutter runner owns the loop may ignore the request.
    await Future<void>.delayed(const Duration(seconds: 2));
    exit(0);
  }

  @override
  void dispose() {
    if (Platform.isMacOS || Platform.isWindows) {
      _windowChannel.setMethodCallHandler(null);
      unawaited(
        _windowChannel
            .invokeMethod<void>('setInterceptClose', false)
            .catchError((Object _) {}),
      );
    }
    unawaited(hideTray());
    final a = _accelerator;
    if (a != null) {
      try {
        na.ShortcutManager.instance.unregisterWithAccelerator(a);
      } on Object {
        // ignore
      }
    }
    _shortcut = null;
    unawaited(_events.close());
  }
}
