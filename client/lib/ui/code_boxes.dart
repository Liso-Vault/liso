// SPDX-License-Identifier: AGPL-3.0-only
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

/// One box of a code or PIN row. Shows [digit] (or a dot when [obscure]), a caret when
/// [active] and empty, and the error color when [invalid]. [optional] draws a fainter, dashed
/// look for a box the user may fill but doesn't have to (PIN digits past the minimum).
class CodeBox extends StatelessWidget {
  const CodeBox({
    super.key,
    required this.digit,
    this.active = false,
    this.invalid = false,
    this.obscure = false,
    this.optional = false,
    this.width = 48,
    this.height = 56,
  });

  final String? digit;
  final bool active;
  final bool invalid;
  final bool obscure;
  final bool optional;
  final double width;
  final double height;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final dark = scheme.brightness == Brightness.dark;
    final reduceMotion = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    final base = dark ? scheme.surfaceContainer : scheme.surfaceContainerLowest;
    final accent = invalid ? scheme.error : scheme.primary;
    final emphasized = active || invalid;
    final fill = emphasized
        ? Color.alphaBlend(accent.withValues(alpha: dark ? 0.22 : 0.14), base)
        : optional
        ? Colors.transparent
        : base;
    final borderColor = emphasized
        ? accent
        : optional
        ? scheme.outlineVariant.withValues(alpha: 0.5)
        : scheme.outlineVariant;
    final ink = invalid ? scheme.error : scheme.onSurface;
    final radius = math.min(14.0, width * 0.3);
    // Scale the glyphs with the box so narrow rows (long PINs in a dialog) still fit.
    final dot = (width * 0.3).clamp(8.0, 14.0);
    final fontSize = (width * 0.54).clamp(16.0, 26.0);

    return AnimatedContainer(
      duration: reduceMotion
          ? Duration.zero
          : const Duration(milliseconds: 160),
      curve: Curves.easeOutCubic,
      width: width,
      height: height,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: fill,
        borderRadius: BorderRadius.circular(radius),
        border: Border.all(color: borderColor, width: emphasized ? 1.5 : 1),
      ),
      child: digit != null
          ? TweenAnimationBuilder<double>(
              key: ValueKey('$digit-${obscure ? 'o' : 'p'}'),
              tween: Tween(begin: reduceMotion ? 1 : 0.86, end: 1),
              duration: const Duration(milliseconds: 140),
              curve: Curves.easeOutBack,
              builder: (_, scale, child) =>
                  Transform.scale(scale: scale, child: child),
              child: obscure
                  ? Container(
                      width: dot,
                      height: dot,
                      decoration: BoxDecoration(
                        color: ink,
                        shape: BoxShape.circle,
                      ),
                    )
                  : Text(
                      digit!,
                      style: TextStyle(
                        fontSize: fontSize,
                        fontWeight: FontWeight.w700,
                        height: 1,
                        fontFeatures: const [FontFeature.tabularFigures()],
                        color: ink,
                      ),
                    ),
            )
          : active
          ? Container(
              width: 2,
              height: height * 0.42,
              decoration: BoxDecoration(
                color: accent,
                borderRadius: BorderRadius.circular(1),
              ),
            )
          : const SizedBox.shrink(),
    );
  }
}

/// Shakes [child] sideways each time [controller] runs: a damped sine that settles.
class CodeShake extends StatelessWidget {
  const CodeShake({super.key, required this.controller, required this.child});
  final Animation<double> controller;
  final Widget child;

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: controller,
    builder: (context, child) {
      final v = controller.value;
      final dx = v == 0 || v == 1
          ? 0.0
          : 8 * (1 - v) * math.sin(v * math.pi * 5);
      return Transform.translate(offset: Offset(dx, 0), child: child);
    },
    child: child,
  );
}

/// A fixed-length numeric code shown as boxes (the device pairing code).
///
/// One real [TextField] covers the boxes, so paste, the SMS/one-time-code suggestion and a
/// hardware keyboard fill them the same way typing does. [fieldKey] goes on that text field.
/// A new [errorSignal] shakes the row. Six-digit codes read as two groups of three.
class CodeBoxesField extends StatefulWidget {
  const CodeBoxesField({
    super.key,
    required this.controller,
    required this.length,
    this.focusNode,
    this.fieldKey,
    this.onChanged,
    this.onSubmitted,
    this.label,
    this.autofocus = false,
    this.enabled = true,
    this.errorSignal = 0,
  });

  final TextEditingController controller;
  final int length;
  final FocusNode? focusNode;
  final Key? fieldKey;
  final ValueChanged<String>? onChanged;
  final ValueChanged<String>? onSubmitted;

  /// Read to assistive tech; the boxes are the visible label.
  final String? label;
  final bool autofocus;
  final bool enabled;
  final int errorSignal;

  @override
  State<CodeBoxesField> createState() => _CodeBoxesFieldState();
}

class _CodeBoxesFieldState extends State<CodeBoxesField>
    with SingleTickerProviderStateMixin {
  static const _cellWidth = 48.0;
  static const _cellHeight = 56.0;
  static const _gap = 8.0;
  static const _split = 28.0;

  FocusNode? _ownFocus;
  FocusNode get _focus => widget.focusNode ?? (_ownFocus ??= FocusNode());
  late final _shake = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 420),
  );

  bool get _grouped => widget.length == 6;

  @override
  void initState() {
    super.initState();
    _focus.addListener(_redraw);
    widget.controller.addListener(_redraw);
  }

  @override
  void didUpdateWidget(CodeBoxesField old) {
    super.didUpdateWidget(old);
    if (old.controller != widget.controller) {
      old.controller.removeListener(_redraw);
      widget.controller.addListener(_redraw);
    }
    if (old.focusNode != widget.focusNode) {
      (old.focusNode ?? _ownFocus)?.removeListener(_redraw);
      _focus.addListener(_redraw);
    }
    if (widget.errorSignal != old.errorSignal) {
      _shake.forward(from: 0);
      HapticFeedback.heavyImpact();
    }
  }

  @override
  void dispose() {
    _focus.removeListener(_redraw);
    widget.controller.removeListener(_redraw);
    _ownFocus?.dispose();
    _shake.dispose();
    super.dispose();
  }

  void _redraw() {
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final text = widget.controller.text;
    final n = widget.length;
    final rowWidth =
        _cellWidth * n +
        _gap * (n - (_grouped ? 2 : 1)) +
        (_grouped ? _split : 0);
    final scheme = Theme.of(context).colorScheme;
    return Center(
      child: FittedBox(
        fit: BoxFit.scaleDown,
        child: CodeShake(
          controller: _shake,
          child: SizedBox(
            width: rowWidth,
            height: _cellHeight,
            child: Stack(
              children: [
                ExcludeSemantics(
                  child: Row(
                    children: [
                      for (var i = 0; i < n; i++) ...[
                        if (_grouped && i == 3)
                          SizedBox(
                            width: _split,
                            child: Center(
                              child: Container(
                                width: 4,
                                height: 4,
                                decoration: BoxDecoration(
                                  color: scheme.onSurfaceVariant.withValues(
                                    alpha: 0.45,
                                  ),
                                  shape: BoxShape.circle,
                                ),
                              ),
                            ),
                          )
                        else if (i > 0)
                          const SizedBox(width: _gap),
                        CodeBox(
                          digit: i < text.length ? text[i] : null,
                          active:
                              widget.enabled &&
                              _focus.hasFocus &&
                              i == text.length,
                        ),
                      ],
                    ],
                  ),
                ),
                Positioned.fill(child: _field()),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _field() => TextSelectionTheme(
    data: const TextSelectionThemeData(
      selectionColor: Colors.transparent,
      cursorColor: Colors.transparent,
    ),
    child: Semantics(
      label: widget.label,
      child: TextField(
        key: widget.fieldKey,
        controller: widget.controller,
        focusNode: _focus,
        autofocus: widget.autofocus,
        enabled: widget.enabled,
        showCursor: false,
        cursorWidth: 0,
        enableSuggestions: false,
        autocorrect: false,
        smartDashesType: SmartDashesType.disabled,
        smartQuotesType: SmartQuotesType.disabled,
        enableIMEPersonalizedLearning: false,
        keyboardType: TextInputType.number,
        textInputAction: TextInputAction.done,
        textAlign: TextAlign.center,
        style: const TextStyle(
          color: Colors.transparent,
          fontSize: 20,
          height: 1,
        ),
        autofillHints: const [AutofillHints.oneTimeCode],
        // Digits only, so a pasted "123 456" or "Code: 123456" still fits.
        inputFormatters: [
          FilteringTextInputFormatter.digitsOnly,
          LengthLimitingTextInputFormatter(widget.length),
        ],
        // No decorator: its fill and outline would paint over the boxes.
        decoration: null,
        onChanged: widget.onChanged,
        onSubmitted: widget.onSubmitted,
        onTapOutside: (_) => _focus.unfocus(),
      ),
    ),
  );
}
