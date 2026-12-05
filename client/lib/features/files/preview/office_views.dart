// SPDX-License-Identifier: AGPL-3.0-only
// Spreadsheet grid (CSV/TSV/XLSX/ODS), document text (DOCX/ODT) and slide outline (PPTX/ODP)
// views over the local parsers in office_parsers.dart.
import 'dart:math' as math;

import 'package:material_symbols_icons/symbols.dart';
import 'package:material_ui/material_ui.dart';

import '../../../l10n/l10n.dart';
import '../../../ui/theme.dart';
import 'office_parsers.dart';
import 'preview_common.dart';
import '../../../ui/edge_fade.dart';

/// Runs [load] once and shows a spinner, then [builder], or [onError] if it throws.
class PreviewLoader<T> extends StatefulWidget {
  const PreviewLoader({
    super.key,
    required this.load,
    required this.builder,
    required this.onError,
  });
  final Future<T> Function() load;
  final Widget Function(BuildContext context, T value) builder;
  final Widget Function(BuildContext context, Object error) onError;

  @override
  State<PreviewLoader<T>> createState() => _PreviewLoaderState<T>();
}

class _PreviewLoaderState<T> extends State<PreviewLoader<T>> {
  late final Future<T> _future = widget.load();

  @override
  Widget build(BuildContext context) => FutureBuilder<T>(
    future: _future,
    builder: (context, snap) {
      if (snap.hasError) return widget.onError(context, snap.error!);
      if (snap.connectionState != ConnectionState.done) {
        return const Center(child: CircularProgressIndicator());
      }
      return widget.builder(context, snap.data as T);
    },
  );
}

// ---------------------------------------------------------------------------
// Spreadsheet grid
// ---------------------------------------------------------------------------

String columnLetters(int index) {
  var n = index;
  var out = '';
  do {
    out = String.fromCharCode(65 + (n % 26)) + out;
    n = (n ~/ 26) - 1;
  } while (n >= 0);
  return out;
}

class SpreadsheetView extends StatefulWidget {
  const SpreadsheetView({
    super.key,
    required this.book,
    this.rowCap = kSheetRowCap,
  });
  final SheetBook book;

  /// Rows kept per sheet by the parser (for the "first N rows" note).
  final int rowCap;

  @override
  State<SpreadsheetView> createState() => _SpreadsheetViewState();
}

class _SpreadsheetViewState extends State<SpreadsheetView> {
  int _sheet = 0;
  int? _sortCol;
  bool _asc = true;
  String _query = '';
  (int, int)? _cell;
  final _hScroll = ScrollController();

  @override
  void dispose() {
    _hScroll.dispose();
    super.dispose();
  }

  static final _numeric = RegExp(r'^[-+$€£¥]?\d[\d,]*(\.\d+)?%?$');

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final compact = PreviewScope.compactOf(context);
    final sheet = widget.book.sheets[_sheet];
    final headerRow = widget.book.headerRow;
    final all = sheet.rows;
    final header = headerRow && all.isNotEmpty ? all.first : const <String>[];
    final data = headerRow && all.isNotEmpty ? all.sublist(1) : all;
    final cols = math.min(
      kSheetColCap,
      [
        header.length,
        for (final r in data.take(2000)) r.length,
      ].fold<int>(0, math.max),
    );

    var rows = [for (var i = 0; i < data.length; i++) (i, data[i])];
    if (_query.isNotEmpty) {
      final q = _query.toLowerCase();
      rows = [
        for (final r in rows)
          if (r.$2.any((c) => c.toLowerCase().contains(q))) r,
      ];
    }
    final sortCol = _sortCol;
    if (sortCol != null) {
      rows.sort((a, b) {
        final va = sortCol < a.$2.length ? a.$2[sortCol] : '';
        final vb = sortCol < b.$2.length ? b.$2[sortCol] : '';
        final na = num.tryParse(va.replaceAll(RegExp(r'[,$%]'), ''));
        final nb = num.tryParse(vb.replaceAll(RegExp(r'[,$%]'), ''));
        final c = na != null && nb != null
            ? na.compareTo(nb)
            : va.toLowerCase().compareTo(vb.toLowerCase());
        return _asc ? c : -c;
      });
    }

    final sample = [header, ...data.take(100)];
    final widths = [
      for (var c = 0; c < cols; c++)
        (sample
                        .map((r) => c < r.length ? r[c].length : 0)
                        .fold<int>(0, math.max) *
                    7.5 +
                24)
            .clamp(64.0, 280.0),
    ];
    final gutter = '${data.length}'.length * 8.0 + 24;
    final total = gutter + widths.fold<double>(0, (a, b) => a + b);
    final body = theme.textTheme.bodySmall!;
    final headStyle = theme.textTheme.labelMedium!.copyWith(
      fontWeight: FontWeight.w700,
    );

    Widget cellBox(
      double w,
      Widget child, {
      Color? color,
      VoidCallback? onTap,
    }) => InkWell(
      onTap: onTap,
      child: Container(
        width: w,
        height: 34,
        alignment: AlignmentDirectional.centerStart,
        padding: const EdgeInsets.symmetric(horizontal: 8),
        decoration: BoxDecoration(
          color: color,
          border: Border(
            right: BorderSide(color: scheme.outlineVariant, width: 0.5),
            bottom: BorderSide(color: scheme.outlineVariant, width: 0.5),
          ),
        ),
        child: child,
      ),
    );

    final head = Row(
      children: [
        cellBox(gutter, const SizedBox.shrink(), color: softFill(scheme)),
        for (var c = 0; c < cols; c++)
          cellBox(
            widths[c],
            Row(
              children: [
                Expanded(
                  child: Text(
                    headerRow && c < header.length && header[c].isNotEmpty
                        ? header[c]
                        : columnLetters(c),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: headStyle,
                  ),
                ),
                if (_sortCol == c)
                  Icon(
                    _asc
                        ? Symbols.arrow_upward_rounded
                        : Symbols.arrow_downward_rounded,
                    size: 14,
                  ),
              ],
            ),
            color: softFill(scheme),
            onTap: () => setState(() {
              if (_sortCol == c) {
                if (_asc) {
                  _asc = false;
                } else {
                  _sortCol = null;
                  _asc = true;
                }
              } else {
                _sortCol = c;
                _asc = true;
              }
            }),
          ),
      ],
    );

    Widget row(int k) {
      final (orig, cells) = rows[k];
      return Row(
        children: [
          cellBox(
            gutter,
            Text(
              '${orig + (headerRow ? 2 : 1)}',
              style: body.copyWith(color: scheme.onSurfaceVariant),
            ),
            color: softFill(scheme),
          ),
          for (var c = 0; c < cols; c++)
            () {
              final v = c < cells.length ? cells[c] : '';
              final selected = _cell == (orig, c);
              return cellBox(
                widths[c],
                Align(
                  alignment: _numeric.hasMatch(v.trim())
                      ? AlignmentDirectional.centerEnd
                      : AlignmentDirectional.centerStart,
                  child: Text(
                    v,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: body,
                  ),
                ),
                color: selected ? scheme.primary.withValues(alpha: 0.14) : null,
                onTap: () => setState(() => _cell = (orig, c)),
              );
            }(),
        ],
      );
    }

    final sel = _cell;
    final selValue =
        sel != null && sel.$1 < data.length && sel.$2 < data[sel.$1].length
        ? data[sel.$1][sel.$2]
        : null;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (!compact)
          PreviewStrip(
            modes: sel == null
                ? Text(
                    tp('preview_rows', data.length),
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  )
                : Row(
                    children: [
                      Text(
                        '${columnLetters(sel.$2)}${sel.$1 + (headerRow ? 2 : 1)}',
                        style: monoStyle(
                          context,
                          size: 12,
                        ).copyWith(fontWeight: FontWeight.w700),
                      ),
                      const SizedBox(width: 10),
                      Flexible(
                        child: SelectableText(
                          selValue ?? '',
                          maxLines: 1,
                          style: body,
                        ),
                      ),
                      if (selValue != null && selValue.isNotEmpty)
                        StripButton(
                          icon: Symbols.content_copy_rounded,
                          tooltip: t('copy'),
                          onPressed: () => copyPreviewText(context, selValue),
                        ),
                    ],
                  ),
            trailing: [
              SizedBox(
                width: 180,
                child: PreviewSearchField(
                  hint: t('search'),
                  onChanged: (v) => setState(() => _query = v.trim()),
                ),
              ),
            ],
          ),
        Expanded(
          child: Scrollbar(
            controller: _hScroll,
            child: SingleChildScrollView(
              key: const Key('preview.sheet'),
              controller: _hScroll,
              scrollDirection: Axis.horizontal,
              child: SizedBox(
                width: total,
                child: Column(
                  children: [
                    head,
                    Expanded(
                      child: ListView.builder(
                        itemExtent: 34,
                        itemCount: rows.length,
                        itemBuilder: (_, k) => row(k),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
        if (sheet.truncated)
          PreviewNotice(tp('preview_first_rows', widget.rowCap)),
        if (widget.book.sheets.length > 1)
          SizedBox(
            height: 48,
            child: EdgeFade(
              child: ListView(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                children: [
                  for (final (i, s) in widget.book.sheets.indexed)
                    Padding(
                      padding: const EdgeInsets.only(right: 6),
                      child: ChoiceChip(
                        label: Text(s.name),
                        selected: i == _sheet,
                        onSelected: (_) => setState(() {
                          _sheet = i;
                          _sortCol = null;
                          _cell = null;
                        }),
                      ),
                    ),
                ],
              ),
            ),
          ),
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// Documents
// ---------------------------------------------------------------------------

class DocumentTextView extends StatelessWidget {
  const DocumentTextView({super.key, required this.doc});
  final DocContent doc;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final compact = PreviewScope.compactOf(context);
    final body = theme.textTheme.bodyMedium!.copyWith(height: 1.55);
    final blocks = doc.blocks;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (!compact) PreviewNotice(t('preview_text_only')),
        Expanded(
          child: SelectionArea(
            child: ListView.builder(
              key: const Key('preview.document'),
              padding: EdgeInsets.symmetric(
                horizontal: compact ? 12 : 24,
                vertical: compact ? 8 : 16,
              ),
              itemCount: blocks.length,
              itemBuilder: (_, i) {
                final b = blocks[i];
                final rows = b.rows;
                if (rows != null) {
                  final cols = rows.fold<int>(
                    0,
                    (m, r) => math.max(m, r.length),
                  );
                  if (cols == 0) return const SizedBox.shrink();
                  return Padding(
                    padding: const EdgeInsets.symmetric(vertical: 8),
                    child: SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: Table(
                        defaultColumnWidth: const IntrinsicColumnWidth(),
                        border: TableBorder.all(color: scheme.outlineVariant),
                        children: [
                          for (final r in rows)
                            TableRow(
                              children: [
                                for (var c = 0; c < cols; c++)
                                  Padding(
                                    padding: const EdgeInsets.all(6),
                                    child: ConstrainedBox(
                                      constraints: const BoxConstraints(
                                        maxWidth: 320,
                                      ),
                                      child: Text(
                                        c < r.length ? r[c] : '',
                                        style: theme.textTheme.bodySmall,
                                      ),
                                    ),
                                  ),
                              ],
                            ),
                        ],
                      ),
                    ),
                  );
                }
                if (b.heading > 0) {
                  final style = switch (b.heading) {
                    1 => theme.textTheme.headlineSmall,
                    2 => theme.textTheme.titleLarge,
                    3 => theme.textTheme.titleMedium,
                    _ => theme.textTheme.titleSmall,
                  }?.copyWith(fontWeight: FontWeight.w700);
                  return Padding(
                    padding: const EdgeInsets.only(top: 14, bottom: 4),
                    child: Text(b.text, style: style),
                  );
                }
                if (b.listLevel >= 0) {
                  return Padding(
                    padding: EdgeInsets.only(left: 16.0 * b.listLevel, top: 2),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        SizedBox(width: 20, child: Text('•', style: body)),
                        Expanded(child: Text(b.text, style: body)),
                      ],
                    ),
                  );
                }
                return Padding(
                  padding: const EdgeInsets.symmetric(vertical: 3),
                  child: Text(b.text, style: body),
                );
              },
            ),
          ),
        ),
        if (doc.truncated) PreviewNotice(t('preview_text_truncated')),
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// Slides
// ---------------------------------------------------------------------------

class SlidesOutlineView extends StatelessWidget {
  const SlidesOutlineView({super.key, required this.deck});
  final SlideDeck deck;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final compact = PreviewScope.compactOf(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (!compact) PreviewNotice(t('preview_text_only')),
        Expanded(
          child: SelectionArea(
            child: ListView.separated(
              key: const Key('preview.slides'),
              padding: EdgeInsets.all(compact ? 10 : 16),
              itemCount: deck.slides.length,
              separatorBuilder: (_, _) => const SizedBox(height: 12),
              itemBuilder: (_, i) {
                final s = deck.slides[i];
                return PreviewCard(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        tp('preview_slide_n', i + 1),
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: scheme.primary,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      if (s.title.isNotEmpty) ...[
                        const SizedBox(height: 4),
                        Text(
                          s.title,
                          style: theme.textTheme.titleMedium?.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ],
                      const SizedBox(height: 6),
                      for (final p in s.paragraphs)
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 2),
                          child: Text(p, style: theme.textTheme.bodyMedium),
                        ),
                      if (s.notes.isNotEmpty) ...[
                        const Divider(height: 18),
                        Text(
                          t('preview_speaker_notes'),
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                        for (final n in s.notes)
                          Text(
                            n,
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: scheme.onSurfaceVariant,
                            ),
                          ),
                      ],
                    ],
                  ),
                );
              },
            ),
          ),
        ),
        if (deck.truncated)
          PreviewNotice(tp('preview_first_slides', kSlideCap)),
      ],
    );
  }
}
