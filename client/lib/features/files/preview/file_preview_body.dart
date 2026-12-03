// SPDX-License-Identifier: AGPL-3.0-only
// The one dispatcher for Files previews: decrypted bytes + name + MIME type in, the right
// on-device viewer out. Ported from Casama's PreviewBody (preview_body.dart) with every
// server path removed: Office→PDF, HEIC/RAW/PSD transcoding, exotic video/audio, HTML and
// diagram rendering and analytics are gone. What cannot be rendered locally gets the
// "No preview" card with the file's details and Save.
import 'dart:convert';
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';

import '../../../core/file_types.dart';
import '../../../l10n/l10n.dart';
import 'archive_view.dart';
import 'code_view.dart';
import 'email_parser.dart';
import 'markdown_view.dart';
import 'media_views.dart';
import 'office_parsers.dart';
import 'office_views.dart';
import 'preview_common.dart';
import 'rich_views.dart';
import 'sqlite_view.dart';
import 'structured_views.dart';

export 'preview_common.dart' show PreviewScope;

class FilePreviewBody extends StatelessWidget {
  const FilePreviewBody({
    super.key,
    required this.bytes,
    required this.name,
    this.mime = '',
    this.compact = false,
    this.onSave,
    this.onOpenNested,
  });

  final Uint8List bytes;
  final String name;
  final String mime;

  /// The narrow side panel: fewer toolbars.
  final bool compact;
  final VoidCallback? onSave;
  final void Function(String name, Uint8List bytes)? onOpenNested;

  @override
  Widget build(BuildContext context) => PreviewScope(
    compact: compact,
    onSave: onSave,
    onOpenNested: onOpenNested,
    child: Builder(builder: _dispatch),
  );

  Widget _none(BuildContext context, [String? message]) => NoPreviewCard(
    name: name,
    size: bytes.length,
    mime: mime,
    message: message,
  );

  Widget _failed(BuildContext context) => _none(context, t('preview_failed'));

  static bool _looksLikeLottie(String text) {
    if (!text.contains('"layers"') || !text.contains('"fr"')) return false;
    try {
      final m = jsonDecode(text);
      return m is Map<String, dynamic> &&
          m['v'] is String &&
          m['fr'] is num &&
          m['layers'] is List;
    } on FormatException {
      return false;
    }
  }

  Widget _dispatch(BuildContext context) {
    final kind = previewKindOf(name, mime);
    final ext = fileExtOf(name);
    if (kind != PreviewKind.other && bytes.length > previewSizeLimit(kind)) {
      return _none(context, t('preview_too_large'));
    }
    switch (kind) {
      case PreviewKind.image:
        return ZoomableImage(bytes: bytes, onError: _failed);
      case PreviewKind.svg:
        return SvgPreview(bytes: bytes, onError: _failed);
      case PreviewKind.pdf:
        if (!mediaPluginsAvailable) return _none(context);
        return PdfPreview(bytes: bytes, onError: _failed);
      case PreviewKind.video || PreviewKind.audio:
        if (!mediaPluginsAvailable || !inlinePlayerSupported) {
          return _none(context, t('preview_player_unavailable'));
        }
        return MediaPlayerView(
          bytes: bytes,
          name: name,
          mime: mime.isEmpty || mime == 'application/octet-stream'
              ? mimeForName(name)
              : mime,
          video: kind == PreviewKind.video,
          onError: _failed,
        );
      case PreviewKind.archive:
        return ArchiveView(bytes: bytes, name: name);
      case PreviewKind.csv:
        final text = decodePreviewText(bytes, cap: previewSizeLimit(kind));
        return PreviewLoader<SheetBook>(
          load: () => parseOffThread(parseCsvBook, (
            text.text,
            ext,
          ), size: text.text.length),
          onError: (c, _) => _failed(c),
          builder: (_, book) => SpreadsheetView(book: book),
        );
      case PreviewKind.spreadsheet:
        return PreviewLoader<SheetBook>(
          load: () => parseOffThread(
            ext == 'ods' ? parseOds : parseXlsx,
            bytes,
            size: bytes.length,
            inlineBelow: 32 * 1024,
          ),
          onError: (c, _) => _failed(c),
          builder: (_, book) => SpreadsheetView(book: book),
        );
      case PreviewKind.document:
        return PreviewLoader<DocContent>(
          load: () => parseOffThread(
            ext == 'odt' ? parseOdt : parseDocx,
            bytes,
            size: bytes.length,
            inlineBelow: 32 * 1024,
          ),
          onError: (c, _) => _failed(c),
          builder: (_, doc) => DocumentTextView(doc: doc),
        );
      case PreviewKind.slides:
        return PreviewLoader<SlideDeck>(
          load: () => parseOffThread(
            ext == 'odp' ? parseOdp : parsePptx,
            bytes,
            size: bytes.length,
            inlineBelow: 32 * 1024,
          ),
          onError: (c, _) => _failed(c),
          builder: (_, deck) => SlidesOutlineView(deck: deck),
        );
      case PreviewKind.email:
        return PreviewLoader<ParsedEmail>(
          load: () => parseOffThread(parseEmail, bytes, size: bytes.length),
          onError: (c, _) => _failed(c),
          builder: (_, email) => EmailView(email: email),
        );
      case PreviewKind.sqlite:
        return SqliteView(bytes: bytes, onError: _failed);
      case PreviewKind.font:
        return FontSpecimenView(bytes: bytes);
      case PreviewKind.lottie:
        return LottieView(bytes: bytes, onError: _failed);
      case PreviewKind.other:
        if (bytes.isEmpty || !looksLikeText(bytes)) return _none(context);
        final text = decodePreviewText(bytes);
        return CodeView(text: text.text, truncated: text.truncated);
      case PreviewKind.markdown ||
          PreviewKind.json ||
          PreviewKind.notebook ||
          PreviewKind.calendar ||
          PreviewKind.contact ||
          PreviewKind.subtitle ||
          PreviewKind.diff ||
          PreviewKind.html ||
          PreviewKind.code ||
          PreviewKind.text:
        return _text(context, kind, ext);
    }
  }

  Widget _text(BuildContext context, PreviewKind kind, String ext) {
    final decoded = decodePreviewText(bytes);
    final text = decoded.text;
    final truncated = decoded.truncated;
    return switch (kind) {
      PreviewKind.markdown => MarkdownPreview(text: text, truncated: truncated),
      PreviewKind.json
          when ext == 'json' && !truncated && _looksLikeLottie(text) =>
        LottieView(bytes: bytes, onError: _failed),
      PreviewKind.json => JsonTreeView(
        text: text,
        ext: ext,
        truncated: truncated,
      ),
      PreviewKind.notebook =>
        truncated
            ? CodeView(text: text, language: 'json', truncated: true)
            : NotebookView(text: text),
      PreviewKind.calendar => CalendarView(text: text),
      PreviewKind.contact => ContactView(text: text),
      PreviewKind.subtitle => SubtitleView(text: text),
      PreviewKind.diff => DiffView(text: text, truncated: truncated),
      PreviewKind.html => HtmlSourceView(text: text, truncated: truncated),
      _ => CodeView(
        text: text,
        language: languageForExt(ext),
        truncated: truncated,
      ),
    };
  }
}

/// Web pages are never rendered (rendering could load remote resources or run scripts): they
/// show as highlighted source, or as their visible text.
class HtmlSourceView extends StatefulWidget {
  const HtmlSourceView({super.key, required this.text, this.truncated = false});
  final String text;
  final bool truncated;

  @override
  State<HtmlSourceView> createState() => _HtmlSourceViewState();
}

class _HtmlSourceViewState extends State<HtmlSourceView> {
  bool _asText = false;

  @override
  Widget build(BuildContext context) {
    final compact = PreviewScope.compactOf(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (!compact) ...[
          PreviewStrip(
            modes: PreviewModeSwitch(
              left: t('preview_source'),
              right: t('preview_text'),
              rightSelected: _asText,
              onChanged: (v) => setState(() => _asText = v),
            ),
          ),
          PreviewNotice(t('preview_html_not_rendered')),
        ],
        Expanded(
          child: _asText
              ? CodeView(
                  key: const ValueKey('html-text'),
                  text: htmlToText(widget.text),
                  truncated: widget.truncated,
                )
              : CodeView(
                  key: const ValueKey('html-source'),
                  text: widget.text,
                  language: 'xml',
                  truncated: widget.truncated,
                ),
        ),
      ],
    );
  }
}
