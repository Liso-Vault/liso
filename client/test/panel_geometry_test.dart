// SPDX-License-Identifier: AGPL-3.0-only
// Where the quick panel opens: anchored to the tray / menu bar icon, clamped to the screen.

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:liso/features/tray/panel_geometry.dart';
import 'package:liso/features/tray/shortcut_recorder.dart';

void main() {
  const size = Size(380, 520);
  // macOS: 1440x900 display, menu bar 25 pt, dock at the bottom.
  const mac = Rect.fromLTWH(0, 25, 1440, 800);
  // Windows: 1920x1080 display, taskbar 48 px at the bottom.
  const win = Rect.fromLTWH(0, 0, 1920, 1032);

  void inside(Rect r, Rect work, {double margin = 8}) {
    expect(r.left, greaterThanOrEqualTo(work.left + margin));
    expect(r.top, greaterThanOrEqualTo(work.top + margin));
    expect(r.right, lessThanOrEqualTo(work.right - margin));
    expect(r.bottom, lessThanOrEqualTo(work.bottom - margin));
  }

  test('macOS: under the menu bar icon, centered on it', () {
    final r = quickPanelRect(
      size: size,
      workAreas: const [mac],
      trayIcon: const Rect.fromLTWH(1000, 0, 24, 24),
    );
    expect(r.size, size);
    expect(r.center.dx, 1012);
    expect(r.top, 33); // work area top + margin (below the icon + gap)
    inside(r, mac);
  });

  test('macOS: an icon near the right edge is clamped on screen', () {
    final r = quickPanelRect(
      size: size,
      workAreas: const [mac],
      trayIcon: const Rect.fromLTWH(1410, 0, 24, 24),
    );
    expect(r.right, 1432);
    inside(r, mac);
  });

  test('Windows: above a bottom taskbar icon', () {
    final r = quickPanelRect(
      size: size,
      workAreas: const [win],
      trayIcon: const Rect.fromLTWH(1700, 1040, 24, 24),
    );
    expect(r.bottom, 1024);
    expect(r.center.dx, 1712);
    inside(r, win);
  });

  test('Windows: taskbar on the left or right edge', () {
    const leftWork = Rect.fromLTWH(48, 0, 1872, 1080);
    final l = quickPanelRect(
      size: size,
      workAreas: const [leftWork],
      trayIcon: const Rect.fromLTWH(12, 900, 24, 24),
    );
    expect(l.left, 56);
    inside(l, leftWork);

    const rightWork = Rect.fromLTWH(0, 0, 1872, 1080);
    final r = quickPanelRect(
      size: size,
      workAreas: const [rightWork],
      trayIcon: const Rect.fromLTWH(1884, 500, 24, 24),
    );
    expect(r.right, 1864);
    expect(r.center.dy, 512);
    inside(r, rightWork);
  });

  test('Windows: an icon in the overflow flyout opens toward the middle', () {
    final r = quickPanelRect(
      size: size,
      workAreas: const [win],
      trayIcon: const Rect.fromLTWH(1600, 950, 24, 24),
    );
    expect(r.bottom, lessThanOrEqualTo(950));
    inside(r, win);
  });

  test('picks the display holding the icon', () {
    const second = Rect.fromLTWH(1920, 0, 1280, 984);
    final r = quickPanelRect(
      size: size,
      workAreas: const [win, second],
      trayIcon: const Rect.fromLTWH(3100, 990, 24, 24),
    );
    inside(r, second);
    expect(r.right, 3192);
  });

  test('Linux without icon bounds: near the pointer, clamped', () {
    const gnome = Rect.fromLTWH(0, 32, 1920, 1048);
    final top = quickPanelRect(
      size: size,
      workAreas: const [gnome],
      cursor: const Offset(1900, 10),
    );
    inside(top, gnome);
    expect(top.top, 40);
    final bottom = quickPanelRect(
      size: size,
      workAreas: const [gnome],
      cursor: const Offset(30, 1070),
    );
    inside(bottom, gnome);
    expect(bottom.left, 8);
  });

  test('no icon and no pointer: top right of the primary work area', () {
    final r = quickPanelRect(size: size, workAreas: const [mac, win]);
    expect(r.topRight, const Offset(1432, 33));
  });

  test('a work area smaller than the panel pins to its top left', () {
    const tiny = Rect.fromLTWH(0, 0, 300, 400);
    final r = quickPanelRect(
      size: size,
      workAreas: const [tiny],
      trayIcon: const Rect.fromLTWH(280, 410, 16, 16),
    );
    expect(r.topLeft, const Offset(8, 8));
  });

  test('no displays reported still gives a usable rectangle', () {
    final r = quickPanelRect(size: size, workAreas: const []);
    expect(r.size, size);
    expect(r.left, greaterThanOrEqualTo(0));
  });

  group('shortcuts', () {
    test('format per platform', () {
      expect(formatAccelerator('CmdOrCtrl+Shift+L', mac: true), '⇧⌘L');
      expect(
        formatAccelerator('CmdOrCtrl+Shift+L', mac: false),
        'Ctrl+Shift+L',
      );
      expect(formatAccelerator('Ctrl+Alt+F5', mac: true), '⌃⌥F5');
      expect(formatAccelerator('Super+Space', mac: false), 'Super+Space');
      expect(formatAccelerator('', mac: true), '');
    });

    test('recording needs a real modifier and a plain key', () {
      String? rec(
        LogicalKeyboardKey k, {
        bool meta = false,
        bool control = false,
        bool alt = false,
        bool shift = false,
        bool mac = false,
      }) => acceleratorFor(
        k,
        meta: meta,
        control: control,
        alt: alt,
        shift: shift,
        mac: mac,
      );
      expect(
        rec(LogicalKeyboardKey.keyL, meta: true, shift: true, mac: true),
        'Cmd+Shift+L',
      );
      expect(
        rec(LogicalKeyboardKey.keyL, control: true, shift: true),
        'Ctrl+Shift+L',
      );
      expect(rec(LogicalKeyboardKey.digit7, alt: true), 'Alt+7');
      expect(rec(LogicalKeyboardKey.f9, control: true), 'Ctrl+F9');
      // Shift alone would swallow capital letters everywhere.
      expect(rec(LogicalKeyboardKey.keyL, shift: true), isNull);
      expect(rec(LogicalKeyboardKey.keyL), isNull);
      expect(rec(LogicalKeyboardKey.tab, control: true), isNull);
    });
  });
}
