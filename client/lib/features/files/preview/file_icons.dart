// SPDX-License-Identifier: AGPL-3.0-only
import 'package:material_symbols_icons/symbols.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/file_types.dart';

const _keyExts = {
  'key',
  'pem',
  'p12',
  'pfx',
  'gpg',
  'asc',
  'pub',
  'crt',
  'cer',
  'csr',
  'kdbx',
};
const _shellExts = {'sh', 'bash', 'zsh', 'fish', 'ps1', 'psm1', 'bat', 'cmd'};
const _plainTextExts = {'txt', 'text', 'log', 'rst', 'adoc', 'org', 'tex'};

/// The icon for a file in lists, grids and preview cards.
IconData fileIconFor(String mime, String name) {
  final ext = fileExtOf(name);
  if (_keyExts.contains(ext)) return Symbols.key_rounded;
  if (ext == 'geojson' || ext == 'topojson' || ext == 'gpx' || ext == 'kml') {
    return Symbols.map_rounded;
  }
  if (_shellExts.contains(ext)) return Symbols.terminal_rounded;
  if ({'doc', 'rtf', 'pages', 'epub'}.contains(ext)) {
    return Symbols.description_rounded;
  }
  if ({'xls', 'numbers'}.contains(ext)) return Symbols.table_chart_rounded;
  if ({'ppt', 'key'}.contains(ext)) return Symbols.slideshow_rounded;
  if ({'7z', 'rar'}.contains(ext)) return Symbols.folder_zip_rounded;
  if ({
    'tiff',
    'tif',
    'psd',
    'raw',
    'cr2',
    'nef',
    'dng',
    'avif',
  }.contains(ext)) {
    return Symbols.image_rounded;
  }
  if ({'mkv', 'avi', 'wmv', 'flv'}.contains(ext)) return Symbols.movie_rounded;
  if ({'wma', 'aiff', 'amr', 'mid', 'midi'}.contains(ext)) {
    return Symbols.music_note_rounded;
  }
  return switch (previewKindOf(name, mime)) {
    PreviewKind.image || PreviewKind.svg => Symbols.image_rounded,
    PreviewKind.pdf => Symbols.picture_as_pdf_rounded,
    PreviewKind.video => Symbols.movie_rounded,
    PreviewKind.audio => Symbols.music_note_rounded,
    PreviewKind.markdown => Symbols.article_rounded,
    PreviewKind.json => Symbols.data_object_rounded,
    PreviewKind.notebook => Symbols.menu_book_rounded,
    PreviewKind.csv || PreviewKind.spreadsheet => Symbols.table_chart_rounded,
    PreviewKind.slides => Symbols.slideshow_rounded,
    PreviewKind.document => Symbols.description_rounded,
    PreviewKind.archive => Symbols.folder_zip_rounded,
    PreviewKind.calendar => Symbols.calendar_month_rounded,
    PreviewKind.contact => Symbols.contact_page_rounded,
    PreviewKind.email => Symbols.mail_rounded,
    PreviewKind.subtitle => Symbols.subtitles_rounded,
    PreviewKind.diff => Symbols.difference_rounded,
    PreviewKind.font => Symbols.font_download_rounded,
    PreviewKind.lottie => Symbols.animation_rounded,
    PreviewKind.sqlite => Symbols.database_rounded,
    PreviewKind.html || PreviewKind.code =>
      _plainTextExts.contains(ext)
          ? Symbols.text_snippet_rounded
          : Symbols.code_rounded,
    PreviewKind.text => Symbols.text_snippet_rounded,
    PreviewKind.other => Symbols.draft_rounded,
  };
}
