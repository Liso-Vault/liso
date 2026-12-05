// SPDX-License-Identifier: AGPL-3.0-only
// The desktop tray / menu bar quick panel, with a fake OS layer: locked view, search,
// keyboard, copies through the clipboard provider, protected items, reset on hide, settings.
import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:liso/app/router.dart';
import 'package:liso/core/prefs.dart';
import 'package:liso/core/secure_platform.dart';
import 'package:liso/features/tray/desktop_bridge.dart';
import 'package:liso/features/tray/quick_panel_controller.dart';
import 'package:liso/features/tray/quick_panel_entries.dart';
import 'package:liso/features/vault/field_views.dart';
import 'package:liso/state/providers.dart';
import 'package:liso_contracts/liso_contracts.dart';
import 'package:liso_sdk/liso_sdk.dart';
import 'package:material_ui/material_ui.dart';

import 'helpers.dart';
import 'widget_helpers.dart';

class FakeBridge implements DesktopBridge {
  final events$ = StreamController<DesktopEvent>.broadcast();
  final calls = <String>[];
  bool visible = true;
  bool focused = false;
  bool trayShown = false;
  bool intercept = false;
  String? registered;
  final Set<String> taken = {};
  bool loginOn = false;

  @override
  bool get isSupported => true;
  @override
  Stream<DesktopEvent> get events => events$.stream;
  @override
  Future<void> init() async => calls.add('init');
  @override
  Future<TrayHost> showTray(TrayLabels labels) async {
    calls.add('showTray');
    trayShown = true;
    return TrayHost.available;
  }

  @override
  Future<void> hideTray() async {
    calls.add('hideTray');
    trayShown = false;
  }

  @override
  Future<void> setTrayBadge(int count, {String? tooltip}) async =>
      calls.add('badge $count');
  @override
  Rect? get trayIconBounds => const Rect.fromLTWH(1200, 0, 24, 24);
  @override
  Offset? get cursorPosition => null;
  @override
  List<Rect> get workAreas => const [Rect.fromLTWH(0, 25, 1440, 875)];
  @override
  Rect? get windowBounds => const Rect.fromLTWH(100, 100, 1000, 700);
  @override
  bool get windowVisible => visible;
  @override
  bool get windowFocused => focused;
  @override
  Future<void> focusWindow() async => calls.add('focus');
  @override
  Future<ShortcutResult> setShortcut(String? accelerator) async {
    if (accelerator == null || accelerator.isEmpty) {
      registered = null;
      return ShortcutResult.cleared;
    }
    if (taken.contains(accelerator)) return ShortcutResult.unavailable;
    registered = accelerator;
    return ShortcutResult.registered;
  }

  @override
  bool get shortcutsLimited => false;
  @override
  void setInterceptClose(bool on) => intercept = on;
  @override
  Future<void> enterQuickMode(Rect bounds, {required bool hideDock}) async =>
      calls.add('enter ${bounds.left},${bounds.top}');
  @override
  Future<void> exitQuickMode({
    required Rect? restoreBounds,
    required PanelExit to,
  }) async {
    calls.add('exit ${to.name}');
    visible = to != PanelExit.hide;
    focused = to == PanelExit.front;
  }

  @override
  Future<void> showMainWindow() async {
    calls.add('showMain');
    visible = true;
  }

  @override
  Future<void> hideMainWindow() async {
    calls.add('hideMain');
    visible = false;
  }

  @override
  bool get launchAtLoginSupported => true;
  @override
  bool get launchAtLogin => loginOn;
  @override
  Future<bool> setLaunchAtLogin(bool on) async {
    loginOn = on;
    return true;
  }

  @override
  Future<void> quit() async => calls.add('quit');
  @override
  void dispose() {}
}

class FakeClipboard extends SecureClipboard {
  FakeClipboard() : super(seconds: 30);
  final copies = <String>[];

  @override
  Future<void> copy(String text, {bool sensitive = true}) async {
    expect(sensitive, isTrue, reason: 'quick panel copies are sensitive');
    copies.add(text);
  }
}

const _secret = TotpValue(
  secret: 'JBSWY3DPEHPK3PXP',
  algorithm: OtpAlgorithm.sha1,
  digits: 6,
  period: 30,
);

/// An account with three logins (one protected, one favorite), then the app with the fakes.
Future<(ProviderContainer, FakeBridge, FakeClipboard, AppPrefs)> _pump(
  WidgetTester tester, {
  bool lockFirst = false,
  bool codesAllowed = true,
}) async {
  final store = MemoryLocalStore();
  final keys = InMemorySecureKeyStore();
  await tester.runAsync(() async {
    final l = await openTestLiso(store: store, keyStore: keys);
    await l.createAccount(password: testPassword);
    await l.items.create(
      templateId: 'liso.login',
      title: 'GitHub',
      values: {
        'username': 'octocat',
        'password': 'gh-pass-1',
        'totp': _secret.toJson(),
      },
    );
    await l.items.create(
      templateId: 'liso.login',
      title: 'Gmail',
      values: {'username': 'me@example.com', 'password': 'gm-pass-2'},
      favorite: true,
    );
    await l.items.create(
      templateId: 'liso.login',
      title: 'Bank',
      values: {'username': 'banker', 'password': 'bank-pass-3'},
      protected: true,
    );
    await l.close();
  });
  final bridge = FakeBridge();
  final clip = FakeClipboard();
  final prefs = await testPrefs({'auto_lock_seconds': 0});
  final c = await pumpLisoApp(tester, [
    ...testOverrides(prefs: prefs, store: store, keyStore: keys),
    desktopBridgeProvider.overrideWithValue(bridge),
    clipboardProvider.overrideWithValue(clip),
    if (!codesAllowed) quickCodesAllowedProvider.overrideWithValue(false),
  ]);
  if (!lockFirst) {
    await enterKey(tester, 'unlock.password', testPassword);
    await tapKey(tester, 'unlock.submit');
    await settle(tester, rounds: 15);
    expect(c.read(lisoStateProvider), LisoState.unlocked);
  }
  return (c, bridge, clip, prefs);
}

Future<void> _open(WidgetTester tester, ProviderContainer c) async {
  await tester.runAsync(() => c.read(quickPanelProvider.notifier).show());
  await settle(tester);
  expect(find.byKey(const Key('quick.panel')), findsOneWidget);
}

Future<void> _key(WidgetTester tester, LogicalKeyboardKey key) async {
  await tester.sendKeyEvent(key);
  await settle(tester, rounds: 4);
}

/// Ctrl (the default test platform is not macOS) + [key].
Future<void> _chord(WidgetTester tester, LogicalKeyboardKey key) async {
  await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
  await tester.sendKeyEvent(key);
  await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
  await settle(tester, rounds: 4);
}

void main() {
  testWidgets('the tray starts, and a locked panel lists nothing', (
    tester,
  ) async {
    final (c, bridge, clip, _) = await _pump(tester, lockFirst: true);
    expect(bridge.calls, containsAll(<String>['init', 'showTray']));
    expect(bridge.intercept, isTrue, reason: 'close hides to the tray');
    expect(bridge.registered, 'CmdOrCtrl+Shift+Space');

    await _open(tester, c);
    expect(bridge.calls.where((s) => s.startsWith('enter')), hasLength(1));
    expect(find.byKey(const Key('quick.unlock')), findsOneWidget);
    expect(find.byKey(const Key('quick.list')), findsNothing);
    expect(find.text('GitHub'), findsNothing);
    expect(find.text('Gmail'), findsNothing);

    // Unlocking in the panel unlocks the app (one engine, one lock state).
    await tester.enterText(
      find.byKey(const Key('quick.unlock.password')),
      testPassword,
    );
    await tester.tap(find.byKey(const Key('quick.unlock.submit')));
    await settle(tester, rounds: 20);
    expect(c.read(lisoStateProvider), LisoState.unlocked);
    expect(find.text('Gmail'), findsOneWidget); // the Favorites tab

    // Lock from the footer: locks and closes (no unlock prompt right after choosing to lock);
    // the next open shows the unlock view, nothing listed.
    await tester.tap(find.byKey(const Key('quick.lock')));
    await settle(tester, rounds: 10);
    expect(c.read(lisoStateProvider), LisoState.locked);
    expect(c.read(quickPanelProvider).visible, isFalse);
    await _open(tester, c);
    expect(find.byKey(const Key('quick.unlock')), findsOneWidget);
    expect(find.text('Gmail'), findsNothing);
    expect(clip.copies, isEmpty);
  });

  testWidgets('search, arrow keys and Enter copy the right value', (
    tester,
  ) async {
    final (c, bridge, clip, _) = await _pump(tester);
    await _open(tester, c);

    // Opens on Favorites (there is one), with the search field focused.
    expect(find.text('Gmail'), findsOneWidget);
    expect(find.text('GitHub'), findsNothing);
    final field = tester.widget<TextField>(
      find.byKey(const Key('quick.search')),
    );
    expect(field.focusNode!.hasFocus, isTrue);

    // A search looks through every item; Enter copies the password.
    await tester.enterText(find.byKey(const Key('quick.search')), 'g');
    await settle(tester, rounds: 4);
    expect(find.text('GitHub'), findsOneWidget);
    expect(find.text('Gmail'), findsOneWidget);
    await _key(tester, LogicalKeyboardKey.arrowDown); // GitHub → Gmail
    await _key(tester, LogicalKeyboardKey.enter);
    await settle(tester, rounds: 12);
    expect(clip.copies, ['gm-pass-2']);
    expect(c.read(quickPanelProvider).visible, isFalse, reason: 'hides');
    // The main window was open behind another app: it stays where it was, and the keyboard
    // goes back to that app (a copy never brings Liso forward).
    expect(bridge.calls.last, 'exit background');

    // Ctrl+B copies the username, Ctrl+C the password.
    await _open(tester, c);
    await tester.tap(find.byKey(const Key('segment.QuickTab.all')));
    await settle(tester, rounds: 4);
    // All: Bank, GitHub, Gmail. Move to GitHub.
    await _key(tester, LogicalKeyboardKey.arrowDown);
    await _chord(tester, LogicalKeyboardKey.keyB);
    await settle(tester, rounds: 12);
    expect(clip.copies.last, 'octocat');

    await _open(tester, c);
    await tester.enterText(find.byKey(const Key('quick.search')), 'git');
    await settle(tester, rounds: 4);
    await _chord(tester, LogicalKeyboardKey.keyC);
    await settle(tester, rounds: 12);
    expect(clip.copies.last, 'gh-pass-1');

    // The 2FA tab: the live code, and Enter copies it.
    await _open(tester, c);
    await tester.tap(find.byKey(const Key('segment.QuickTab.otp')));
    await settle(tester, rounds: 4);
    expect(find.text('GitHub'), findsOneWidget);
    await _key(tester, LogicalKeyboardKey.enter);
    await settle(tester, rounds: 12);
    expect(clip.copies.last, matches(RegExp(r'^\d{6}$')));
    expect(clip.copies.last, Otp.totp(_secret));

    // Esc closes without copying.
    await _open(tester, c);
    final before = clip.copies.length;
    await _key(tester, LogicalKeyboardKey.escape);
    expect(c.read(quickPanelProvider).visible, isFalse);
    expect(clip.copies, hasLength(before));
  });

  testWidgets('a protected item asks for re-authentication before a copy', (
    tester,
  ) async {
    final (c, _, clip, _) = await _pump(tester);
    await _open(tester, c);
    await tester.enterText(find.byKey(const Key('quick.search')), 'bank');
    await settle(tester, rounds: 4);
    // Never revealed in the list.
    expect(find.text('banker'), findsNothing);
    expect(find.text('Protected'), findsOneWidget);

    // Cancel: nothing copied.
    await _key(tester, LogicalKeyboardKey.enter);
    await settle(tester, rounds: 6);
    expect(find.byType(AlertDialog), findsOneWidget);
    await tester.tap(find.widgetWithText(TextButton, 'Cancel'));
    await settle(tester, rounds: 6);
    expect(clip.copies, isEmpty);
    expect(c.read(quickPanelProvider).visible, isTrue);

    // The master password: copied.
    await tester.tap(
      find.byKey(ValueKey('quick.copy.password.${_entryKey(c, 'Bank')}')),
    );
    await settle(tester, rounds: 6);
    await tester.enterText(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(TextField),
      ),
      testPassword,
    );
    await tester.tap(find.widgetWithText(FilledButton, 'Confirm'));
    await settle(tester, rounds: 20);
    expect(clip.copies, ['bank-pass-3']);
  });

  testWidgets('Liso Cloud Free: 2FA codes are locked, passwords stay free', (
    tester,
  ) async {
    final (c, bridge, clip, _) = await _pump(tester, codesAllowed: false);
    final gh = _entryKey(c, 'GitHub');
    await _open(tester, c);
    await tester.tap(find.byKey(const Key('segment.QuickTab.otp')));
    await settle(tester, rounds: 4);
    expect(find.byKey(Key('quick.code_locked.$gh/totp')), findsOneWidget);
    expect(find.text(TotpTile.group(Otp.totp(_secret))), findsNothing);
    expect(find.byKey(Key('quick.copy.code.$gh/totp')), findsNothing);

    // Enter (or Upgrade) opens the paywall in the main window; nothing is copied.
    await _key(tester, LogicalKeyboardKey.enter);
    await settle(tester, rounds: 10);
    expect(clip.copies, isEmpty);
    expect(c.read(quickPanelProvider).visible, isFalse);
    expect(bridge.calls.last, 'exit front');
    expect(
      c.read(routerProvider).routeInformationProvider.value.uri.toString(),
      quickCodesPaywallLocation,
    );

    // Passwords and usernames still copy; the All tab has no Copy Code button.
    await _open(tester, c);
    await tester.enterText(find.byKey(const Key('quick.search')), 'git');
    await settle(tester, rounds: 4);
    expect(find.byKey(Key('quick.copy.code.$gh')), findsNothing);
    await _key(tester, LogicalKeyboardKey.enter);
    await settle(tester, rounds: 12);
    expect(clip.copies, ['gh-pass-1']);
  });

  testWidgets('where the window and the keyboard go when the panel closes', (
    tester,
  ) async {
    final (c, bridge, clip, _) = await _pump(tester);
    Future<void> copyGmail() async {
      await _open(tester, c);
      await _key(tester, LogicalKeyboardKey.enter); // Favorites: Gmail
      await settle(tester, rounds: 12);
    }

    // Liso itself was in front (the shortcut pressed in the main window): it stays in front.
    bridge.focused = true;
    await copyGmail();
    expect(bridge.calls.last, 'exit front');

    // Main window hidden in the tray: hidden again, focus back to the previous app.
    bridge
      ..visible = false
      ..focused = false;
    await copyGmail();
    expect(bridge.calls.last, 'exit hide');
    expect(clip.copies, ['gm-pass-2', 'gm-pass-2']);

    // A click outside while Liso was in front: the focus stays where the user clicked.
    bridge
      ..visible = true
      ..focused = true;
    await _open(tester, c);
    final ctl = c.read(quickPanelProvider.notifier);
    ctl.now = () => DateTime.now().add(const Duration(seconds: 5));
    await tester.runAsync(() async {
      bridge.events$.add(const WindowBlurred());
      await Future<void>.delayed(const Duration(milliseconds: 20));
    });
    await settle(tester);
    ctl.now = DateTime.now;
    expect(bridge.calls.last, 'exit background');
  });

  testWidgets('a click on a row opens the item in the panel', (tester) async {
    final (c, bridge, clip, _) = await _pump(tester);
    final gh = _entryKey(c, 'GitHub');
    await _open(tester, c);
    await tester.enterText(find.byKey(const Key('quick.search')), 'git');
    await settle(tester, rounds: 4);
    await tester.tap(find.byKey(ValueKey('quick.row.$gh')));
    await settle(tester, rounds: 6);

    // The item, not a copy: its lines, the password hidden, the live code.
    expect(clip.copies, isEmpty);
    expect(c.read(quickPanelProvider).visible, isTrue);
    expect(find.byKey(Key('quick.item.$gh')), findsOneWidget);
    expect(find.text('octocat'), findsOneWidget);
    expect(find.text('gh-pass-1'), findsNothing);
    expect(find.text(TotpTile.group(Otp.totp(_secret))), findsOneWidget);
    await tester.tap(find.byKey(const Key('quick.field.reveal.password')));
    await settle(tester, rounds: 4);
    expect(find.text('gh-pass-1'), findsOneWidget);

    // Esc goes back to the list, search kept; the panel stays open.
    await _key(tester, LogicalKeyboardKey.escape);
    expect(c.read(quickPanelProvider).visible, isTrue);
    expect(find.byKey(Key('quick.item.$gh')), findsNothing);
    final field = tester.widget<TextField>(
      find.byKey(const Key('quick.search')),
    );
    expect(field.controller!.text, 'git');

    // Copy from the opened item: copied, closed, focus back to the previous app.
    await tester.tap(find.byKey(ValueKey('quick.row.$gh')));
    await settle(tester, rounds: 6);
    await tester.tap(find.byKey(const Key('quick.field.copy.password')));
    await settle(tester, rounds: 12);
    expect(clip.copies, ['gh-pass-1']);
    expect(c.read(quickPanelProvider).visible, isFalse);
    expect(bridge.calls.last, 'exit background');

    // Open Liso from the item: the main window, in front, on that item.
    await _open(tester, c);
    await tester.tap(find.byKey(const Key('segment.QuickTab.all')));
    await settle(tester, rounds: 4);
    await tester.tap(find.byKey(ValueKey('quick.row.$gh')));
    await settle(tester, rounds: 6);
    await tester.tap(find.byKey(const Key('quick.item.open')));
    await settle(tester, rounds: 10);
    expect(c.read(quickPanelProvider).visible, isFalse);
    expect(bridge.calls.last, 'exit front');
    expect(
      c.read(routerProvider).routeInformationProvider.value.uri.path,
      '/vault/item/$gh',
    );
  });

  testWidgets('a protected item opens only after re-authentication', (
    tester,
  ) async {
    final (c, _, clip, _) = await _pump(tester);
    final bank = _entryKey(c, 'Bank');
    await _open(tester, c);
    await tester.enterText(find.byKey(const Key('quick.search')), 'bank');
    await settle(tester, rounds: 4);
    await tester.tap(find.byKey(ValueKey('quick.row.$bank')));
    await settle(tester, rounds: 6);

    // Asked right away; cancelled, nothing shows.
    expect(find.byType(AlertDialog), findsOneWidget);
    await tester.tap(find.widgetWithText(TextButton, 'Cancel'));
    await settle(tester, rounds: 6);
    expect(find.text('banker'), findsNothing);
    expect(find.byKey(const Key('quick.item.authenticate')), findsOneWidget);

    await tester.tap(find.byKey(const Key('quick.item.authenticate')));
    await settle(tester, rounds: 6);
    await tester.enterText(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(TextField),
      ),
      testPassword,
    );
    await tester.tap(find.widgetWithText(FilledButton, 'Confirm'));
    await settle(tester, rounds: 20);
    expect(find.text('banker'), findsOneWidget);

    // Authenticated while open: the copy does not ask again.
    await tester.tap(find.byKey(const Key('quick.field.copy.password')));
    await settle(tester, rounds: 12);
    expect(find.byType(AlertDialog), findsNothing);
    expect(clip.copies, ['bank-pass-3']);
  });

  testWidgets(
    'Esc clears a search first; tab shortcuts; actions on the selected row',
    (tester) async {
      final (c, _, clip, _) = await _pump(tester);
      final gh = _entryKey(c, 'GitHub');
      final gm = _entryKey(c, 'Gmail');
      await _open(tester, c);

      // Ctrl+3 (⌘3 on macOS): All. Copy buttons only on the selected row (Bank, first).
      await _chord(tester, LogicalKeyboardKey.digit3);
      expect(find.text('GitHub'), findsOneWidget);
      expect(find.byKey(ValueKey('quick.copy.password.$gh')), findsNothing);
      await _key(tester, LogicalKeyboardKey.arrowDown); // GitHub
      expect(find.byKey(ValueKey('quick.copy.password.$gh')), findsOneWidget);
      expect(find.byKey(ValueKey('quick.copy.password.$gm')), findsNothing);
      // The footer says what Enter does.
      expect(
        find.descendant(
          of: find.byKey(const Key('quick.hints')),
          matching: find.text('Copy Password'),
        ),
        findsOneWidget,
      );

      // Ctrl+4: the 2FA tab, only the code button on the selected row.
      await _chord(tester, LogicalKeyboardKey.digit4);
      expect(find.byKey(ValueKey('quick.copy.code.$gh/totp')), findsOneWidget);
      expect(
        find.byKey(ValueKey('quick.copy.password.$gh/totp')),
        findsNothing,
      );
      await _chord(tester, LogicalKeyboardKey.digit1); // Favorites
      expect(find.text('Gmail'), findsOneWidget);
      expect(find.text('GitHub'), findsNothing);

      // Esc with a search clears it (the clear button too); the next Esc closes.
      await tester.enterText(find.byKey(const Key('quick.search')), 'git');
      await settle(tester, rounds: 4);
      expect(find.byKey(const Key('quick.search.clear')), findsOneWidget);
      await _key(tester, LogicalKeyboardKey.escape);
      expect(c.read(quickPanelProvider).visible, isTrue);
      final field = tester.widget<TextField>(
        find.byKey(const Key('quick.search')),
      );
      expect(field.controller!.text, isEmpty);
      expect(find.byKey(const Key('quick.search.clear')), findsNothing);
      await _key(tester, LogicalKeyboardKey.escape);
      expect(c.read(quickPanelProvider).visible, isFalse);

      // A copy shows "Copied to Clipboard" over the panel before it closes.
      await _open(tester, c);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await settle(tester, rounds: 3);
      expect(find.byKey(const Key('quick.copied')), findsOneWidget);
      await settle(tester, rounds: 12);
      expect(clip.copies, ['gm-pass-2']);
      expect(c.read(quickPanelProvider).visible, isFalse);
    },
  );

  testWidgets('hiding clears search and selection', (tester) async {
    final (c, _, _, _) = await _pump(tester);
    await _open(tester, c);
    await tester.tap(find.byKey(const Key('segment.QuickTab.all')));
    await tester.enterText(find.byKey(const Key('quick.search')), 'gmail');
    await settle(tester, rounds: 4);
    expect(find.text('GitHub'), findsNothing);

    // Losing focus hides the panel (after the open grace period).
    final ctl = c.read(quickPanelProvider.notifier);
    ctl.now = () => DateTime.now().add(const Duration(seconds: 5));
    await tester.runAsync(() async {
      (c.read(desktopBridgeProvider) as FakeBridge).events$.add(
        const WindowBlurred(),
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));
    });
    await settle(tester);
    expect(c.read(quickPanelProvider).visible, isFalse);
    expect(find.byKey(const Key('quick.panel')), findsNothing);
    ctl.now = DateTime.now;

    await _open(tester, c);
    final field = tester.widget<TextField>(
      find.byKey(const Key('quick.search')),
    );
    expect(field.controller!.text, isEmpty);
    expect(find.text('Gmail'), findsOneWidget); // back on Favorites
  });

  testWidgets('the tray menu and a closed window', (tester) async {
    final (c, bridge, _, _) = await _pump(tester);
    Future<void> send(DesktopEvent e) async {
      await tester.runAsync(() async {
        bridge.events$.add(e);
        await Future<void>.delayed(const Duration(milliseconds: 20));
      });
      await settle(tester);
    }

    await send(const WindowCloseIntercepted());
    expect(bridge.calls.last, 'hideMain');
    await send(const TrayMenuSelected(TrayAction.quickPanel));
    expect(c.read(quickPanelProvider).visible, isTrue);
    await send(const TrayMenuSelected(TrayAction.openLiso));
    expect(c.read(quickPanelProvider).visible, isFalse);
    expect(bridge.visible, isTrue);
    await send(const TrayMenuSelected(TrayAction.lock));
    expect(c.read(lisoStateProvider), LisoState.locked);
  });

  testWidgets('desktop settings persist', (tester) async {
    final (c, bridge, _, prefs) = await _pump(tester);
    c.read(routerProvider).go('/settings/security');
    await settle(tester, rounds: 15);
    await tester.scrollUntilVisible(
      find.byKey(const Key('tray.keep')),
      200,
      scrollable: find.byType(Scrollable).last,
    );
    // The lazy list builds rows inside its cache extent, below the viewport: bring it on screen.
    await tester.ensureVisible(find.byKey(const Key('tray.keep')));
    await settle(tester);
    expect(find.text('Desktop'), findsOneWidget);

    await tester.tap(find.byKey(const Key('tray.keep')));
    await settle(tester);
    expect(prefs.keepInTray, isFalse);
    expect(bridge.trayShown, isFalse);
    expect(bridge.intercept, isFalse, reason: 'closing quits again');

    await tester.ensureVisible(find.byKey(const Key('tray.login')));
    await tester.tap(find.byKey(const Key('tray.login')));
    await settle(tester);
    expect(prefs.openAtLogin, isTrue);
    expect(bridge.loginOn, isTrue);

    await tester.scrollUntilVisible(
      find.byKey(const Key('tray.password_auth')),
      200,
      scrollable: find.byType(Scrollable).last,
    );
    await settle(tester);
    await tester.tap(find.byKey(const Key('tray.password_auth')));
    await settle(tester);
    expect(prefs.quickPanelPasswordAuth, isTrue);

    // A taken shortcut keeps the previous one.
    final ctl = c.read(quickPanelProvider.notifier);
    bridge.taken.add('Ctrl+Alt+K');
    await tester.runAsync(() => ctl.setShortcut('Ctrl+Alt+K'));
    expect(prefs.quickPanelShortcut, 'CmdOrCtrl+Shift+Space');
    expect(bridge.registered, 'CmdOrCtrl+Shift+Space');
    await tester.runAsync(() => ctl.setShortcut('Ctrl+Alt+P'));
    expect(prefs.quickPanelShortcut, 'Ctrl+Alt+P');
    expect(bridge.registered, 'Ctrl+Alt+P');
    await tester.runAsync(() => ctl.setShortcut(''));
    expect(prefs.quickPanelShortcut, '');
    expect(bridge.registered, isNull);
    await settle(tester);
    expect(find.byKey(const Key('tray.shortcut_value')), findsOneWidget);

    // The shortcut recorder.
    await tester.ensureVisible(find.byKey(const Key('tray.shortcut')));
    await tester.tap(find.byKey(const Key('tray.shortcut')));
    await settle(tester);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyJ);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await settle(tester, rounds: 3);
    expect(find.text('Ctrl+Alt+J'), findsOneWidget);
    await tester.tap(find.byKey(const Key('shortcut.save')));
    await settle(tester);
    expect(prefs.quickPanelShortcut, 'Ctrl+Alt+J');
    expect(bridge.registered, 'Ctrl+Alt+J');
  });
}

/// The row key of the item titled [title].
String _entryKey(ProviderContainer c, String title) {
  final liso = c.read(lisoProvider).requireValue;
  final vi = liso.items.list().firstWhere((v) => v.item.title == title);
  return '${vi.vaultId}/${vi.item.id}';
}
