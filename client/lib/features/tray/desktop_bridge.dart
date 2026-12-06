// SPDX-License-Identifier: AGPL-3.0-only
import 'dart:async';
import 'dart:ui' show Offset, Rect;

import 'package:flutter/foundation.dart';

import 'desktop_bridge_stub.dart'
    if (dart.library.ffi) 'desktop_bridge_native.dart'
    as impl;

/// Whether this build runs on a desktop OS with the tray / menu bar quick panel. Uses
/// [defaultTargetPlatform], so tests can switch it with `debugDefaultTargetPlatformOverride`.
bool get isDesktopPlatform =>
    !kIsWeb &&
    switch (defaultTargetPlatform) {
      TargetPlatform.macOS ||
      TargetPlatform.windows ||
      TargetPlatform.linux => true,
      _ => false,
    };

/// Entries of the native tray menu. It holds only these: item titles, usernames or codes
/// never go into a native menu, which accessibility APIs can read.
enum TrayAction { openLiso, quickPanel, lock, quit }

/// What the tray / window / shortcut layer reports to the quick panel controller.
sealed class DesktopEvent {
  const DesktopEvent();
}

/// A primary click on the tray / menu bar icon.
final class TrayIconClicked extends DesktopEvent {
  const TrayIconClicked();
}

final class TrayMenuSelected extends DesktopEvent {
  const TrayMenuSelected(this.action);
  final TrayAction action;
}

/// The global quick panel shortcut.
final class ShortcutPressed extends DesktopEvent {
  const ShortcutPressed();
}

final class WindowBlurred extends DesktopEvent {
  const WindowBlurred();
}

/// The user closed the main window while [DesktopBridge.setInterceptClose] was on: the
/// bridge already cancelled the close; the controller hides the window to the tray.
final class WindowCloseIntercepted extends DesktopEvent {
  const WindowCloseIntercepted();
}

/// Another launch of Liso handed over its arguments (Windows and Linux single instance).
final class SecondInstance extends DesktopEvent {
  const SecondInstance(this.arguments);
  final List<String> arguments;
}

/// Labels of the native tray menu, translated by the caller.
class TrayLabels {
  const TrayLabels({
    required this.tooltip,
    required this.openLiso,
    required this.quickPanel,
    required this.lock,
    required this.quit,
    this.version,
  });
  final String tooltip;
  final String openLiso;
  final String quickPanel;
  final String lock;
  final String quit;

  /// "Version 2.2.0 (76)": a greyed-out line above Quit.
  final String? version;
}

/// Whether a tray host shows status icons. Linux desktops without a StatusNotifierItem host
/// (stock GNOME without the AppIndicator extension) have none.
enum TrayHost { available, missing, unknown }

enum ShortcutResult { registered, cleared, invalid, unavailable, unsupported }

/// Where the window goes when it stops being the quick panel.
enum PanelExit {
  /// Hidden to the tray; the app the user came from gets the keyboard back (macOS also
  /// hides the app, so the previous app is in front).
  hide,

  /// The main window again, where it was, but behind: the keyboard goes back to the app the
  /// user came from (after a copy, so they can paste) or stays where they clicked.
  background,

  /// The main window again, in front and focused (Open Liso, open an item).
  front,
}

/// The OS layer of the quick panel: tray icon, window geometry and chrome, global shortcut,
/// launch at login. Desktop builds use libnativeapi (`desktop_bridge_native.dart`); the web and
/// mobile get [NoDesktopBridge]; widget tests pass a fake.
///
/// Coordinates are logical pixels with the origin at the top left of the primary display.
abstract class DesktopBridge {
  bool get isSupported;

  Stream<DesktopEvent> get events;

  /// Starts listening to the window. Call once before anything else.
  Future<void> init();

  /// Shows or updates the tray icon. Returns the host status.
  Future<TrayHost> showTray(TrayLabels labels);
  Future<void> hideTray();

  /// Marks the tray icon while [count] agent requests wait: [tooltip] replaces the tooltip
  /// (null restores it) and the macOS menu bar shows the count next to the icon. 0 clears it.
  /// Kept across [showTray] calls. A no-op where the tray cannot show it.
  Future<void> setTrayBadge(int count, {String? tooltip});

  /// The tray icon's screen rectangle, when the platform reports it (macOS, Windows).
  Rect? get trayIconBounds;
  Offset? get cursorPosition;

  /// Work areas of the connected displays (without menu bar, dock and taskbars).
  List<Rect> get workAreas;

  Rect? get windowBounds;
  bool get windowVisible;

  /// The window has the keyboard focus (Liso is the active app).
  bool get windowFocused;

  /// Gives the window the keyboard focus again (after a Touch ID or passkey prompt).
  Future<void> focusWindow();

  /// Registers [accelerator] (`CmdOrCtrl+Shift+Space`) as the global shortcut, replacing the
  /// previous one; null or empty clears it.
  Future<ShortcutResult> setShortcut(String? accelerator);

  /// Linux on Wayland: global shortcuts go through the desktop portal, which may ask the
  /// user, or not exist.
  bool get shortcutsLimited;

  /// When on, closing the main window hides it instead (the bridge cancels the close and
  /// emits [WindowCloseIntercepted]).
  void setInterceptClose(bool on);

  /// Turns the window into the quick panel at [bounds]: no frame or title bar, above other
  /// windows, on every space, out of the taskbar, excluded from screen capture where the OS
  /// can (macOS, Windows), shown and focused. Hides the Dock icon on macOS when [hideDock].
  Future<void> enterQuickMode(Rect bounds, {required bool hideDock});

  /// Back to the normal window at [restoreBounds], then hidden, behind or in front ([to]).
  Future<void> exitQuickMode({
    required Rect? restoreBounds,
    required PanelExit to,
  });

  Future<void> showMainWindow();

  /// Hides the main window to the tray (macOS also hides the Dock icon).
  Future<void> hideMainWindow();

  bool get launchAtLoginSupported;
  bool get launchAtLogin;
  Future<bool> setLaunchAtLogin(bool on);

  Future<void> quit();

  void dispose();
}

/// The web and mobile: no tray, nothing to do.
class NoDesktopBridge implements DesktopBridge {
  const NoDesktopBridge();

  @override
  bool get isSupported => false;
  @override
  Stream<DesktopEvent> get events => const Stream.empty();
  @override
  Future<void> init() async {}
  @override
  Future<TrayHost> showTray(TrayLabels labels) async => TrayHost.missing;
  @override
  Future<void> hideTray() async {}
  @override
  Future<void> setTrayBadge(int count, {String? tooltip}) async {}
  @override
  Rect? get trayIconBounds => null;
  @override
  Offset? get cursorPosition => null;
  @override
  List<Rect> get workAreas => const [];
  @override
  Rect? get windowBounds => null;
  @override
  bool get windowVisible => true;
  @override
  bool get windowFocused => true;
  @override
  Future<void> focusWindow() async {}
  @override
  Future<ShortcutResult> setShortcut(String? accelerator) async =>
      ShortcutResult.unsupported;
  @override
  bool get shortcutsLimited => false;
  @override
  void setInterceptClose(bool on) {}
  @override
  Future<void> enterQuickMode(Rect bounds, {required bool hideDock}) async {}
  @override
  Future<void> exitQuickMode({
    required Rect? restoreBounds,
    required PanelExit to,
  }) async {}
  @override
  Future<void> showMainWindow() async {}
  @override
  Future<void> hideMainWindow() async {}
  @override
  bool get launchAtLoginSupported => false;
  @override
  bool get launchAtLogin => false;
  @override
  Future<bool> setLaunchAtLogin(bool on) async => false;
  @override
  Future<void> quit() async {}
  @override
  void dispose() {}
}

/// The bridge for this platform (libnativeapi on desktop, [NoDesktopBridge] elsewhere).
DesktopBridge createDesktopBridge() =>
    isDesktopPlatform ? impl.createPlatformBridge() : const NoDesktopBridge();

/// Launch arguments the quick panel cares about (`--quick-panel`, `--hidden`).
List<String> desktopLaunchArguments = const [];

/// Desktop startup hook, called from `main()` before `runApp`. On Windows and Linux a second
/// launch hands its arguments to the running Liso and exits, so the `.desktop` "Quick Panel"
/// action and launches at login reach the first instance.
void desktopStartup(List<String> args) {
  desktopLaunchArguments = List.unmodifiable(args);
  if (isDesktopPlatform) impl.claimSingleInstance(args);
}

/// Argument that opens the quick panel (Linux `.desktop` action, a custom keyboard shortcut).
const String quickPanelArg = '--quick-panel';

/// Argument of the launch-at-login registration: start in the tray without a window.
const String hiddenArg = '--hidden';
