// SPDX-License-Identifier: AGPL-3.0-only
// Markdown rendered on the device from the `markdown` package's syntax tree (GitHub flavour).
// Nothing is fetched: remote images show as a placeholder with their alt text, only inline
// `data:` images render, raw HTML stays text, and links open only after a tap and a confirm.
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show compute;
import 'package:flutter/gestures.dart' show TapGestureRecognizer;
import 'package:markdown/markdown.dart' as md;
import 'package:material_symbols_icons/symbols.dart';
import 'package:material_ui/material_ui.dart';

import '../../../l10n/l10n.dart';
import '../../../ui/theme.dart';
import 'code_view.dart';
import 'preview_common.dart';

List<md.Node> parseMarkdown(String text) => md.Document(
  extensionSet: md.ExtensionSet.gitHubFlavored,
  encodeHtml: false,
).parseLines(const LineSplitter().convert(text));

/// Rendered markdown with a Rendered / Source switch.
class MarkdownPreview extends StatefulWidget {
  const MarkdownPreview({
    super.key,
    required this.text,
    this.truncated = false,
  });
  final String text;
  final bool truncated;

  @override
  State<MarkdownPreview> createState() => _MarkdownPreviewState();
}

class _MarkdownPreviewState extends State<MarkdownPreview> {
  bool _source = false;

  @override
  Widget build(BuildContext context) {
    final compact = PreviewScope.compactOf(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (!compact)
          PreviewStrip(
            modes: PreviewModeSwitch(
              left: t('preview_rendered'),
              right: t('preview_source'),
              rightSelected: _source,
              onChanged: (v) => setState(() => _source = v),
            ),
          ),
        Expanded(
          child: _source
              ? CodeView(
                  text: widget.text,
                  language: 'markdown',
                  truncated: widget.truncated,
                )
              : MarkdownBody(text: widget.text, scrollable: true),
        ),
        if (widget.truncated && !_source)
          PreviewNotice(t('preview_text_truncated')),
      ],
    );
  }
}

/// Markdown blocks as widgets. [scrollable] lays them out in a lazy list; otherwise in a
/// column (for markdown cells inside a notebook).
class MarkdownBody extends StatefulWidget {
  const MarkdownBody({
    super.key,
    required this.text,
    this.scrollable = false,
    this.externalLinks = true,
  });
  final String text;
  final bool scrollable;
  final bool externalLinks;

  @override
  State<MarkdownBody> createState() => _MarkdownBodyState();
}

class _MarkdownBodyState extends State<MarkdownBody> {
  List<md.Node>? _nodes;
  final _recognizers = <TapGestureRecognizer>[];

  @override
  void initState() {
    super.initState();
    _parse();
  }

  @override
  void didUpdateWidget(covariant MarkdownBody old) {
    super.didUpdateWidget(old);
    if (old.text != widget.text) _parse();
  }

  Future<void> _parse() async {
    final nodes = widget.text.length < 128 * 1024
        ? parseMarkdown(widget.text)
        : await compute(parseMarkdown, widget.text);
    if (mounted) setState(() => _nodes = nodes);
  }

  @override
  void dispose() {
    for (final r in _recognizers) {
      r.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final nodes = _nodes;
    if (nodes == null) return const Center(child: CircularProgressIndicator());
    for (final r in _recognizers) {
      r.dispose();
    }
    _recognizers.clear();
    final r = _MdRenderer(context, _recognizers, widget.externalLinks);
    final blocks = [for (final n in nodes) r.block(n)];
    final compact = PreviewScope.compactOf(context);
    final pad = compact ? 12.0 : 20.0;
    if (!widget.scrollable) {
      return SelectionArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: blocks,
        ),
      );
    }
    return SelectionArea(
      child: ListView.builder(
        key: const Key('preview.markdown'),
        padding: EdgeInsets.all(pad),
        itemCount: blocks.length,
        itemBuilder: (_, i) => blocks[i],
      ),
    );
  }
}

class _MdRenderer {
  _MdRenderer(this.context, this.recognizers, this.externalLinks)
    : theme = Theme.of(context),
      scheme = Theme.of(context).colorScheme;

  final BuildContext context;
  final List<TapGestureRecognizer> recognizers;
  final bool externalLinks;
  final ThemeData theme;
  final ColorScheme scheme;

  TextStyle get _body => theme.textTheme.bodyMedium!.copyWith(height: 1.5);

  Widget block(md.Node node, {int depth = 0}) {
    if (node is md.Text) {
      return _para([TextSpan(text: node.text)]);
    }
    if (node is! md.Element) return const SizedBox.shrink();
    final tag = node.tag;
    final children = node.children ?? const <md.Node>[];
    switch (tag) {
      case 'h1' || 'h2' || 'h3' || 'h4' || 'h5' || 'h6':
        final style = switch (tag) {
          'h1' => theme.textTheme.headlineSmall,
          'h2' => theme.textTheme.titleLarge,
          'h3' => theme.textTheme.titleMedium,
          _ => theme.textTheme.titleSmall,
        }?.copyWith(fontWeight: FontWeight.w700);
        return Padding(
          padding: const EdgeInsets.only(top: 14, bottom: 6),
          child: Text.rich(
            TextSpan(style: style, children: inlines(children, style!)),
          ),
        );
      case 'p':
        return _para(inlines(children, _body));
      case 'hr':
        return const Divider(height: 24);
      case 'blockquote':
        return Container(
          margin: const EdgeInsets.symmetric(vertical: 6),
          padding: const EdgeInsets.fromLTRB(12, 4, 8, 4),
          decoration: BoxDecoration(
            border: Border(left: BorderSide(color: scheme.primary, width: 3)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [for (final c in children) block(c, depth: depth)],
          ),
        );
      case 'pre':
        final code = children.isNotEmpty && children.first is md.Element
            ? (children.first as md.Element)
            : null;
        final cls = code?.attributes['class'] ?? '';
        final lang = cls.startsWith('language-') ? cls.substring(9) : null;
        final text = (code ?? node).textContent;
        return _CodeBlock(text: text.trimRight(), language: lang);
      case 'ul' || 'ol':
        final ordered = tag == 'ol';
        final start = int.tryParse(node.attributes['start'] ?? '') ?? 1;
        var i = 0;
        return Padding(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (final li in children.whereType<md.Element>())
                _listItem(li, ordered ? '${start + i++}.' : '•', depth),
            ],
          ),
        );
      case 'table':
        return _table(node);
      case 'img':
        return _image(node);
      default:
        return _para(inlines([node], _body));
    }
  }

  Widget _para(List<InlineSpan> spans) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 4),
    child: Text.rich(TextSpan(style: _body, children: spans)),
  );

  Widget _listItem(md.Element li, String marker, int depth) {
    final kids = li.children ?? const <md.Node>[];
    final task =
        kids.isNotEmpty &&
        kids.first is md.Element &&
        (kids.first as md.Element).tag == 'input';
    final checked =
        task && (kids.first as md.Element).attributes['checked'] != null;
    final rest = task ? kids.skip(1).toList() : kids;
    final blockKids = rest.any(
      (n) =>
          n is md.Element &&
          const {'p', 'ul', 'ol', 'pre', 'blockquote', 'table'}.contains(n.tag),
    );
    return Padding(
      padding: EdgeInsets.only(left: depth * 16.0, top: 2, bottom: 2),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 24,
            child: task
                ? Icon(
                    checked
                        ? Symbols.check_box_rounded
                        : Symbols.check_box_outline_blank_rounded,
                    size: 18,
                    color: scheme.primary,
                  )
                : Text(marker, style: _body),
          ),
          Expanded(
            child: blockKids
                ? Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      for (final c in rest) block(c, depth: depth + 1),
                    ],
                  )
                : Text.rich(
                    TextSpan(style: _body, children: inlines(rest, _body)),
                  ),
          ),
        ],
      ),
    );
  }

  Widget _table(md.Element table) {
    final rows = <List<md.Element>>[];
    var headerRows = 0;
    for (final section
        in (table.children ?? const <md.Node>[]).whereType<md.Element>()) {
      for (final tr
          in (section.children ?? const <md.Node>[]).whereType<md.Element>()) {
        rows.add(
          (tr.children ?? const <md.Node>[]).whereType<md.Element>().toList(),
        );
        if (section.tag == 'thead') headerRows++;
      }
    }
    if (rows.isEmpty) return const SizedBox.shrink();
    final cols = rows.map((r) => r.length).reduce((a, b) => a > b ? a : b);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Table(
          defaultColumnWidth: const IntrinsicColumnWidth(),
          border: TableBorder.all(color: scheme.outlineVariant),
          children: [
            for (final (i, cells) in rows.indexed)
              TableRow(
                decoration: i < headerRows
                    ? BoxDecoration(color: softFill(scheme))
                    : null,
                children: [
                  for (var c = 0; c < cols; c++)
                    Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 6,
                      ),
                      child: c < cells.length
                          ? Text.rich(
                              TextSpan(
                                style: i < headerRows
                                    ? _body.copyWith(
                                        fontWeight: FontWeight.w700,
                                      )
                                    : _body,
                                children: inlines(
                                  cells[c].children ?? const [],
                                  _body,
                                ),
                              ),
                            )
                          : const SizedBox.shrink(),
                    ),
                ],
              ),
          ],
        ),
      ),
    );
  }

  Widget _image(md.Element img) {
    final src = img.attributes['src'] ?? '';
    final alt = img.attributes['alt'] ?? '';
    final data = _dataImage(src);
    if (data != null) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Image.memory(
          data,
          fit: BoxFit.contain,
          errorBuilder: (_, _, _) => _imagePlaceholder(alt),
        ),
      );
    }
    return _imagePlaceholder(alt);
  }

  Widget _imagePlaceholder(String alt) => Container(
    key: const Key('preview.markdown.image_blocked'),
    margin: const EdgeInsets.symmetric(vertical: 6),
    padding: const EdgeInsets.all(10),
    decoration: BoxDecoration(
      color: softFill(scheme),
      borderRadius: BorderRadius.circular(10),
    ),
    child: Row(
      children: [
        Icon(
          Symbols.broken_image_rounded,
          size: 18,
          color: scheme.onSurfaceVariant,
        ),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            alt.isEmpty
                ? t('preview_image_not_loaded')
                : '${t('preview_image_not_loaded')}: $alt',
            style: theme.textTheme.bodySmall?.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          ),
        ),
      ],
    ),
  );

  static Uint8List? _dataImage(String src) {
    final m = RegExp(
      r'^data:image/(png|jpe?g|gif|webp|bmp);base64,(.*)$',
      dotAll: true,
    ).firstMatch(src.trim());
    if (m == null) return null;
    try {
      return base64Decode(m.group(2)!.replaceAll(RegExp(r'\s+'), ''));
    } on FormatException {
      return null;
    }
  }

  List<InlineSpan> inlines(List<md.Node> nodes, TextStyle style) => [
    for (final n in nodes) ..._inline(n, style),
  ];

  List<InlineSpan> _inline(md.Node n, TextStyle style) {
    if (n is md.Text) return [TextSpan(text: n.text)];
    if (n is! md.Element) return const [];
    final kids = n.children ?? const <md.Node>[];
    switch (n.tag) {
      case 'strong':
        final s = style.copyWith(fontWeight: FontWeight.w700);
        return [TextSpan(style: s, children: inlines(kids, s))];
      case 'em':
        final s = style.copyWith(fontStyle: FontStyle.italic);
        return [TextSpan(style: s, children: inlines(kids, s))];
      case 'del':
        final s = style.copyWith(decoration: TextDecoration.lineThrough);
        return [TextSpan(style: s, children: inlines(kids, s))];
      case 'code':
        return [
          TextSpan(
            text: n.textContent,
            style: monoStyle(
              context,
              size: (style.fontSize ?? 14) * 0.9,
            ).copyWith(backgroundColor: softFill(scheme)),
          ),
        ];
      case 'br':
        return const [TextSpan(text: '\n')];
      case 'a':
        if (!externalLinks) return inlines(kids, style);
        final href = n.attributes['href'] ?? '';
        final s = style.copyWith(
          color: scheme.primary,
          decoration: TextDecoration.underline,
        );
        final rec = TapGestureRecognizer()
          ..onTap = () => confirmOpenLink(context, href);
        recognizers.add(rec);
        return [
          TextSpan(style: s, recognizer: rec, children: inlines(kids, s)),
        ];
      case 'img':
        return [WidgetSpan(child: _image(n))];
      case 'input':
        return [
          WidgetSpan(
            child: Icon(
              n.attributes['checked'] != null
                  ? Symbols.check_box_rounded
                  : Symbols.check_box_outline_blank_rounded,
              size: 16,
            ),
          ),
        ];
      default:
        return inlines(kids, style);
    }
  }
}

class _CodeBlock extends StatelessWidget {
  const _CodeBlock({required this.text, this.language});
  final String text;
  final String? language;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final lines = highlightLines((
      text,
      language == null ? null : _lang(language!),
    ));
    final dark = theme.brightness == Brightness.dark;
    final hl = dark ? _darkTheme : _lightTheme;
    final base = monoStyle(context, size: 12);
    return Container(
      margin: const EdgeInsets.symmetric(vertical: 6),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: softFill(theme.colorScheme),
        borderRadius: BorderRadius.circular(10),
      ),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Text.rich(
          TextSpan(
            style: base,
            children: [
              for (final (i, l) in lines.indexed) ...[
                if (i > 0) const TextSpan(text: '\n'),
                for (final (s, scope) in l)
                  TextSpan(
                    text: s,
                    style: scope == null
                        ? null
                        : hl[scope] ?? hl[scope.split('.').first],
                  ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  static String? _lang(String l) =>
      languageForExt(l.toLowerCase()) ??
      (const {
            'javascript',
            'typescript',
            'python',
            'json',
            'yaml',
            'bash',
          }.contains(l.toLowerCase())
          ? l.toLowerCase()
          : null);
}

final _lightTheme = codeThemeLight;
final _darkTheme = codeThemeDark;
