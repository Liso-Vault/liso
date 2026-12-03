// SPDX-License-Identifier: AGPL-3.0-only
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../l10n/l10n.dart';

/// The default quick panel shortcut: ⌘⇧Space on macOS, Ctrl+Shift+Space on Windows and Linux.
const String defaultQuickPanelShortcut = 'CmdOrCtrl+Shift+Space';

/// How [accelerator] reads to the user: `⌘⇧L` on macOS, `Ctrl+Shift+L` elsewhere.
String formatAccelerator(String accelerator, {required bool mac}) {
  if (accelerator.isEmpty) return '';
  final parts = accelerator.split('+');
  final key = parts.last;
  final mods = {for (final p in parts.take(parts.length - 1)) p.toLowerCase()};
  final cmd = mods.any(
    (m) => const ['cmd', 'command', 'meta', 'super'].contains(m),
  );
  final cmdOrCtrl =
      mods.contains('cmdorctrl') || mods.contains('commandorcontrol');
  final ctrl = mods.contains('ctrl') || mods.contains('control');
  final alt = mods.contains('alt') || mods.contains('option');
  final shift = mods.contains('shift');
  if (mac) {
    return [
      if (ctrl) '⌃',
      if (alt) '⌥',
      if (shift) '⇧',
      if (cmd || cmdOrCtrl) '⌘',
      key,
    ].join();
  }
  return [
    if (ctrl || cmdOrCtrl) 'Ctrl',
    if (alt) 'Alt',
    if (shift) 'Shift',
    if (cmd) 'Super',
    key,
  ].join('+');
}

/// The accelerator for [key] pressed with these modifiers, or null when it cannot be a global
/// shortcut: it needs ⌘, Ctrl, Alt (or Super) so it never swallows plain typing, and a
/// letter, digit, function key or Space.
String? acceleratorFor(
  LogicalKeyboardKey key, {
  required bool meta,
  required bool control,
  required bool alt,
  required bool shift,
  required bool mac,
}) {
  final name = _keyName(key);
  if (name == null) return null;
  if (!meta && !control && !alt) return null;
  final mods = mac
      ? [
          if (meta) 'Cmd',
          if (control) 'Ctrl',
          if (alt) 'Alt',
          if (shift) 'Shift',
        ]
      : [
          if (control) 'Ctrl',
          if (alt) 'Alt',
          if (shift) 'Shift',
          if (meta) 'Super',
        ];
  return [...mods, name].join('+');
}

String? _keyName(LogicalKeyboardKey key) {
  final id = key.keyId;
  if (id >= LogicalKeyboardKey.keyA.keyId &&
      id <= LogicalKeyboardKey.keyZ.keyId) {
    return String.fromCharCode(
      'A'.codeUnitAt(0) + id - LogicalKeyboardKey.keyA.keyId,
    );
  }
  if (id >= LogicalKeyboardKey.digit0.keyId &&
      id <= LogicalKeyboardKey.digit9.keyId) {
    return '${id - LogicalKeyboardKey.digit0.keyId}';
  }
  const fKeys = [
    LogicalKeyboardKey.f1,
    LogicalKeyboardKey.f2,
    LogicalKeyboardKey.f3,
    LogicalKeyboardKey.f4,
    LogicalKeyboardKey.f5,
    LogicalKeyboardKey.f6,
    LogicalKeyboardKey.f7,
    LogicalKeyboardKey.f8,
    LogicalKeyboardKey.f9,
    LogicalKeyboardKey.f10,
    LogicalKeyboardKey.f11,
    LogicalKeyboardKey.f12,
  ];
  final f = fKeys.indexOf(key);
  if (f >= 0) return 'F${f + 1}';
  if (key == LogicalKeyboardKey.space) return 'Space';
  return null;
}

/// Records a new shortcut. Returns the accelerator, `''` for none, or null when cancelled.
Future<String?> recordShortcut(
  BuildContext context, {
  required String current,
  required bool mac,
}) => showDialog<String>(
  context: context,
  builder: (_) => _RecorderDialog(current: current, mac: mac),
);

class _RecorderDialog extends StatefulWidget {
  const _RecorderDialog({required this.current, required this.mac});
  final String current;
  final bool mac;

  @override
  State<_RecorderDialog> createState() => _RecorderDialogState();
}

class _RecorderDialogState extends State<_RecorderDialog> {
  String? _recorded;

  KeyEventResult _onKey(FocusNode _, KeyEvent e) {
    if (e is! KeyDownEvent) return KeyEventResult.handled;
    if (e.logicalKey == LogicalKeyboardKey.escape) {
      Navigator.pop(context);
      return KeyEventResult.handled;
    }
    final kb = HardwareKeyboard.instance;
    final a = acceleratorFor(
      e.logicalKey,
      meta: kb.isMetaPressed,
      control: kb.isControlPressed,
      alt: kb.isAltPressed,
      shift: kb.isShiftPressed,
      mac: widget.mac,
    );
    if (a != null) setState(() => _recorded = a);
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final shown = _recorded ?? widget.current;
    return AlertDialog(
      title: Text(t('quick_panel_shortcut')),
      content: Focus(
        autofocus: true,
        onKeyEvent: _onKey,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(t('quick_panel_shortcut_press_desc')),
            const SizedBox(height: 16),
            Container(
              key: const Key('shortcut.recorded'),
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
              decoration: BoxDecoration(
                color: theme.colorScheme.onSurface.withValues(alpha: 0.06),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Text(
                shown.isEmpty
                    ? t('none')
                    : formatAccelerator(shown, mac: widget.mac),
                style: theme.textTheme.titleLarge,
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          key: const Key('shortcut.none'),
          onPressed: () => Navigator.pop(context, ''),
          child: Text(t('none')),
        ),
        TextButton(
          key: const Key('shortcut.reset'),
          onPressed: () => Navigator.pop(context, defaultQuickPanelShortcut),
          child: Text(t('quick_panel_shortcut_reset')),
        ),
        FilledButton(
          key: const Key('shortcut.save'),
          onPressed: _recorded == null
              ? null
              : () => Navigator.pop(context, _recorded),
          child: Text(t('save')),
        ),
      ],
    );
  }
}
