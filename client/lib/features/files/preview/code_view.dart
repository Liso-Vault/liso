// SPDX-License-Identifier: AGPL-3.0-only
// Code and text viewer: syntax highlighting (re_highlight, run in a background isolate), line
// numbers, wrap toggle, line filter and copy. Ported from Casama's preview_body _CodeView, but
// virtualized per line so megabyte logs scroll smoothly.
import 'package:flutter/foundation.dart' show compute;
import 'package:material_symbols_icons/symbols.dart';
import 'package:material_ui/material_ui.dart';
import 'package:re_highlight/languages/bash.dart';
import 'package:re_highlight/languages/c.dart';
import 'package:re_highlight/languages/cmake.dart';
import 'package:re_highlight/languages/cpp.dart';
import 'package:re_highlight/languages/csharp.dart';
import 'package:re_highlight/languages/css.dart';
import 'package:re_highlight/languages/dart.dart';
import 'package:re_highlight/languages/diff.dart';
import 'package:re_highlight/languages/dockerfile.dart';
import 'package:re_highlight/languages/elixir.dart';
import 'package:re_highlight/languages/go.dart';
import 'package:re_highlight/languages/gradle.dart';
import 'package:re_highlight/languages/graphql.dart';
import 'package:re_highlight/languages/groovy.dart';
import 'package:re_highlight/languages/haskell.dart';
import 'package:re_highlight/languages/ini.dart';
import 'package:re_highlight/languages/java.dart';
import 'package:re_highlight/languages/javascript.dart';
import 'package:re_highlight/languages/json.dart';
import 'package:re_highlight/languages/kotlin.dart';
import 'package:re_highlight/languages/latex.dart';
import 'package:re_highlight/languages/less.dart';
import 'package:re_highlight/languages/lua.dart';
import 'package:re_highlight/languages/makefile.dart';
import 'package:re_highlight/languages/markdown.dart';
import 'package:re_highlight/languages/nix.dart';
import 'package:re_highlight/languages/objectivec.dart';
import 'package:re_highlight/languages/perl.dart';
import 'package:re_highlight/languages/php.dart';
import 'package:re_highlight/languages/powershell.dart';
import 'package:re_highlight/languages/properties.dart';
import 'package:re_highlight/languages/protobuf.dart';
import 'package:re_highlight/languages/python.dart';
import 'package:re_highlight/languages/r.dart';
import 'package:re_highlight/languages/ruby.dart';
import 'package:re_highlight/languages/rust.dart';
import 'package:re_highlight/languages/scala.dart';
import 'package:re_highlight/languages/scss.dart';
import 'package:re_highlight/languages/sql.dart';
import 'package:re_highlight/languages/swift.dart';
import 'package:re_highlight/languages/typescript.dart';
import 'package:re_highlight/languages/xml.dart';
import 'package:re_highlight/languages/yaml.dart';
import 'package:re_highlight/re_highlight.dart';
import 'package:re_highlight/styles/github-dark.dart';
import 'package:re_highlight/styles/github.dart';

import '../../../l10n/l10n.dart';
import 'preview_common.dart';

/// The highlight.js language for a file extension, or null for plain text.
String? languageForExt(String ext) => switch (ext) {
  'json' || 'jsonl' || 'ndjson' || 'geojson' || 'topojson' || 'ipynb' => 'json',
  'yaml' || 'yml' => 'yaml',
  'xml' ||
  'html' ||
  'htm' ||
  'xhtml' ||
  'svg' ||
  'plist' ||
  'vue' ||
  'svelte' => 'xml',
  'css' => 'css',
  'scss' || 'sass' => 'scss',
  'less' => 'less',
  'js' || 'jsx' || 'mjs' || 'cjs' => 'javascript',
  'ts' || 'tsx' || 'mts' || 'cts' => 'typescript',
  'dart' => 'dart',
  'py' || 'pyw' => 'python',
  'rb' || 'gemfile' || 'rakefile' || 'podfile' => 'ruby',
  'go' => 'go',
  'rs' => 'rust',
  'java' => 'java',
  'kt' || 'kts' => 'kotlin',
  'swift' => 'swift',
  'c' || 'h' => 'c',
  'cpp' || 'cc' || 'cxx' || 'hpp' || 'hh' => 'cpp',
  'm' || 'mm' => 'objectivec',
  'cs' => 'csharp',
  'php' => 'php',
  'sh' || 'bash' || 'zsh' || 'fish' => 'bash',
  'ps1' || 'psm1' => 'powershell',
  'sql' => 'sql',
  'ini' || 'toml' || 'conf' || 'cfg' || 'env' || 'editorconfig' => 'ini',
  'properties' => 'properties',
  'diff' || 'patch' => 'diff',
  'dockerfile' => 'dockerfile',
  'makefile' || 'mk' => 'makefile',
  'cmake' => 'cmake',
  'gradle' => 'gradle',
  'groovy' => 'groovy',
  'graphql' || 'gql' => 'graphql',
  'proto' => 'protobuf',
  'lua' => 'lua',
  'r' => 'r',
  'scala' => 'scala',
  'nix' => 'nix',
  'pl' || 'pm' => 'perl',
  'hs' => 'haskell',
  'ex' || 'exs' => 'elixir',
  'tex' || 'latex' => 'latex',
  'md' || 'markdown' || 'mdx' => 'markdown',
  _ => null,
};

/// Highlight colours for light and dark themes.
final Map<String, TextStyle> codeThemeLight = githubTheme;
final Map<String, TextStyle> codeThemeDark = githubDarkTheme;

Highlight? _hl;

Highlight get _highlighter => _hl ??= Highlight()
  ..registerLanguages({
    'json': langJson,
    'yaml': langYaml,
    'xml': langXml,
    'css': langCss,
    'scss': langScss,
    'less': langLess,
    'javascript': langJavascript,
    'typescript': langTypescript,
    'dart': langDart,
    'python': langPython,
    'ruby': langRuby,
    'go': langGo,
    'rust': langRust,
    'java': langJava,
    'kotlin': langKotlin,
    'swift': langSwift,
    'c': langC,
    'cpp': langCpp,
    'objectivec': langObjectivec,
    'csharp': langCsharp,
    'php': langPhp,
    'bash': langBash,
    'powershell': langPowershell,
    'sql': langSql,
    'ini': langIni,
    'properties': langProperties,
    'diff': langDiff,
    'dockerfile': langDockerfile,
    'makefile': langMakefile,
    'cmake': langCmake,
    'gradle': langGradle,
    'groovy': langGroovy,
    'graphql': langGraphql,
    'protobuf': langProtobuf,
    'lua': langLua,
    'r': langR,
    'scala': langScala,
    'nix': langNix,
    'perl': langPerl,
    'haskell': langHaskell,
    'elixir': langElixir,
    'latex': langLatex,
    'markdown': langMarkdown,
  });

/// One line as (text, scope) runs; a null scope is plain text.
typedef CodeLine = List<(String, String?)>;

class _LineRenderer implements HighlightRenderer {
  final lines = <CodeLine>[<(String, String?)>[]];
  final _scopes = <String?>[];

  String? get _scope {
    for (var i = _scopes.length - 1; i >= 0; i--) {
      if (_scopes[i] != null) return _scopes[i];
    }
    return null;
  }

  @override
  void addText(String text) {
    final parts = text.split('\n');
    for (var i = 0; i < parts.length; i++) {
      if (i > 0) lines.add(<(String, String?)>[]);
      if (parts[i].isNotEmpty) lines.last.add((parts[i], _scope));
    }
  }

  @override
  void openNode(DataNode node) => _scopes.add(node.scope);

  @override
  void closeNode(DataNode node) {
    if (_scopes.isNotEmpty) _scopes.removeLast();
  }
}

/// Splits [text] into lines of highlighted runs. Runs in an isolate for large inputs.
List<CodeLine> highlightLines((String, String?) input) {
  final (text, lang) = input;
  if (lang != null && text.length <= kHighlightCap) {
    try {
      final r = _LineRenderer();
      _highlighter.highlight(code: text, language: lang).render(r);
      return r.lines;
    } on Object {
      // fall through to plain lines
    }
  }
  return [
    for (final l in text.split('\n'))
      l.isEmpty ? <(String, String?)>[] : [(l, null)],
  ];
}

class CodeView extends StatefulWidget {
  const CodeView({
    super.key,
    required this.text,
    this.language,
    this.truncated = false,
    this.footer,
  });
  final String text;
  final String? language;
  final bool truncated;
  final Widget? footer;

  @override
  State<CodeView> createState() => _CodeViewState();
}

class _CodeViewState extends State<CodeView> {
  List<CodeLine>? _lines;
  bool _wrap = true;
  bool _search = false;
  String _query = '';

  @override
  void initState() {
    super.initState();
    _run();
  }

  @override
  void didUpdateWidget(covariant CodeView old) {
    super.didUpdateWidget(old);
    if (old.text != widget.text || old.language != widget.language) _run();
  }

  Future<void> _run() async {
    final input = (widget.text, widget.language);
    final lines = widget.text.length < 32 * 1024
        ? highlightLines(input)
        : await compute(highlightLines, input);
    if (mounted) setState(() => _lines = lines);
  }

  TextStyle? _styleFor(Map<String, TextStyle> theme, String? scope) {
    if (scope == null) return null;
    return theme[scope] ?? theme[scope.split('.').first];
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final compact = PreviewScope.compactOf(context);
    final lines = _lines;
    if (lines == null) {
      return const Center(child: CircularProgressIndicator());
    }
    final dark = theme.brightness == Brightness.dark;
    final hlTheme = dark ? githubDarkTheme : githubTheme;
    final base = monoStyle(context, size: compact ? 11.5 : 12.5);
    final q = _query.toLowerCase();
    final visible = <int>[
      for (var i = 0; i < lines.length; i++)
        if (q.isEmpty ||
            lines[i].map((r) => r.$1).join().toLowerCase().contains(q))
          i,
    ];
    final digits = '${lines.length}'.length;
    final gutter = compact ? 0.0 : digits * base.fontSize! * 0.62 + 16;
    var longest = 0;
    if (!_wrap) {
      for (final l in lines) {
        final n = l.fold<int>(0, (s, r) => s + r.$1.length);
        if (n > longest) longest = n;
      }
    }

    Widget line(int i) => Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (!compact)
            SizedBox(
              width: gutter,
              child: Text(
                '${i + 1}',
                textAlign: TextAlign.right,
                style: base.copyWith(
                  color: scheme.onSurfaceVariant.withValues(alpha: 0.6),
                ),
              ),
            ),
          if (!compact) const SizedBox(width: 12),
          Expanded(
            child: Text.rich(
              TextSpan(
                style: base,
                children: [
                  for (final (text, scope) in lines[i])
                    TextSpan(text: text, style: _styleFor(hlTheme, scope)),
                ],
              ),
              softWrap: _wrap,
            ),
          ),
        ],
      ),
    );

    Widget list = ListView.builder(
      key: const Key('preview.code'),
      padding: const EdgeInsets.symmetric(vertical: 8),
      itemCount: visible.length + (widget.footer == null ? 0 : 1),
      itemBuilder: (_, k) => k == visible.length
          ? Padding(padding: const EdgeInsets.all(12), child: widget.footer)
          : line(visible[k]),
    );
    if (!_wrap) {
      list = LayoutBuilder(
        builder: (context, c) {
          final width = (longest * base.fontSize! * 0.62 + gutter + 48).clamp(
            c.maxWidth,
            24000.0,
          );
          return SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: SizedBox(width: width, child: list),
          );
        },
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (!compact)
          PreviewStrip(
            modes: Text(
              [tp('preview_lines', lines.length), ?widget.language].join(' · '),
              style: theme.textTheme.labelSmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
            trailing: [
              StripButton(
                icon: Symbols.search_rounded,
                tooltip: t('preview_filter_lines'),
                active: _search,
                onPressed: () => setState(() {
                  _search = !_search;
                  if (!_search) _query = '';
                }),
              ),
              StripButton(
                icon: Symbols.wrap_text_rounded,
                tooltip: t('preview_word_wrap'),
                active: _wrap,
                onPressed: () => setState(() => _wrap = !_wrap),
              ),
              StripButton(
                icon: Symbols.content_copy_rounded,
                tooltip: t('preview_copy_all'),
                onPressed: () => copyPreviewText(context, widget.text),
              ),
            ],
          ),
        if (_search && !compact)
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
            child: PreviewSearchField(
              autofocus: true,
              hint: t('preview_filter_lines'),
              onChanged: (v) => setState(() => _query = v.trim()),
            ),
          ),
        Expanded(child: SelectionArea(child: list)),
        if (widget.truncated) PreviewNotice(t('preview_text_truncated')),
      ],
    );
  }
}
