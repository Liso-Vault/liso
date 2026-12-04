// SPDX-License-Identifier: AGPL-3.0-only
import 'package:flutter/services.dart';
import 'package:liso_sdk/liso_sdk.dart';
import 'package:material_ui/material_ui.dart';
import 'package:material_symbols_icons/symbols.dart';

import '../l10n/l10n.dart';
import 'widgets.dart' show dismissKeyboard;

/// User-facing text for a [PinProblem]. [min] is the device's minimum ([Liso.pinMinLength]).
String pinProblemText(PinProblem p, {int min = PinPolicy.minLength}) =>
    switch (p) {
      PinProblem.notDigits => t('pin_digits_only'),
      PinProblem.tooShort || PinProblem.tooLong => t(
        'pin_length',
        args: {'min': '$min', 'max': '${PinPolicy.maxLength}'},
      ),
      PinProblem.tooSimple => t('pin_too_simple'),
    };

/// PIN entry for the unlock screen: dots for the digits typed so far and an on-screen keypad.
/// It also takes a hardware keyboard while focused (digits, Backspace, Enter), so it works on
/// desktop without the keypad. [onSubmitted] gets the PIN; the parent clears [controller].
class PinPad extends StatefulWidget {
  const PinPad({
    super.key,
    required this.controller,
    required this.onSubmitted,
    this.busy = false,
    this.error,
  });

  final TextEditingController controller;
  final ValueChanged<String> onSubmitted;
  final bool busy;
  final String? error;

  @override
  State<PinPad> createState() => _PinPadState();
}

class _PinPadState extends State<PinPad> {
  final _focus = FocusNode(debugLabel: 'pin-pad');

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_changed);
  }

  @override
  void didUpdateWidget(PinPad old) {
    super.didUpdateWidget(old);
    if (old.controller != widget.controller) {
      old.controller.removeListener(_changed);
      widget.controller.addListener(_changed);
    }
  }

  @override
  void dispose() {
    widget.controller.removeListener(_changed);
    _focus.dispose();
    super.dispose();
  }

  void _changed() => setState(() {});

  String get _pin => widget.controller.text;

  void _digit(String d) {
    if (widget.busy || _pin.length >= PinPolicy.maxLength) return;
    widget.controller.text = _pin + d;
  }

  void _backspace() {
    if (widget.busy || _pin.isEmpty) return;
    widget.controller.text = _pin.substring(0, _pin.length - 1);
  }

  void _submit() {
    if (widget.busy || _pin.length < PinPolicy.minLength) return;
    widget.onSubmitted(_pin);
  }

  KeyEventResult _onKey(FocusNode _, KeyEvent e) {
    if (e is! KeyDownEvent && e is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final k = e.logicalKey;
    if (k == LogicalKeyboardKey.backspace) {
      _backspace();
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.enter || k == LogicalKeyboardKey.numpadEnter) {
      _submit();
      return KeyEventResult.handled;
    }
    final c = e.character;
    if (c != null && c.length == 1 && RegExp('[0-9]').hasMatch(c)) {
      _digit(c);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final dots = _pin.length < PinPolicy.minLength
        ? PinPolicy.minLength
        : _pin.length;
    Widget key(String label, {Key? k, VoidCallback? onTap, Widget? child}) =>
        Expanded(
          child: Padding(
            padding: const EdgeInsets.all(6),
            child: SizedBox(
              height: 60,
              child: TextButton(
                key: k,
                onPressed: widget.busy ? null : onTap,
                style: TextButton.styleFrom(
                  shape: const CircleBorder(),
                  textStyle: Theme.of(context).textTheme.headlineSmall,
                ),
                child: child ?? Text(label),
              ),
            ),
          ),
        );
    Widget row(List<String> digits) => Row(
      children: [
        for (final d in digits)
          key(d, k: Key('pin.key.$d'), onTap: () => _digit(d)),
      ],
    );

    return Focus(
      focusNode: _focus,
      autofocus: true,
      onKeyEvent: _onKey,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Semantics(
            label: t('enter_your_pin'),
            value: '${_pin.length}',
            child: Wrap(
              alignment: WrapAlignment.center,
              spacing: 12,
              runSpacing: 8,
              children: [
                for (var i = 0; i < dots; i++)
                  AnimatedContainer(
                    duration: const Duration(milliseconds: 120),
                    width: 14,
                    height: 14,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: i < _pin.length ? scheme.primary : null,
                      border: Border.all(
                        color: i < _pin.length
                            ? scheme.primary
                            : scheme.outline,
                        width: 1.5,
                      ),
                    ),
                  ),
              ],
            ),
          ),
          SizedBox(
            height: 40,
            child: Center(
              child: widget.error == null
                  ? null
                  : Text(
                      widget.error!,
                      key: const Key('pin.error'),
                      textAlign: TextAlign.center,
                      style: TextStyle(color: scheme.error),
                    ),
            ),
          ),
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 300),
            child: Column(
              children: [
                row(const ['1', '2', '3']),
                row(const ['4', '5', '6']),
                row(const ['7', '8', '9']),
                Row(
                  children: [
                    key(
                      '',
                      k: const Key('pin.backspace'),
                      onTap: _backspace,
                      child: Icon(
                        Symbols.backspace_rounded,
                        semanticLabel: t('delete'),
                      ),
                    ),
                    key(
                      '0',
                      k: const Key('pin.key.0'),
                      onTap: () => _digit('0'),
                    ),
                    key(
                      '',
                      k: const Key('pin.submit'),
                      onTap: _pin.length >= PinPolicy.minLength
                          ? _submit
                          : null,
                      child: widget.busy
                          ? const SizedBox.square(
                              dimension: 20,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : Icon(
                              Symbols.arrow_forward_rounded,
                              semanticLabel: t('unlock'),
                            ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// Asks for a PIN in a dialog (numeric, obscured). Returns null when cancelled, and an empty
/// string when the user picked [alternativeLabel] (for example "Use Master Password").
Future<String?> pinInputDialog(
  BuildContext context, {
  required String title,
  String? label,
  String? alternativeLabel,
  String? confirmLabel,
}) => showDialog<String>(
  context: context,
  builder: (c) => _PinDialog(
    title: title,
    label: label,
    alternativeLabel: alternativeLabel,
    confirmLabel: confirmLabel,
  ),
);

class _PinDialog extends StatefulWidget {
  const _PinDialog({
    required this.title,
    required this.label,
    required this.alternativeLabel,
    required this.confirmLabel,
  });
  final String title;
  final String? label;
  final String? alternativeLabel;
  final String? confirmLabel;

  @override
  State<_PinDialog> createState() => _PinDialogState();
}

class _PinDialogState extends State<_PinDialog> {
  final _ctl = TextEditingController();

  @override
  void dispose() {
    _ctl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    // Small phones with the number pad up leave too little height for title, field and three
    // buttons: the title and field scroll, the buttons stay.
    scrollable: true,
    title: Text(widget.title),
    content: TextField(
      key: const Key('pin.dialog.field'),
      controller: _ctl,
      autofocus: true,
      obscureText: true,
      autocorrect: false,
      enableSuggestions: false,
      enableIMEPersonalizedLearning: false,
      keyboardType: TextInputType.number,
      textInputAction: TextInputAction.done,
      maxLength: PinPolicy.maxLength,
      inputFormatters: [FilteringTextInputFormatter.digitsOnly],
      // The number pad has no return key; Confirm stays above it (the dialog moves up).
      onTapOutside: dismissKeyboard,
      decoration: InputDecoration(
        labelText: widget.label ?? t('pin'),
        counterText: '',
      ),
      onSubmitted: (v) => Navigator.pop(context, v.isEmpty ? null : v),
    ),
    actions: [
      if (widget.alternativeLabel != null)
        TextButton(
          key: const Key('pin.dialog.alternative'),
          onPressed: () => Navigator.pop(context, ''),
          child: Text(widget.alternativeLabel!),
        ),
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: Text(t('cancel')),
      ),
      FilledButton(
        key: const Key('pin.dialog.confirm'),
        onPressed: () =>
            Navigator.pop(context, _ctl.text.isEmpty ? null : _ctl.text),
        child: Text(widget.confirmLabel ?? t('confirm')),
      ),
    ],
  );
}
