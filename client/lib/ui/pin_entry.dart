// SPDX-License-Identifier: AGPL-3.0-only
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:liso_sdk/liso_sdk.dart';
import 'package:material_ui/material_ui.dart';
import 'package:material_symbols_icons/symbols.dart';

import '../l10n/l10n.dart';
import 'adaptive_sheet.dart' show mediumBreakpoint;
import 'code_boxes.dart';
import 'spring_sheet.dart';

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

/// PIN entry: a box per digit (filled ones show a dot) and an on-screen keypad. It also takes a
/// hardware keyboard while focused (digits, Backspace, Enter, Escape is left to the route), so
/// it works on desktop without the keypad. [onSubmitted] gets the PIN; the parent clears
/// [controller]. A new [error] (or a new [errorSignal] with the same text) shakes the boxes.
/// Used by the unlock screen, the tray's quick unlock and [pinInputDialog].
class PinPad extends StatefulWidget {
  const PinPad({
    super.key,
    required this.controller,
    required this.onSubmitted,
    this.busy = false,
    this.error,
    this.errorSignal = 0,
    this.minLength = PinPolicy.minLength,
    this.submitLabel,
    this.autofocus = true,
  });

  final TextEditingController controller;
  final ValueChanged<String> onSubmitted;
  final bool busy;
  final String? error;

  /// Bump to shake again when [error] keeps the same text (for example a second mismatch).
  final int errorSignal;

  /// Digits needed before the submit key turns on.
  final int minLength;

  /// Screen-reader label of the submit key (default "Unlock").
  final String? submitLabel;
  final bool autofocus;

  @override
  State<PinPad> createState() => _PinPadState();
}

class _PinPadState extends State<PinPad> with SingleTickerProviderStateMixin {
  final _focus = FocusNode(debugLabel: 'pin-pad');
  late final _shake = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 420),
  );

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
    if (widget.error != null &&
        (widget.error != old.error || widget.errorSignal != old.errorSignal)) {
      _shake.forward(from: 0);
      HapticFeedback.heavyImpact();
    }
  }

  @override
  void dispose() {
    widget.controller.removeListener(_changed);
    _focus.dispose();
    _shake.dispose();
    super.dispose();
  }

  void _changed() => setState(() {});

  String get _pin => widget.controller.text;

  void _digit(String d) {
    if (widget.busy || _pin.length >= PinPolicy.maxLength) return;
    HapticFeedback.selectionClick();
    widget.controller.text = _pin + d;
  }

  void _backspace() {
    if (widget.busy || _pin.isEmpty) return;
    HapticFeedback.selectionClick();
    widget.controller.text = _pin.substring(0, _pin.length - 1);
  }

  void _clear() {
    if (widget.busy || _pin.isEmpty) return;
    HapticFeedback.mediumImpact();
    widget.controller.clear();
  }

  void _submit() {
    if (widget.busy || _pin.length < widget.minLength) return;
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
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final hasError = widget.error != null;
    final canSubmit = !widget.busy && _pin.length >= widget.minLength;
    // Shorter phones get smaller keys so the whole sheet fits without scrolling.
    final short = MediaQuery.sizeOf(context).height < 760;

    Widget cell({required Widget child}) => Expanded(
      child: Padding(
        padding: EdgeInsets.symmetric(
          horizontal: short ? 10 : 8,
          vertical: short ? 2 : 5,
        ),
        child: AspectRatio(aspectRatio: 1, child: child),
      ),
    );

    Widget digitKey(String d) => cell(
      child: Material(
        color: scheme.surfaceContainerHighest.withValues(alpha: 0.7),
        shape: const CircleBorder(),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          key: Key('pin.key.$d'),
          onTap: widget.busy ? null : () => _digit(d),
          child: Center(
            child: Text(
              d,
              style: theme.textTheme.headlineSmall?.copyWith(
                fontWeight: FontWeight.w500,
                color: widget.busy
                    ? scheme.onSurface.withValues(alpha: 0.38)
                    : scheme.onSurface,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ),
        ),
      ),
    );

    Widget row(List<String> digits) =>
        Row(children: [for (final d in digits) digitKey(d)]);

    // One box per digit: the minimum always shows, and past it one fainter "optional" box
    // invites more digits until the maximum.
    final len = _pin.length;
    final slots = len < widget.minLength
        ? widget.minLength
        : (len < PinPolicy.maxLength ? len + 1 : len);
    final boxHeight = short ? 36.0 : 52.0;
    // Tighter gaps for long PINs, so the boxes stay a usable size in a narrow sheet.
    final boxGap = slots > 8 ? 5.0 : 8.0;
    final boxRow = LayoutBuilder(
      builder: (context, constraints) {
        final fit = (constraints.maxWidth - boxGap * (slots - 1)) / slots;
        final boxWidth = math.min(short ? 32.0 : 44.0, fit);
        return CodeShake(
          controller: _shake,
          child: Semantics(
            label: t('enter_your_pin'),
            value: '$len',
            liveRegion: true,
            child: ExcludeSemantics(
              child: Row(
                key: const Key('pin.boxes'),
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  for (var i = 0; i < slots; i++) ...[
                    if (i > 0) SizedBox(width: boxGap),
                    CodeBox(
                      digit: i < len ? _pin[i] : null,
                      obscure: true,
                      active: !widget.busy && i == len,
                      invalid: hasError,
                      optional: i >= widget.minLength && i >= len,
                      width: boxWidth,
                      height: math.min(boxHeight, boxWidth * 1.2),
                    ),
                  ],
                ],
              ),
            ),
          ),
        );
      },
    );

    return Focus(
      focusNode: _focus,
      autofocus: widget.autofocus,
      onKeyEvent: _onKey,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(
            height: boxHeight,
            child: Center(child: boxRow),
          ),
          SizedBox(
            height: short ? 30 : 40,
            child: Center(
              child: AnimatedSwitcher(
                duration: const Duration(milliseconds: 180),
                child: hasError
                    ? Text(
                        widget.error!,
                        key: const Key('pin.error'),
                        textAlign: TextAlign.center,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: scheme.error,
                        ),
                      )
                    : const SizedBox.shrink(),
              ),
            ),
          ),
          Center(
            child: ConstrainedBox(
              constraints: BoxConstraints(maxWidth: short ? 232 : 288),
              child: Column(
                children: [
                  row(const ['1', '2', '3']),
                  row(const ['4', '5', '6']),
                  row(const ['7', '8', '9']),
                  Row(
                    children: [
                      cell(
                        child: Tooltip(
                          message: t('delete'),
                          child: Material(
                            type: MaterialType.transparency,
                            shape: const CircleBorder(),
                            clipBehavior: Clip.antiAlias,
                            child: InkWell(
                              key: const Key('pin.backspace'),
                              onTap: widget.busy || _pin.isEmpty
                                  ? null
                                  : _backspace,
                              onLongPress: widget.busy || _pin.isEmpty
                                  ? null
                                  : _clear,
                              child: Icon(
                                Symbols.backspace_rounded,
                                semanticLabel: t('delete'),
                                color: _pin.isEmpty
                                    ? scheme.onSurface.withValues(alpha: 0.3)
                                    : scheme.onSurfaceVariant,
                              ),
                            ),
                          ),
                        ),
                      ),
                      digitKey('0'),
                      cell(
                        child: AnimatedContainer(
                          duration: const Duration(milliseconds: 160),
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: canSubmit || widget.busy
                                ? scheme.primary
                                : Colors.transparent,
                          ),
                          child: Material(
                            type: MaterialType.transparency,
                            shape: const CircleBorder(),
                            clipBehavior: Clip.antiAlias,
                            child: InkWell(
                              key: const Key('pin.submit'),
                              onTap: canSubmit ? _submit : null,
                              child: Center(
                                child: widget.busy
                                    ? SizedBox.square(
                                        dimension: 22,
                                        child: CircularProgressIndicator(
                                          strokeWidth: 2.4,
                                          color: scheme.onPrimary,
                                        ),
                                      )
                                    : Icon(
                                        Symbols.arrow_forward_rounded,
                                        semanticLabel:
                                            widget.submitLabel ?? t('unlock'),
                                        color: canSubmit
                                            ? scheme.onPrimary
                                            : scheme.onSurface.withValues(
                                                alpha: 0.3,
                                              ),
                                      ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// What [pinInputDialog]'s `verify` callback decided about a PIN.
class PinCheck {
  const PinCheck._(this._kind, [this.message]);

  /// The PIN is right: the dialog closes and returns it.
  const PinCheck.accept() : this._(_PinCheckKind.accept);

  /// Wrong: the dialog stays open, clears the boxes and shows [message].
  const PinCheck.retry(String message) : this._(_PinCheckKind.retry, message);

  /// PIN entry can't continue (slot gone, too many attempts): the dialog closes as if the
  /// alternative was picked, after showing [message] in a snack bar when given.
  const PinCheck.fallback([String? message])
    : this._(_PinCheckKind.fallback, message);

  final _PinCheckKind _kind;
  final String? message;
}

enum _PinCheckKind { accept, retry, fallback }

/// Asks for a PIN on a keypad: a bottom sheet on phones (the keypad sits under the thumb and no
/// system keyboard covers it), a dialog on wider screens. Returns null when cancelled, and an
/// empty string when the user picked [alternativeLabel] (for example "Use Master Password").
/// With [verify], each submitted PIN is checked in place: wrong PINs shake and show the reason
/// without closing, so the user can try again right away.
Future<String?> pinInputDialog(
  BuildContext context, {
  required String title,
  String? label,
  String? alternativeLabel,
  String? confirmLabel,
  IconData icon = Symbols.pin_rounded,
  Future<PinCheck> Function(String pin)? verify,
}) {
  final messenger = ScaffoldMessenger.maybeOf(context);
  return _showPinSurface(
    context,
    (c) => _PinEntrySheet(
      title: title,
      subtitle: label,
      icon: icon,
      alternativeLabel: alternativeLabel,
      submitLabel: confirmLabel,
      verify: verify,
      messenger: messenger,
    ),
  );
}

/// Creating a PIN: enter it, then enter it again, in one sheet. Rules ([PinPolicy.check] with
/// [minLength]) and a mismatch are reported in place, so the user never has to start over from
/// Settings. Returns the new PIN, or null when cancelled.
Future<String?> pinSetupDialog(
  BuildContext context, {
  int minLength = PinPolicy.minLength,
}) => _showPinSurface(context, (c) => _PinSetupSheet(minLength: minLength));

Future<String?> _showPinSurface(BuildContext context, WidgetBuilder builder) {
  // The keypad replaces the system keyboard: drop any focused field first, so it does not
  // come back when the PIN surface closes.
  FocusManager.instance.primaryFocus?.unfocus();
  if (MediaQuery.sizeOf(context).width >= mediumBreakpoint) {
    return showDialog<String>(
      context: context,
      builder: (c) => Dialog(
        key: const Key('pin.dialog'),
        insetPadding: const EdgeInsets.all(24),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 380),
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(24, 28, 24, 16),
            child: builder(c),
          ),
        ),
      ),
    );
  }
  // A spring sheet that follows the finger. The scroll view only scrolls on screens too short
  // for the keypad; when the content fits it takes no drags, so swiping down closes the sheet.
  return showSpringBottomSheet<String>(
    context: context,
    builder: (c) => SingleChildScrollView(
      key: const Key('pin.dialog'),
      padding: const EdgeInsets.fromLTRB(24, 0, 24, 12),
      child: builder(c),
    ),
  );
}

/// Icon badge, title and subtitle above the keypad.
class _PinHeader extends StatelessWidget {
  const _PinHeader({
    super.key,
    required this.icon,
    required this.title,
    this.subtitle,
    this.step,
  });
  final IconData icon;
  final String title;
  final String? subtitle;
  final String? step;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final showIcon = MediaQuery.sizeOf(context).height >= 640;
    return Column(
      children: [
        if (showIcon) ...[
          Container(
            width: 56,
            height: 56,
            decoration: BoxDecoration(
              color: scheme.primaryContainer,
              shape: BoxShape.circle,
            ),
            child: Icon(icon, size: 28, color: scheme.onPrimaryContainer),
          ),
          const SizedBox(height: 14),
        ],
        if (step != null) ...[
          Text(
            step!,
            style: theme.textTheme.labelMedium?.copyWith(
              color: scheme.primary,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 4),
        ],
        Text(
          title,
          key: const Key('pin.dialog.title'),
          textAlign: TextAlign.center,
          style: theme.textTheme.titleLarge,
        ),
        if (subtitle != null && subtitle!.isNotEmpty) ...[
          const SizedBox(height: 6),
          Text(
            subtitle!,
            textAlign: TextAlign.center,
            style: theme.textTheme.bodyMedium?.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          ),
        ],
        SizedBox(height: showIcon ? 22 : 14),
      ],
    );
  }
}

class _PinEntrySheet extends StatefulWidget {
  const _PinEntrySheet({
    required this.title,
    required this.subtitle,
    required this.icon,
    required this.alternativeLabel,
    required this.submitLabel,
    required this.verify,
    required this.messenger,
  });
  final String title;
  final String? subtitle;
  final IconData icon;
  final String? alternativeLabel;
  final String? submitLabel;
  final Future<PinCheck> Function(String pin)? verify;
  final ScaffoldMessengerState? messenger;

  @override
  State<_PinEntrySheet> createState() => _PinEntrySheetState();
}

class _PinEntrySheetState extends State<_PinEntrySheet> {
  final _ctl = TextEditingController();
  String? _error;
  int _errorSignal = 0;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _ctl.addListener(() {
      // Typing again clears the last error.
      if (_error != null && _ctl.text.isNotEmpty) setState(() => _error = null);
    });
  }

  @override
  void dispose() {
    _ctl.dispose();
    super.dispose();
  }

  Future<void> _submit(String pin) async {
    final verify = widget.verify;
    if (verify == null) {
      Navigator.pop(context, pin);
      return;
    }
    setState(() => _busy = true);
    final PinCheck r;
    try {
      r = await verify(pin);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
    if (!mounted) return;
    switch (r._kind) {
      case _PinCheckKind.accept:
        Navigator.pop(context, pin);
      case _PinCheckKind.retry:
        _ctl.clear();
        setState(() {
          _error = r.message;
          _errorSignal++;
        });
      case _PinCheckKind.fallback:
        if (r.message != null) {
          widget.messenger?.showSnackBar(SnackBar(content: Text(r.message!)));
        }
        Navigator.pop(context, '');
    }
  }

  @override
  Widget build(BuildContext context) => Column(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      _PinHeader(
        icon: widget.icon,
        title: widget.title,
        subtitle: widget.subtitle,
      ),
      PinPad(
        key: const Key('pin.dialog.pad'),
        controller: _ctl,
        busy: _busy,
        error: _error,
        errorSignal: _errorSignal,
        submitLabel: widget.submitLabel ?? t('confirm'),
        onSubmitted: _submit,
      ),
      const SizedBox(height: 12),
      _PinFooter(alternativeLabel: widget.alternativeLabel, busy: _busy),
    ],
  );
}

/// "Use Master Password" (optional) and Cancel under the keypad.
class _PinFooter extends StatelessWidget {
  const _PinFooter({this.alternativeLabel, this.busy = false});
  final String? alternativeLabel;
  final bool busy;

  @override
  Widget build(BuildContext context) => Wrap(
    alignment: WrapAlignment.center,
    spacing: 8,
    children: [
      if (alternativeLabel != null)
        TextButton(
          key: const Key('pin.dialog.alternative'),
          onPressed: busy ? null : () => Navigator.pop(context, ''),
          child: Text(alternativeLabel!),
        ),
      TextButton(
        key: const Key('pin.dialog.cancel'),
        onPressed: busy ? null : () => Navigator.pop(context),
        child: Text(t('cancel')),
      ),
    ],
  );
}

class _PinSetupSheet extends StatefulWidget {
  const _PinSetupSheet({required this.minLength});
  final int minLength;

  @override
  State<_PinSetupSheet> createState() => _PinSetupSheetState();
}

class _PinSetupSheetState extends State<_PinSetupSheet> {
  final _ctl = TextEditingController();
  String? _first;
  String? _error;
  int _errorSignal = 0;

  @override
  void initState() {
    super.initState();
    _ctl.addListener(() {
      if (_error != null && _ctl.text.isNotEmpty) setState(() => _error = null);
    });
  }

  @override
  void dispose() {
    _ctl.dispose();
    super.dispose();
  }

  void _fail(String message) {
    _ctl.clear();
    setState(() {
      _error = message;
      _errorSignal++;
    });
  }

  void _submit(String pin) {
    final first = _first;
    if (first == null) {
      final problem = PinPolicy.check(pin, min: widget.minLength);
      if (problem != null) {
        _fail(pinProblemText(problem, min: widget.minLength));
        return;
      }
      _ctl.clear();
      setState(() => _first = pin);
      return;
    }
    if (pin != first) {
      // Back to step 1: the user may have mistyped either entry.
      setState(() => _first = null);
      _fail(t('pins_do_not_match'));
      return;
    }
    Navigator.pop(context, pin);
  }

  @override
  Widget build(BuildContext context) {
    final confirming = _first != null;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        AnimatedSwitcher(
          duration: const Duration(milliseconds: 220),
          transitionBuilder: (child, a) => FadeTransition(
            opacity: a,
            child: SlideTransition(
              position: Tween(
                begin: const Offset(0.08, 0),
                end: Offset.zero,
              ).animate(a),
              child: child,
            ),
          ),
          child: _PinHeader(
            key: ValueKey(confirming),
            icon: confirming ? Symbols.check_rounded : Symbols.pin_rounded,
            step: t(
              'step_of',
              args: {'current': confirming ? '2' : '1', 'total': '2'},
            ),
            title: confirming ? t('confirm_pin') : t('new_pin'),
            subtitle: t(
              'pin_length',
              args: {
                'min': '${widget.minLength}',
                'max': '${PinPolicy.maxLength}',
              },
            ),
          ),
        ),
        PinPad(
          key: const Key('pin.setup.pad'),
          controller: _ctl,
          error: _error,
          errorSignal: _errorSignal,
          minLength: widget.minLength,
          submitLabel: confirming ? t('confirm') : t('next'),
          onSubmitted: _submit,
        ),
        const SizedBox(height: 12),
        const _PinFooter(),
      ],
    );
  }
}
