// SPDX-License-Identifier: AGPL-3.0-only
// JSON / JSONL / GeoJSON tree, Jupyter notebook and diff viewers, ported from Casama's
// structured_views.dart (no analytics). All parsing is local and capped.
import 'dart:convert';

import 'package:flutter/foundation.dart' show compute;
import 'package:material_symbols_icons/symbols.dart';
import 'package:material_ui/material_ui.dart';

import '../../../l10n/l10n.dart';
import '../../../ui/theme.dart';
import 'code_view.dart';
import 'markdown_view.dart';
import 'preview_common.dart';

/// Children shown per JSON object or array before "N more".
const int kJsonChildCap = 500;

/// JSONL lines parsed for the tree.
const int kJsonlLineCap = 5000;

/// Parses JSON, or JSON Lines when [lines] is set (or plain parsing fails on a multi-line body).
/// Returns (value, ok).
(Object?, bool) parseJsonPreview((String, bool) input) {
  final (text, lines) = input;
  final trimmed = text.trim();
  if (!lines) {
    try {
      return (jsonDecode(trimmed), true);
    } on FormatException {
      if (!trimmed.contains('\n')) return (null, false);
    }
  }
  final out = <Object?>[];
  for (final l in const LineSplitter().convert(trimmed)) {
    if (l.trim().isEmpty) continue;
    if (out.length >= kJsonlLineCap) break;
    try {
      out.add(jsonDecode(l));
    } on FormatException {
      return (null, false);
    }
  }
  return (out, true);
}

class JsonTreeView extends StatefulWidget {
  const JsonTreeView({
    super.key,
    required this.text,
    required this.ext,
    this.truncated = false,
  });
  final String text;
  final String ext;
  final bool truncated;

  @override
  State<JsonTreeView> createState() => _JsonTreeViewState();
}

class _JsonTreeViewState extends State<JsonTreeView> {
  bool _raw = false;
  String _filter = '';
  bool _loading = true;
  bool _ok = false;
  Object? _value;

  @override
  void initState() {
    super.initState();
    _parse();
  }

  Future<void> _parse() async {
    final input = (
      widget.text,
      widget.ext == 'jsonl' || widget.ext == 'ndjson',
    );
    final (value, ok) = widget.text.length < 128 * 1024
        ? parseJsonPreview(input)
        : await compute(parseJsonPreview, input);
    if (!mounted) return;
    setState(() {
      _value = value;
      _ok = ok && !widget.truncated;
      _loading = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) return const Center(child: CircularProgressIndicator());
    final raw = CodeView(
      text: widget.text,
      language: 'json',
      truncated: widget.truncated,
    );
    if (!_ok) return raw;
    final compact = PreviewScope.compactOf(context);
    final geo = _geoSummary(_value);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (!compact)
          PreviewStrip(
            modes: PreviewModeSwitch(
              left: t('preview_tree'),
              right: t('preview_raw'),
              rightSelected: _raw,
              onChanged: (v) => setState(() => _raw = v),
            ),
            trailing: [
              if (!_raw)
                SizedBox(
                  width: 180,
                  child: PreviewSearchField(
                    hint: t('preview_filter_keys'),
                    onChanged: (v) =>
                        setState(() => _filter = v.trim().toLowerCase()),
                  ),
                ),
            ],
          ),
        Expanded(
          child: _raw
              ? raw
              : SingleChildScrollView(
                  key: const Key('preview.json'),
                  padding: const EdgeInsets.all(12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (geo != null) ...[geo, const SizedBox(height: 12)],
                      _JsonNode(
                        label: r'$',
                        value: _value,
                        path: r'$',
                        depth: 0,
                        filter: _filter,
                        expanded: true,
                      ),
                    ],
                  ),
                ),
        ),
      ],
    );
  }

  Widget? _geoSummary(Object? v) {
    if (v is! Map<String, dynamic>) return null;
    final type = v['type'];
    if (type is! String) return null;
    const geoTypes = {
      'FeatureCollection',
      'Feature',
      'Point',
      'MultiPoint',
      'LineString',
      'MultiLineString',
      'Polygon',
      'MultiPolygon',
      'GeometryCollection',
      'Topology',
    };
    if (!geoTypes.contains(type)) return null;
    final features = v['features'];
    final counts = <String, int>{};
    if (features is List) {
      for (final f in features.take(100000)) {
        if (f is Map<String, dynamic>) {
          final g = f['geometry'];
          final gt = g is Map<String, dynamic> && g['type'] is String
              ? g['type'] as String
              : '-';
          counts[gt] = (counts[gt] ?? 0) + 1;
        }
      }
    }
    final theme = Theme.of(context);
    return PreviewCard(
      child: Row(
        children: [
          Icon(Symbols.map_rounded, color: theme.colorScheme.primary),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  type,
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
                if (features is List)
                  Text(
                    [
                      tp('preview_features', features.length),
                      for (final e in counts.entries) '${e.key} ${e.value}',
                    ].join(' · '),
                    style: theme.textTheme.bodySmall,
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _JsonNode extends StatefulWidget {
  const _JsonNode({
    required this.label,
    required this.value,
    required this.path,
    required this.depth,
    required this.filter,
    this.expanded = false,
  });
  final String label;
  final Object? value;
  final String path;
  final int depth;
  final String filter;
  final bool expanded;

  @override
  State<_JsonNode> createState() => _JsonNodeState();
}

class _JsonNodeState extends State<_JsonNode> {
  late bool _open = widget.expanded || widget.depth < 1;
  int _shown = kJsonChildCap;

  static bool _matches(String label, Object? v, String f, [int depth = 0]) {
    if (f.isEmpty || label.toLowerCase().contains(f)) return true;
    if (depth > 16) return true;
    if (v is Map<String, dynamic>) {
      var n = 0;
      for (final e in v.entries) {
        if (++n > 250) break;
        if (_matches(e.key, e.value, f, depth + 1)) return true;
      }
      return false;
    }
    if (v is List) {
      for (var i = 0; i < v.length && i < 250; i++) {
        if (_matches('[$i]', v[i], f, depth + 1)) return true;
      }
      return false;
    }
    return '$v'.toLowerCase().contains(f);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final v = widget.value;
    if (widget.filter.isNotEmpty && !_matches(widget.label, v, widget.filter)) {
      return const SizedBox.shrink();
    }
    final mono = monoStyle(context);
    final indent = widget.depth * 16.0;
    if (v is! Map && v is! List) {
      final (text, color) = switch (v) {
        null => ('null', scheme.onSurfaceVariant),
        final bool b => ('$b', scheme.tertiary),
        final num n => ('$n', scheme.secondary),
        _ => (jsonEncode('$v'), scheme.primary),
      };
      return InkWell(
        borderRadius: BorderRadius.circular(4),
        onTap: () => copyPreviewText(context, v == null ? 'null' : '$v'),
        child: Padding(
          padding: EdgeInsets.fromLTRB(indent + 18, 3, 8, 3),
          child: Text.rich(
            TextSpan(
              style: mono,
              children: [
                TextSpan(
                  text: '${widget.label}: ',
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
                TextSpan(
                  text: text,
                  style: TextStyle(color: color),
                ),
              ],
            ),
          ),
        ),
      );
    }
    final entries = v is Map<String, dynamic>
        ? v.entries.map((e) => (e.key, e.value)).toList()
        : [for (final (i, e) in (v! as List).indexed) ('[$i]', e)];
    final badge = v is Map ? '{${entries.length}}' : '[${entries.length}]';
    final open = _open || widget.filter.isNotEmpty;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        InkWell(
          borderRadius: BorderRadius.circular(4),
          onTap: () => setState(() => _open = !_open),
          child: Padding(
            padding: EdgeInsets.fromLTRB(indent, 4, 8, 4),
            child: Row(
              children: [
                Icon(
                  open
                      ? Symbols.expand_more_rounded
                      : Symbols.chevron_right_rounded,
                  size: 16,
                  color: scheme.onSurfaceVariant,
                ),
                const SizedBox(width: 2),
                Flexible(
                  child: Text(
                    widget.label,
                    overflow: TextOverflow.ellipsis,
                    style: mono.copyWith(fontWeight: FontWeight.w700),
                  ),
                ),
                const SizedBox(width: 6),
                Text(
                  badge,
                  style: mono.copyWith(color: scheme.onSurfaceVariant),
                ),
              ],
            ),
          ),
        ),
        if (open) ...[
          for (final (k, child) in entries.take(_shown))
            _JsonNode(
              label: k,
              value: child,
              path: '${widget.path}.$k',
              depth: widget.depth + 1,
              filter: widget.filter,
            ),
          if (entries.length > _shown)
            Padding(
              padding: EdgeInsets.only(left: indent + 18),
              child: Align(
                alignment: AlignmentDirectional.centerStart,
                child: TextButton(
                  onPressed: () => setState(() => _shown += kJsonChildCap),
                  child: Text(tp('preview_show_more', entries.length - _shown)),
                ),
              ),
            ),
        ],
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// Jupyter notebooks (.ipynb)
// ---------------------------------------------------------------------------

class NotebookView extends StatefulWidget {
  const NotebookView({super.key, required this.text});
  final String text;

  @override
  State<NotebookView> createState() => _NotebookViewState();
}

class _NotebookViewState extends State<NotebookView> {
  bool _raw = false;
  List<Map<String, dynamic>>? _cells;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _parse();
  }

  static List<Map<String, dynamic>>? _parseCells(String text) {
    try {
      final doc = jsonDecode(text);
      if (doc is! Map<String, dynamic>) return null;
      final cells = doc['cells'];
      if (cells is! List) return null;
      return cells.whereType<Map<String, dynamic>>().take(2000).toList();
    } on FormatException {
      return null;
    }
  }

  Future<void> _parse() async {
    final cells = widget.text.length < 128 * 1024
        ? _parseCells(widget.text)
        : await compute(_parseCells, widget.text);
    if (mounted) {
      setState(() {
        _cells = cells;
        _loading = false;
      });
    }
  }

  static String _join(Object? src) =>
      src is List ? src.map((e) => '$e').join() : (src is String ? src : '');

  @override
  Widget build(BuildContext context) {
    if (_loading) return const Center(child: CircularProgressIndicator());
    final raw = CodeView(text: widget.text, language: 'json');
    final cells = _cells;
    if (cells == null) return raw;
    final scheme = Theme.of(context).colorScheme;
    final compact = PreviewScope.compactOf(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (!compact)
          PreviewStrip(
            modes: PreviewModeSwitch(
              left: t('preview_notebook'),
              right: t('preview_raw'),
              rightSelected: _raw,
              onChanged: (v) => setState(() => _raw = v),
            ),
          ),
        Expanded(
          child: _raw
              ? raw
              : ListView.separated(
                  key: const Key('preview.notebook'),
                  padding: const EdgeInsets.all(12),
                  itemCount: cells.length,
                  separatorBuilder: (_, _) => const SizedBox(height: 12),
                  itemBuilder: (context, i) {
                    final cell = cells[i];
                    final type = cell['cell_type'] is String
                        ? cell['cell_type'] as String
                        : 'code';
                    final source = _join(cell['source']);
                    if (type == 'markdown') return MarkdownBody(text: source);
                    if (type == 'raw') {
                      return SelectableText(source, style: monoStyle(context));
                    }
                    final count = cell['execution_count'];
                    final outputs = cell['outputs'] is List
                        ? (cell['outputs'] as List)
                              .whereType<Map<String, dynamic>>()
                              .toList()
                        : const <Map<String, dynamic>>[];
                    return Container(
                      decoration: BoxDecoration(
                        color: softFill(scheme),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Padding(
                            padding: const EdgeInsets.fromLTRB(12, 4, 4, 0),
                            child: Row(
                              children: [
                                Text(
                                  '[${count ?? ' '}]',
                                  style: monoStyle(
                                    context,
                                    size: 11.5,
                                    color: scheme.primary,
                                  ).copyWith(fontWeight: FontWeight.w700),
                                ),
                                const Spacer(),
                                StripButton(
                                  icon: Symbols.content_copy_rounded,
                                  tooltip: t('copy'),
                                  onPressed: () =>
                                      copyPreviewText(context, source),
                                ),
                              ],
                            ),
                          ),
                          Padding(
                            padding: const EdgeInsets.fromLTRB(12, 0, 12, 10),
                            child: SelectableText(
                              source,
                              style: monoStyle(context),
                            ),
                          ),
                          if (outputs.isNotEmpty) ...[
                            Divider(height: 1, color: scheme.outlineVariant),
                            Padding(
                              padding: const EdgeInsets.all(12),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  for (final o in outputs.take(50))
                                    _NotebookOutput(output: o),
                                ],
                              ),
                            ),
                          ],
                        ],
                      ),
                    );
                  },
                ),
        ),
      ],
    );
  }
}

class _NotebookOutput extends StatelessWidget {
  const _NotebookOutput({required this.output});
  final Map<String, dynamic> output;

  static String _join(Object? v) =>
      v is List ? v.map((e) => '$e').join() : '${v ?? ''}';

  String _clip(String s) => s.length > 20000 ? '${s.substring(0, 20000)}…' : s;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final type = output['output_type'];
    if (type == 'stream') {
      return SelectableText(
        _clip(_join(output['text'])),
        style: monoStyle(context, size: 12),
      );
    }
    if (type == 'error') {
      return SelectableText(
        '${output['ename'] ?? ''}: ${output['evalue'] ?? ''}',
        style: monoStyle(context, size: 12, color: scheme.error),
      );
    }
    final data = output['data'];
    if (data is! Map<String, dynamic>) return const SizedBox.shrink();
    for (final mime in const ['image/png', 'image/jpeg', 'image/gif']) {
      if (data[mime] != null) {
        try {
          final b64 = _join(data[mime]).replaceAll(RegExp(r'\s+'), '');
          return Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Image.memory(base64Decode(b64), fit: BoxFit.contain),
          );
        } on FormatException {
          // fall through to text
        }
      }
    }
    if (data['text/markdown'] != null) {
      return MarkdownBody(text: _join(data['text/markdown']));
    }
    if (data['text/plain'] != null) {
      return SelectableText(
        _clip(_join(data['text/plain'])),
        style: monoStyle(context, size: 12),
      );
    }
    return const SizedBox.shrink();
  }
}

// ---------------------------------------------------------------------------
// Unified diffs (.diff / .patch)
// ---------------------------------------------------------------------------

class DiffView extends StatefulWidget {
  const DiffView({super.key, required this.text, this.truncated = false});
  final String text;
  final bool truncated;

  @override
  State<DiffView> createState() => _DiffViewState();
}

class _DiffViewState extends State<DiffView> {
  bool _raw = false;
  late List<String> _lines;
  int _adds = 0;
  int _dels = 0;

  @override
  void initState() {
    super.initState();
    _lines = const LineSplitter().convert(widget.text);
    for (final l in _lines) {
      if (l.startsWith('+') && !l.startsWith('+++')) _adds++;
      if (l.startsWith('-') && !l.startsWith('---')) _dels++;
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final dark = Theme.of(context).brightness == Brightness.dark;
    final add = dark ? const Color(0xFF3FB950) : const Color(0xFF1A7F37);
    final del = dark ? const Color(0xFFF85149) : const Color(0xFFCF222E);
    final compact = PreviewScope.compactOf(context);
    final mono = monoStyle(context, size: compact ? 11.5 : 12.5);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (!compact)
          PreviewStrip(
            modes: PreviewModeSwitch(
              left: t('preview_diff'),
              right: t('preview_raw'),
              rightSelected: _raw,
              onChanged: (v) => setState(() => _raw = v),
            ),
            trailing: [
              Text('+$_adds', style: mono.copyWith(color: add)),
              const SizedBox(width: 8),
              Text('-$_dels', style: mono.copyWith(color: del)),
              StripButton(
                icon: Symbols.content_copy_rounded,
                tooltip: t('preview_copy_all'),
                onPressed: () => copyPreviewText(context, widget.text),
              ),
            ],
          ),
        Expanded(
          child: _raw
              ? CodeView(text: widget.text)
              : SelectionArea(
                  child: ListView.builder(
                    key: const Key('preview.diff'),
                    padding: const EdgeInsets.symmetric(vertical: 8),
                    itemCount: _lines.length,
                    itemBuilder: (_, i) {
                      final l = _lines[i];
                      final isAdd = l.startsWith('+') && !l.startsWith('+++');
                      final isDel = l.startsWith('-') && !l.startsWith('---');
                      final isHunk = l.startsWith('@@');
                      final isHead =
                          l.startsWith('diff ') ||
                          l.startsWith('index ') ||
                          l.startsWith('--- ') ||
                          l.startsWith('+++ ');
                      final fg = isAdd
                          ? add
                          : isDel
                          ? del
                          : isHunk
                          ? scheme.primary
                          : isHead
                          ? scheme.onSurfaceVariant
                          : scheme.onSurface;
                      return Container(
                        color: isAdd || isDel || isHunk
                            ? fg.withValues(alpha: 0.10)
                            : null,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 1,
                        ),
                        child: Text(
                          l,
                          style: mono.copyWith(
                            color: fg,
                            fontWeight: isHead || isHunk
                                ? FontWeight.w700
                                : FontWeight.w400,
                          ),
                        ),
                      );
                    },
                  ),
                ),
        ),
        if (widget.truncated) PreviewNotice(t('preview_text_truncated')),
      ],
    );
  }
}
