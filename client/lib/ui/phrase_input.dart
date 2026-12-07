// SPDX-License-Identifier: AGPL-3.0-only
import 'dart:async';

import 'package:flutter/services.dart';
import 'package:liso_crypto/liso_crypto.dart' as cr;
import 'package:liso_sdk/liso_sdk.dart';
import 'package:material_ui/material_ui.dart';
import 'package:material_symbols_icons/symbols.dart';

import '../l10n/l10n.dart';
import 'adaptive_sheet.dart';
import 'theme.dart';

final Set<String> _bip39WordSet = cr.bip39EnglishWordlist.toSet();

/// Extracts lowercase words from pasted or typed recovery-phrase text.
/// Handles spaces, newlines, commas, and optional numbering prefixes like `1. abandon` or `1) abandon`.
List<String> parsePhraseWords(String raw) {
  final tokens = raw
      .trim()
      .toLowerCase()
      .split(RegExp(r'[\s,;]+'))
      .where((w) => w.isNotEmpty)
      .toList();
  final out = <String>[];
  for (final token in tokens) {
    // Strip standalone index tokens like "1.", "12)", "3:" when copying a numbered list.
    if (RegExp(r'^\d+[.):-]?$').hasMatch(token)) continue;
    // Strip attached index prefix like "1.abandon" or "12)ability".
    final cleaned = token.replaceFirst(RegExp(r'^\d+[.):-]'), '');
    if (cleaned.isNotEmpty) out.add(cleaned);
  }
  return out;
}

/// Column count for [PhraseInputGrid]: wider than the read-only grid on narrow screens so
/// each editable word box stays comfortable to type into on phones.
int phraseInputColumns(double width) => width >= 520
    ? 4
    : width >= 340
    ? 3
    : 2;

/// Numbered recovery-phrase input grid matching the visual language of `PhraseGrid`.
///
/// Supports 12- and 24-word phrases, full-phrase paste into any box (including numbered lists),
/// Space/Next word advancement, Backspace-to-previous on empty boxes, per-word BIP-39 typo
/// highlighting, and live BIP-39 prefix suggestions.
class PhraseInputGrid extends StatefulWidget {
  const PhraseInputGrid({
    super.key,
    required this.controller,
    this.fieldKey,
    this.keyPrefix = 'phrase_input',
    this.initialWordCount = 24,
    this.autofocus = false,
    this.errorText,
    this.label,
    this.onChanged,
    this.onSubmitted,
  }) : assert(initialWordCount == 12 || initialWordCount == 24);

  /// Synced with the grid's words (space-separated). Calling `controller.clear()` or setting
  /// `controller.text` externally updates the grid.
  final TextEditingController controller;

  /// Optional key placed on the first word's [TextField] so tests and callers can target it
  /// directly (for example `Key('restore.phrase')`).
  final Key? fieldKey;

  /// Prefix for per-cell keys (`$keyPrefix.word.$i`) and toolbar controls.
  final String keyPrefix;

  /// Initial grid size (24 for Liso v2, 12 for Liso v1). Automatically switches when a 12- or
  /// 24-word phrase is pasted or passed via [controller].
  final int initialWordCount;

  final bool autofocus;
  final String? errorText;
  final String? label;
  final ValueChanged<String>? onChanged;
  final VoidCallback? onSubmitted;

  @override
  State<PhraseInputGrid> createState() => _PhraseInputGridState();
}

class _PhraseInputGridState extends State<PhraseInputGrid> {
  static const int _maxWords = 24;

  late int _wordCount;
  late final List<TextEditingController> _cells;
  late final List<FocusNode> _nodes;
  int? _focusedIndex;
  bool _syncingExternal = false;
  bool _syncingCells = false;

  @override
  void initState() {
    super.initState();
    _wordCount = widget.initialWordCount;
    _cells = List.generate(_maxWords, (_) => TextEditingController());
    _nodes = List.generate(_maxWords, _makeFocusNode);
    widget.controller.addListener(_onExternalControllerChanged);
    _applyExternalText(widget.controller.text, notify: false);
    if (widget.autofocus) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _nodes[0].requestFocus();
      });
    }
  }

  FocusNode _makeFocusNode(int index) {
    final node = FocusNode(
      onKeyEvent: (node, event) {
        if (event is KeyDownEvent &&
            event.logicalKey == LogicalKeyboardKey.backspace &&
            _cells[index].text.isEmpty &&
            index > 0) {
          _focusCell(index - 1, selectEnd: true);
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      },
    );
    node.addListener(() {
      if (!mounted) return;
      if (node.hasFocus) {
        if (_focusedIndex != index) setState(() => _focusedIndex = index);
      } else if (_focusedIndex == index) {
        setState(() => _focusedIndex = null);
      }
    });
    return node;
  }

  @override
  void didUpdateWidget(covariant PhraseInputGrid oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_onExternalControllerChanged);
      widget.controller.addListener(_onExternalControllerChanged);
      _applyExternalText(widget.controller.text, notify: false);
    }
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onExternalControllerChanged);
    for (final c in _cells) {
      c.dispose();
    }
    for (final n in _nodes) {
      n.dispose();
    }
    super.dispose();
  }

  void _onExternalControllerChanged() {
    if (_syncingExternal) return;
    _applyExternalText(widget.controller.text, notify: false);
  }

  void _applyExternalText(String raw, {required bool notify}) {
    final words = parsePhraseWords(raw);
    _syncingCells = true;
    try {
      if (words.length > 12) {
        _wordCount = 24;
      } else if (words.length == 12) {
        _wordCount = 12;
      }
      for (var i = 0; i < _maxWords; i++) {
        final w = i < words.length ? words[i] : '';
        if (_cells[i].text != w) {
          _cells[i].value = TextEditingValue(
            text: w,
            selection: TextSelection.collapsed(offset: w.length),
          );
        }
      }
    } finally {
      _syncingCells = false;
    }
    if (mounted) setState(() {});
    if (notify) _syncToExternal();
  }

  String _joinedPhrase() {
    final active = <String>[];
    for (var i = 0; i < _wordCount; i++) {
      final w = _cells[i].text.trim().toLowerCase();
      if (w.isNotEmpty) active.add(w);
    }
    return active.join(' ');
  }

  void _syncToExternal() {
    final joined = _joinedPhrase();
    _syncingExternal = true;
    try {
      if (widget.controller.text != joined) {
        widget.controller.value = TextEditingValue(
          text: joined,
          selection: TextSelection.collapsed(offset: joined.length),
        );
      }
    } finally {
      _syncingExternal = false;
    }
    widget.onChanged?.call(joined);
  }

  void _focusCell(int index, {bool selectEnd = false}) {
    if (index < 0 || index >= _wordCount) return;
    _nodes[index].requestFocus();
    if (selectEnd) {
      final len = _cells[index].text.length;
      _cells[index].selection = TextSelection.collapsed(offset: len);
    }
  }

  void _onCellChanged(int index, String value) {
    if (_syncingCells) return;

    // Multi-word paste or trailing space advances across boxes.
    final hasSeparator = RegExp(r'[\s,;]').hasMatch(value);
    if (hasSeparator) {
      final words = parsePhraseWords(value);
      final endsWithSpace =
          value.isNotEmpty && RegExp(r'[\s,;]$').hasMatch(value);

      if (words.isEmpty) {
        _setCell(index, '');
        _syncToExternal();
        setState(() {});
        return;
      }

      if (words.length == 1 && endsWithSpace) {
        _setCell(index, words.first);
        _syncToExternal();
        setState(() {});
        if (index + 1 < _wordCount) {
          _focusCell(index + 1);
        } else {
          _nodes[index].unfocus();
        }
        return;
      }

      // Multiple words pasted (or entered at once, e.g. from clipboard or tests).
      _fillFromWords(words, startIndex: words.length >= 4 ? 0 : index);
      return;
    }

    final lower = value.toLowerCase();
    if (lower != value) {
      final sel = _cells[index].selection;
      _setCell(index, lower, selection: sel);
    }
    _syncToExternal();
    setState(() {});
  }

  void _setCell(int index, String text, {TextSelection? selection}) {
    _syncingCells = true;
    try {
      _cells[index].value = TextEditingValue(
        text: text,
        selection: selection ?? TextSelection.collapsed(offset: text.length),
      );
    } finally {
      _syncingCells = false;
    }
  }

  void _fillFromWords(List<String> words, {required int startIndex}) {
    _syncingCells = true;
    try {
      if (startIndex == 0) {
        if (words.length > 12) {
          _wordCount = 24;
        } else if (words.length == 12) {
          _wordCount = 12;
        }
        for (var i = 0; i < _maxWords; i++) {
          final w = i < words.length ? words[i] : '';
          _cells[i].value = TextEditingValue(
            text: w,
            selection: TextSelection.collapsed(offset: w.length),
          );
        }
      } else {
        if (startIndex + words.length > 12) {
          _wordCount = 24;
        }
        for (var k = 0; k < words.length && startIndex + k < _maxWords; k++) {
          final w = words[k];
          _cells[startIndex + k].value = TextEditingValue(
            text: w,
            selection: TextSelection.collapsed(offset: w.length),
          );
        }
      }
    } finally {
      _syncingCells = false;
    }
    _syncToExternal();
    setState(() {});

    final nextEmpty = _firstEmptyIndex(from: startIndex);
    if (nextEmpty != null) {
      _focusCell(nextEmpty);
    } else {
      FocusScope.of(context).unfocus();
    }
  }

  int? _firstEmptyIndex({int from = 0}) {
    for (var i = from; i < _wordCount; i++) {
      if (_cells[i].text.trim().isEmpty) return i;
    }
    for (var i = 0; i < from && i < _wordCount; i++) {
      if (_cells[i].text.trim().isEmpty) return i;
    }
    return null;
  }

  void _setWordCount(int count) {
    if (_wordCount == count) return;
    setState(() {
      _wordCount = count;
      if (_focusedIndex != null && _focusedIndex! >= count) {
        _nodes[_focusedIndex!].unfocus();
        _focusedIndex = null;
      }
    });
    _syncToExternal();
  }

  Future<void> _pasteFromClipboard() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final raw = data?.text ?? '';
    if (!mounted || raw.trim().isEmpty) return;
    final words = parsePhraseWords(raw);
    if (words.isEmpty) return;
    _fillFromWords(words, startIndex: 0);
  }

  void _clearAll() {
    _syncingCells = true;
    try {
      for (var i = 0; i < _maxWords; i++) {
        _cells[i].clear();
      }
    } finally {
      _syncingCells = false;
    }
    _syncToExternal();
    setState(() {});
    _focusCell(0);
  }

  void _pickSuggestion(String word) {
    final idx = _focusedIndex;
    if (idx == null) return;
    _setCell(idx, word);
    _syncToExternal();
    setState(() {});
    if (idx + 1 < _wordCount) {
      _focusCell(idx + 1);
    } else {
      _nodes[idx].unfocus();
    }
  }

  List<String> _suggestionsForActive() {
    final idx = _focusedIndex;
    if (idx == null || idx >= _wordCount) return const [];
    final prefix = _cells[idx].text.trim().toLowerCase();
    if (prefix.isEmpty) return const [];
    final matches = <String>[];
    for (final w in cr.bip39EnglishWordlist) {
      if (w.startsWith(prefix)) {
        matches.add(w);
        if (matches.length == 5) break;
      }
    }
    // Hide the strip once the user has typed the only exact match.
    if (matches.length == 1 && matches.first == prefix) return const [];
    return matches;
  }

  bool _hasAnyPrefixMatch(String prefix) {
    for (final w in cr.bip39EnglishWordlist) {
      if (w.startsWith(prefix)) return true;
    }
    return false;
  }

  int get _filledCount {
    var n = 0;
    for (var i = 0; i < _wordCount; i++) {
      if (_cells[i].text.trim().isNotEmpty) n++;
    }
    return n;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final sc = theme.colorScheme;
    final filled = _filledCount;
    final phrase = _joinedPhrase();
    final complete = filled == _wordCount;
    final checksumValid = complete && Liso.validateRecoveryPhrase(phrase);
    final suggestions = _suggestionsForActive();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (widget.label != null) ...[
          Text(
            widget.label!,
            style: theme.textTheme.labelLarge?.copyWith(
              color: sc.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 8),
        ],
        _Toolbar(
          keyPrefix: widget.keyPrefix,
          wordCount: _wordCount,
          filled: filled,
          checksumValid: checksumValid,
          onSelectCount: _setWordCount,
          onPaste: _pasteFromClipboard,
          onClear: filled > 0 ? _clearAll : null,
        ),
        AnimatedSize(
          duration: const Duration(milliseconds: 140),
          curve: Curves.easeOutCubic,
          alignment: Alignment.topCenter,
          child: suggestions.isEmpty
              ? const SizedBox.shrink()
              : Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      children: [
                        for (var i = 0; i < suggestions.length; i++) ...[
                          if (i > 0) const SizedBox(width: 6),
                          Focus(
                            canRequestFocus: false,
                            descendantsAreFocusable: false,
                            child: ActionChip(
                              key: Key(
                                '${widget.keyPrefix}.suggest.${suggestions[i]}',
                              ),
                              visualDensity: VisualDensity.compact,
                              materialTapTargetSize:
                                  MaterialTapTargetSize.shrinkWrap,
                              label: Text(
                                suggestions[i],
                                style: const TextStyle(
                                  fontFamily: 'monospace',
                                  fontSize: 13,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              onPressed: () => _pickSuggestion(suggestions[i]),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
        ),
        const SizedBox(height: 10),
        LayoutBuilder(
          builder: (context, c) {
            final cols = phraseInputColumns(c.maxWidth);
            final compact = c.maxWidth / cols < 130;
            final gap = compact ? 6.0 : 8.0;
            final w = ((c.maxWidth - (cols - 1) * gap) / cols).floorToDouble();

            return Wrap(
              spacing: gap,
              runSpacing: gap,
              children: [
                for (var i = 0; i < _wordCount; i++)
                  _buildCell(
                    context,
                    index: i,
                    width: w,
                    compact: compact,
                    sc: sc,
                    theme: theme,
                  ),
              ],
            );
          },
        ),
        if (widget.errorText != null) ...[
          const SizedBox(height: 8),
          Text(
            widget.errorText!,
            style: theme.textTheme.bodySmall?.copyWith(color: sc.error),
          ),
        ],
      ],
    );
  }

  Widget _buildCell(
    BuildContext context, {
    required int index,
    required double width,
    required bool compact,
    required ColorScheme sc,
    required ThemeData theme,
  }) {
    final text = _cells[index].text.trim().toLowerCase();
    final focused = _focusedIndex == index;
    final isValidWord = text.isNotEmpty && _bip39WordSet.contains(text);
    final isBadWord =
        text.isNotEmpty &&
        !isValidWord &&
        (!focused || !_hasAnyPrefixMatch(text));
    final showError = isBadWord || widget.errorText != null;

    final baseFill = softFill(sc).withValues(alpha: softFill(sc).a * 1.6);
    final fillColor = showError
        ? sc.errorContainer.withValues(alpha: 0.25)
        : focused
        ? sc.primary.withValues(alpha: 0.08)
        : baseFill;
    final borderColor = showError
        ? sc.error
        : focused
        ? sc.primary
        : isValidWord
        ? sc.primary.withValues(alpha: 0.35)
        : Colors.transparent;
    final indexColor = showError
        ? sc.error
        : focused || isValidWord
        ? sc.primary
        : sc.onSurfaceVariant;

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => _focusCell(index),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 140),
        width: width,
        padding: EdgeInsets.symmetric(
          horizontal: compact ? 8 : 10,
          vertical: compact ? 8 : 10,
        ),
        decoration: BoxDecoration(
          color: fillColor,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
            color: borderColor,
            width: focused || showError ? 1.5 : 1,
          ),
        ),
        child: Row(
          children: [
            SizedBox(
              width: compact ? 20 : 22,
              child: Text(
                '${index + 1}',
                style: theme.textTheme.labelMedium?.copyWith(
                  color: indexColor,
                  fontWeight: focused ? FontWeight.w700 : FontWeight.w500,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ),
            Expanded(
              child: TextField(
                key: index == 0 && widget.fieldKey != null
                    ? widget.fieldKey
                    : Key('${widget.keyPrefix}.word.$index'),
                controller: _cells[index],
                focusNode: _nodes[index],
                autocorrect: false,
                enableSuggestions: false,
                enableIMEPersonalizedLearning: false,
                autofillHints: null,
                textCapitalization: TextCapitalization.none,
                keyboardType: TextInputType.visiblePassword,
                textInputAction: index + 1 < _wordCount
                    ? TextInputAction.next
                    : TextInputAction.done,
                style: TextStyle(
                  fontFamily: 'monospace',
                  fontSize: compact ? 14 : 15,
                  fontWeight: FontWeight.w600,
                  color: showError ? sc.error : sc.onSurface,
                ),
                decoration: const InputDecoration(
                  isDense: true,
                  isCollapsed: true,
                  border: InputBorder.none,
                  enabledBorder: InputBorder.none,
                  focusedBorder: InputBorder.none,
                  errorBorder: InputBorder.none,
                  focusedErrorBorder: InputBorder.none,
                  filled: false,
                  contentPadding: EdgeInsets.zero,
                ),
                onChanged: (v) => _onCellChanged(index, v),
                onSubmitted: (_) {
                  if (index + 1 < _wordCount) {
                    _focusCell(index + 1);
                  } else {
                    widget.onSubmitted?.call();
                  }
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _Toolbar extends StatelessWidget {
  const _Toolbar({
    required this.keyPrefix,
    required this.wordCount,
    required this.filled,
    required this.checksumValid,
    required this.onSelectCount,
    required this.onPaste,
    required this.onClear,
  });

  final String keyPrefix;
  final int wordCount;
  final int filled;
  final bool checksumValid;
  final ValueChanged<int> onSelectCount;
  final VoidCallback onPaste;
  final VoidCallback? onClear;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final sc = theme.colorScheme;

    return Wrap(
      spacing: 8,
      runSpacing: 8,
      crossAxisAlignment: WrapCrossAlignment.center,
      alignment: WrapAlignment.spaceBetween,
      children: [
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              padding: const EdgeInsets.all(3),
              decoration: BoxDecoration(
                color: softFill(sc).withValues(alpha: softFill(sc).a * 1.6),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (final count in const [12, 24])
                    _CountChip(
                      key: Key('$keyPrefix.count.$count'),
                      label: '$count',
                      selected: wordCount == count,
                      onTap: () => onSelectCount(count),
                    ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              decoration: BoxDecoration(
                color: checksumValid
                    ? sc.primary.withValues(alpha: 0.14)
                    : softFill(sc),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (checksumValid) ...[
                    Icon(
                      Symbols.check_circle_rounded,
                      size: 14,
                      color: sc.primary,
                    ),
                    const SizedBox(width: 4),
                  ],
                  Text(
                    '$filled / $wordCount',
                    style: theme.textTheme.labelMedium?.copyWith(
                      color: checksumValid ? sc.primary : sc.onSurfaceVariant,
                      fontWeight: FontWeight.w600,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextButton.icon(
              key: Key('$keyPrefix.paste'),
              onPressed: onPaste,
              style: TextButton.styleFrom(
                visualDensity: VisualDensity.compact,
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              ),
              icon: const Icon(Symbols.content_paste_rounded, size: 16),
              label: Text(t('paste')),
            ),
            if (onClear != null)
              IconButton(
                key: Key('$keyPrefix.clear'),
                tooltip: t('clear'),
                visualDensity: VisualDensity.compact,
                icon: const Icon(Symbols.close_rounded, size: 18),
                onPressed: onClear,
              ),
          ],
        ),
      ],
    );
  }
}

class _CountChip extends StatelessWidget {
  const _CountChip({
    super.key,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final sc = theme.colorScheme;
    return Material(
      color: selected ? sc.surface : Colors.transparent,
      borderRadius: BorderRadius.circular(7),
      child: InkWell(
        borderRadius: BorderRadius.circular(7),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
          child: Text(
            label,
            style: theme.textTheme.labelMedium?.copyWith(
              fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
              color: selected ? sc.onSurface : sc.onSurfaceVariant,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ),
      ),
    );
  }
}

/// Modal dialog for entering a 12- or 24-word recovery phrase with [PhraseInputGrid].
Future<String?> phraseInputDialog(
  BuildContext context, {
  required String title,
  String? helperText,
  String initial = '',
  String? confirmLabel,
  int initialWordCount = 12,
  Key? fieldKey,
  String keyPrefix = 'phrase_dialog',
}) => showResponsiveDialog<String>(
  context,
  builder: (_, isSheet) => _PhraseInputDialog(
    isSheet: isSheet,
    title: title,
    helperText: helperText,
    initial: initial,
    confirmLabel: confirmLabel,
    initialWordCount: initialWordCount,
    fieldKey: fieldKey,
    keyPrefix: keyPrefix,
  ),
);

/// Owns its controller so it is disposed only after the dialog/sheet closing animation completes.
class _PhraseInputDialog extends StatefulWidget {
  const _PhraseInputDialog({
    required this.isSheet,
    required this.title,
    required this.helperText,
    required this.initial,
    required this.confirmLabel,
    required this.initialWordCount,
    required this.fieldKey,
    required this.keyPrefix,
  });

  final bool isSheet;
  final String title;
  final String? helperText;
  final String initial;
  final String? confirmLabel;
  final int initialWordCount;
  final Key? fieldKey;
  final String keyPrefix;

  @override
  State<_PhraseInputDialog> createState() => _PhraseInputDialogState();
}

class _PhraseInputDialogState extends State<_PhraseInputDialog> {
  late final TextEditingController _ctl = TextEditingController(
    text: widget.initial,
  );

  @override
  void dispose() {
    _ctl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AdaptiveDialogSurface(
    isSheet: widget.isSheet,
    dialogWidth: 480,
    title: Text(widget.title),
    content: SingleChildScrollView(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (widget.helperText != null) ...[
            Text(
              widget.helperText!,
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 12),
          ],
          PhraseInputGrid(
            controller: _ctl,
            fieldKey: widget.fieldKey,
            keyPrefix: widget.keyPrefix,
            initialWordCount: widget.initialWordCount,
            autofocus: true,
            onSubmitted: () => Navigator.pop(context, _ctl.text),
          ),
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: Text(t('cancel')),
      ),
      FilledButton(
        onPressed: () => Navigator.pop(context, _ctl.text),
        child: Text(widget.confirmLabel ?? t('confirm')),
      ),
    ],
  );
}
