// SPDX-License-Identifier: AGPL-3.0-only
// File types for the Files preview: extension sets, a best-guess MIME type from a name, and
// which on-device viewer shows a file. Ported from the Casama client (media_kind.dart and
// file_preview.dart), minus every server-side conversion: Liso renders only on the device.
import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform, kIsWeb;

/// Which viewer shows a file.
enum PreviewKind {
  image,
  svg,
  pdf,
  video,
  audio,
  markdown,
  json,
  notebook,
  csv,
  spreadsheet,
  slides,
  document,
  archive,
  calendar,
  contact,
  email,
  subtitle,
  diff,
  font,
  lottie,
  sqlite,
  html,
  code,
  text,
  other,
}

const imageExts = {'png', 'jpg', 'jpeg', 'gif', 'webp', 'bmp', 'ico', 'wbmp'};

/// HEIC/HEIF decode only where the platform codec has them (Apple platforms).
const heicExts = {'heic', 'heif'};
const videoExts = {'mp4', 'm4v', 'mov', 'webm', '3gp'};
const audioExts = {'mp3', 'm4a', 'aac', 'wav', 'ogg', 'oga', 'opus', 'flac'};
const markdownExts = {'md', 'markdown', 'mdx'};
const jsonExts = {'json', 'jsonl', 'ndjson', 'geojson', 'topojson'};
const csvExts = {'csv', 'tsv'};
const spreadsheetExts = {'xlsx', 'xlsm', 'ods'};
const slidesExts = {'pptx', 'ppsx', 'odp'};
const documentExts = {'docx', 'odt'};
const archiveExts = {
  'zip',
  'jar',
  'apk',
  'tar',
  'tar.gz',
  'tgz',
  'gz',
  'tar.bz2',
  'tbz2',
  'bz2',
  'tar.xz',
  'txz',
  'xz',
};
const calendarExts = {'ics', 'ical'};
const contactExts = {'vcf', 'vcard'};
const emailExts = {'eml'};
const subtitleExts = {'srt', 'vtt'};
const diffExts = {'diff', 'patch'};
const fontExts = {'ttf', 'otf'};
const lottieExts = {'lottie'};
const sqliteExts = {'sqlite', 'sqlite3', 'db', 'db3'};
const htmlExts = {'html', 'htm', 'xhtml'};

/// Source code and plain text shown in the code viewer (highlighted when the language is known).
const codeExts = {
  'txt',
  'text',
  'log',
  'yaml',
  'yml',
  'toml',
  'xml',
  'plist',
  'css',
  'scss',
  'sass',
  'less',
  'js',
  'mjs',
  'cjs',
  'jsx',
  'ts',
  'mts',
  'cts',
  'tsx',
  'dart',
  'py',
  'pyw',
  'rb',
  'go',
  'rs',
  'java',
  'kt',
  'kts',
  'swift',
  'm',
  'mm',
  'c',
  'h',
  'cpp',
  'cc',
  'cxx',
  'hpp',
  'hh',
  'cs',
  'php',
  'sh',
  'bash',
  'zsh',
  'fish',
  'ps1',
  'psm1',
  'bat',
  'cmd',
  'sql',
  'ini',
  'env',
  'conf',
  'cfg',
  'properties',
  'gradle',
  'graphql',
  'gql',
  'proto',
  'dockerfile',
  'makefile',
  'mk',
  'cmake',
  'lua',
  'r',
  'scala',
  'zig',
  'nix',
  'hcl',
  'tf',
  'svelte',
  'vue',
  'tex',
  'latex',
  'bib',
  'rst',
  'adoc',
  'org',
  'mmd',
  'dot',
  'gv',
  'pem',
  'crt',
  'cer',
  'csr',
  'pub',
  'asc',
  'gitignore',
  'gitattributes',
  'editorconfig',
  'lock',
};

/// Names without an extension that are still text.
const _textBasenames = {
  'dockerfile',
  'makefile',
  'readme',
  'license',
  'licence',
  'changelog',
  'authors',
  'notice',
  'copying',
  'gemfile',
  'rakefile',
  'procfile',
  'vagrantfile',
  'brewfile',
  'podfile',
};

/// Normalized lowercase extension (handles `.tar.gz`, `.tar.bz2`, `.tar.xz` and dotfiles).
String fileExtOf(String name) {
  final base = name.split('/').last.toLowerCase();
  for (final compound in const ['tar.gz', 'tar.bz2', 'tar.xz']) {
    if (base.endsWith('.$compound')) return compound;
  }
  final dot = base.lastIndexOf('.');
  if (dot < 0) return _textBasenames.contains(base) ? base : '';
  if (dot == 0) return base.substring(1); // .gitignore, .env
  return base.substring(dot + 1);
}

bool get _applePlatform =>
    !kIsWeb &&
    (defaultTargetPlatform == TargetPlatform.iOS ||
        defaultTargetPlatform == TargetPlatform.macOS);

/// A best guess at a file's MIME type from its name.
String mimeForName(String name) {
  final ext = fileExtOf(name);
  return switch (ext) {
    'png' => 'image/png',
    'jpg' || 'jpeg' => 'image/jpeg',
    'gif' => 'image/gif',
    'webp' => 'image/webp',
    'heic' || 'heif' => 'image/heic',
    'bmp' => 'image/bmp',
    'ico' => 'image/x-icon',
    'svg' => 'image/svg+xml',
    'pdf' => 'application/pdf',
    'md' || 'markdown' || 'mdx' => 'text/markdown',
    'csv' => 'text/csv',
    'tsv' => 'text/tab-separated-values',
    'json' || 'geojson' || 'topojson' => 'application/json',
    'jsonl' || 'ndjson' => 'application/x-ndjson',
    'ipynb' => 'application/x-ipynb+json',
    'html' || 'htm' || 'xhtml' => 'text/html',
    'xml' => 'application/xml',
    'zip' => 'application/zip',
    'tar' => 'application/x-tar',
    'tar.gz' || 'tgz' || 'gz' => 'application/gzip',
    'tar.bz2' || 'tbz2' || 'bz2' => 'application/x-bzip2',
    'tar.xz' || 'txz' || 'xz' => 'application/x-xz',
    '7z' => 'application/x-7z-compressed',
    'rar' => 'application/vnd.rar',
    'mp3' => 'audio/mpeg',
    'm4a' => 'audio/mp4',
    'aac' => 'audio/aac',
    'wav' => 'audio/wav',
    'ogg' || 'oga' => 'audio/ogg',
    'opus' => 'audio/opus',
    'flac' => 'audio/flac',
    'mp4' || 'm4v' => 'video/mp4',
    'mov' => 'video/quicktime',
    'webm' => 'video/webm',
    '3gp' => 'video/3gpp',
    'mkv' => 'video/x-matroska',
    'avi' => 'video/x-msvideo',
    'docx' =>
      'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
    'xlsx' || 'xlsm' =>
      'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
    'pptx' || 'ppsx' => 'application/vnd.openxmlformats-officedocument.presentationml.presentation',
    'odt' => 'application/vnd.oasis.opendocument.text',
    'ods' => 'application/vnd.oasis.opendocument.spreadsheet',
    'odp' => 'application/vnd.oasis.opendocument.presentation',
    'doc' => 'application/msword',
    'xls' => 'application/vnd.ms-excel',
    'ppt' => 'application/vnd.ms-powerpoint',
    'rtf' => 'application/rtf',
    'epub' => 'application/epub+zip',
    'sqlite' || 'sqlite3' || 'db' || 'db3' => 'application/vnd.sqlite3',
    'eml' => 'message/rfc822',
    'ics' || 'ical' => 'text/calendar',
    'vcf' || 'vcard' => 'text/vcard',
    'srt' => 'application/x-subrip',
    'vtt' => 'text/vtt',
    'ttf' => 'font/ttf',
    'otf' => 'font/otf',
    'lottie' => 'application/zip+dotlottie',
    final e when codeExts.contains(e) || diffExts.contains(e) => 'text/plain',
    final e when _textBasenames.contains(e) => 'text/plain',
    _ => 'application/octet-stream',
  };
}

/// Which viewer shows [name]: from its extension first (uploads are often typed
/// `application/octet-stream`), then from [mime].
PreviewKind previewKindOf(String name, [String mime = '']) {
  final ext = fileExtOf(name);
  final m = mime.isEmpty || mime == 'application/octet-stream'
      ? mimeForName(name)
      : mime.toLowerCase();
  if (ext == 'svg' || m == 'image/svg+xml') return PreviewKind.svg;
  if (heicExts.contains(ext)) {
    return _applePlatform ? PreviewKind.image : PreviewKind.other;
  }
  if (imageExts.contains(ext)) return PreviewKind.image;
  if (ext == 'pdf' || m == 'application/pdf') return PreviewKind.pdf;
  if (videoExts.contains(ext)) return PreviewKind.video;
  if (audioExts.contains(ext)) return PreviewKind.audio;
  if (markdownExts.contains(ext)) return PreviewKind.markdown;
  if (ext == 'ipynb') return PreviewKind.notebook;
  if (jsonExts.contains(ext)) return PreviewKind.json;
  if (csvExts.contains(ext)) return PreviewKind.csv;
  if (spreadsheetExts.contains(ext)) return PreviewKind.spreadsheet;
  if (slidesExts.contains(ext)) return PreviewKind.slides;
  if (documentExts.contains(ext)) return PreviewKind.document;
  if (archiveExts.contains(ext)) return PreviewKind.archive;
  if (calendarExts.contains(ext)) return PreviewKind.calendar;
  if (contactExts.contains(ext)) return PreviewKind.contact;
  if (emailExts.contains(ext)) return PreviewKind.email;
  if (subtitleExts.contains(ext)) return PreviewKind.subtitle;
  if (diffExts.contains(ext)) return PreviewKind.diff;
  if (fontExts.contains(ext)) return PreviewKind.font;
  if (lottieExts.contains(ext)) return PreviewKind.lottie;
  if (sqliteExts.contains(ext)) return PreviewKind.sqlite;
  if (htmlExts.contains(ext)) return PreviewKind.html;
  if (codeExts.contains(ext) || _textBasenames.contains(ext)) {
    return PreviewKind.code;
  }
  // Fall back to the stored MIME type for names without a known extension.
  if (m.startsWith('image/') && !m.contains('tiff') && !m.contains('heic')) {
    return PreviewKind.image;
  }
  if (m == 'video/mp4' || m == 'video/quicktime' || m == 'video/webm') {
    return PreviewKind.video;
  }
  if (m.startsWith('audio/')) return PreviewKind.audio;
  if (m == 'text/markdown') return PreviewKind.markdown;
  if (m == 'application/json') return PreviewKind.json;
  if (m == 'text/csv') return PreviewKind.csv;
  if (m == 'text/html') return PreviewKind.html;
  if (m.startsWith('text/')) return PreviewKind.text;
  return PreviewKind.other;
}

const _mb = 1024 * 1024;

/// The largest file each viewer decrypts into memory for a preview. Video and audio are larger
/// because the player streams them from a short-lived temporary file (see preview_media_source).
int previewSizeLimit(PreviewKind kind) => switch (kind) {
  PreviewKind.video => 512 * _mb,
  PreviewKind.audio => 256 * _mb,
  PreviewKind.pdf => 128 * _mb,
  PreviewKind.archive => 128 * _mb,
  PreviewKind.image => 48 * _mb,
  PreviewKind.sqlite => 64 * _mb,
  PreviewKind.spreadsheet ||
  PreviewKind.slides ||
  PreviewKind.document => 48 * _mb,
  PreviewKind.csv => 32 * _mb,
  PreviewKind.svg || PreviewKind.lottie || PreviewKind.font => 16 * _mb,
  PreviewKind.other => 0,
  _ => 24 * _mb,
};
