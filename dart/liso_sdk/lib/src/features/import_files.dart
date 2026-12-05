// SPDX-License-Identifier: Apache-2.0
import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:liso_packs/liso_packs.dart';

/// Why an exported file could not be imported.
enum ImportFileError {
  /// The file is empty.
  empty,

  /// No importer recognises the file.
  notDetected,

  /// The importer that was picked (and its siblings from the same source) cannot read it.
  wrongFile,

  /// A zip with no export inside that an importer reads.
  zipWithoutExport,

  /// An encrypted export (password-protected Bitwarden JSON, PGP-encrypted Proton Pass).
  encrypted,

  /// A KeePass `.kdbx` database (export it to XML or CSV first).
  keepassDatabase,

  /// The export inside a zip is larger than [maxImportEntryBytes].
  tooLarge,
}

/// An exported file no importer can read. [message] is plain English for the CLI; apps show
/// their own localized text for [error].
class ImportFileException implements Exception {
  const ImportFileException(this.error, {this.importerTitle, this.source});

  final ImportFileError error;

  /// The importer that was picked, for [ImportFileError.wrongFile].
  final String? importerTitle;

  /// What the file looks like, when known (`bitwarden` or `pgp` for
  /// [ImportFileError.encrypted]).
  final String? source;

  String get message => switch (error) {
    ImportFileError.empty => 'the file is empty',
    ImportFileError.notDetected => 'the file format was not recognized',
    ImportFileError.wrongFile =>
      'this file is not a ${importerTitle ?? 'matching'} export',
    ImportFileError.zipWithoutExport => 'the zip holds no export Liso can read (1Password .1pux, Proton Pass or Dashlane)',
    ImportFileError.encrypted =>
      source == 'bitwarden'
          ? 'password-protected Bitwarden exports cannot be read: export again as unencrypted JSON'
          : 'encrypted exports cannot be read: export again without encryption',
    ImportFileError.keepassDatabase =>
      'KeePass .kdbx databases cannot be read: export to XML or CSV first',
    ImportFileError.tooLarge => 'the export inside the zip is too large',
  };

  @override
  String toString() => 'ImportFileException: $message';
}

/// One export to run through one importer. A Dashlane zip gives several.
class ImportPart {
  const ImportPart({required this.importerId, required this.text, this.entry});

  final String importerId;
  final String text;

  /// The zip entry the text came from, if any.
  final String? entry;
}

/// Largest zip entry read (uncompressed). Guards against zip bombs.
const int maxImportEntryBytes = 256 * 1024 * 1024;

/// Finds the export(s) in [bytes] and the importer for each. See `ImportService.open`.
List<ImportPart> openImportFile(
  PackRegistry packs,
  Uint8List bytes, {
  String? importerId,
}) {
  if (bytes.isEmpty) throw const ImportFileException(ImportFileError.empty);
  if (isKdbx(bytes)) {
    throw const ImportFileException(ImportFileError.keepassDatabase);
  }
  final chosen = importerId == null
      ? null
      : packs.importer(importerId) ??
            (throw ArgumentError('no importer $importerId'));
  final title = chosen?['title'] as String?;
  if (isZip(bytes)) {
    final Archive archive;
    try {
      archive = ZipDecoder().decodeBytes(bytes);
    } on Object {
      throw const ImportFileException(ImportFileError.zipWithoutExport);
    }
    final files = [
      for (final f in archive.files)
        if (f.isFile && !f.name.startsWith('__MACOSX/')) f,
    ];
    final parts = <ImportPart>[];
    for (final imp in packs.importers) {
      final c = imp['container'] as Map<String, Object?>?;
      if (c == null || c['type'] != 'zip') continue;
      if (chosen != null && imp['source'] != chosen['source']) continue;
      final file = _findEntry(files, c['entry']! as String);
      if (file == null) continue;
      final text = _entryText(file);
      if (imp['detect'] != null && ImporterEngine.detect([imp], text) == null) {
        continue;
      }
      parts.add(
        ImportPart(
          importerId: imp['id']! as String,
          text: text,
          entry: file.name,
        ),
      );
    }
    if (parts.isNotEmpty) return parts;
    final lower = [for (final f in files) f.name.toLowerCase()];
    if (lower.any((n) => n.endsWith('.pgp') || n.endsWith('.gpg'))) {
      throw const ImportFileException(ImportFileError.encrypted, source: 'pgp');
    }
    // A zip around a single export (someone zipped their CSV): read that file.
    if (files.length == 1) {
      return _openText(packs, _entryText(files.single), chosen, title);
    }
    throw chosen == null
        ? const ImportFileException(ImportFileError.zipWithoutExport)
        : ImportFileException(ImportFileError.wrongFile, importerTitle: title);
  }
  return _openText(packs, decodeImportText(bytes), chosen, title);
}

List<ImportPart> _openText(
  PackRegistry packs,
  String text,
  Map<String, Object?>? chosen,
  String? title,
) {
  if (text.trim().isEmpty) {
    throw const ImportFileException(ImportFileError.empty);
  }
  final head = text.trimLeft();
  if (head.startsWith('-----BEGIN PGP MESSAGE-----')) {
    throw const ImportFileException(ImportFileError.encrypted, source: 'pgp');
  }
  // Bitwarden writes `encrypted` first in both encrypted variants (password-protected and
  // account-restricted); the unencrypted export says `"encrypted": false`.
  if (head.startsWith('{') &&
      RegExp(r'"encrypted"\s*:\s*true')
          .hasMatch(head.substring(0, head.length.clamp(0, 512)))) {
    throw const ImportFileException(
      ImportFileError.encrypted,
      source: 'bitwarden',
    );
  }
  if (chosen == null) {
    final detected = packs.detectImporter(text);
    if (detected == null) {
      throw const ImportFileException(ImportFileError.notDetected);
    }
    return [ImportPart(importerId: detected['id']! as String, text: text)];
  }
  // An importer without detect rules (some community packs) reads whatever it is given.
  if (chosen['detect'] == null) {
    return [ImportPart(importerId: chosen['id']! as String, text: text)];
  }
  final siblings = [
    for (final i in packs.importers)
      if (i['source'] == chosen['source']) i,
  ];
  final best = ImporterEngine.detect(siblings, text);
  if (best == null) {
    throw ImportFileException(ImportFileError.wrongFile, importerTitle: title);
  }
  return [ImportPart(importerId: best['id']! as String, text: text)];
}

/// The entry named [entry]: an exact path, or the same file name in any folder (Proton Pass
/// puts `data.json` under `Proton Pass/`). The shortest path wins.
ArchiveFile? _findEntry(List<ArchiveFile> files, String entry) {
  ArchiveFile? best;
  for (final f in files) {
    if (f.name == entry) return f;
    if (f.name.split('/').last == entry &&
        (best == null || f.name.length < best.name.length)) {
      best = f;
    }
  }
  return best;
}

String _entryText(ArchiveFile f) {
  if (f.size > maxImportEntryBytes) {
    throw const ImportFileException(ImportFileError.tooLarge);
  }
  return decodeImportText(f.content);
}

/// Text from file bytes: UTF-8 (with or without a BOM) or UTF-16 with a BOM, as some Windows
/// exports are.
String decodeImportText(List<int> b) {
  if (b.length >= 2 && b[0] == 0xFF && b[1] == 0xFE) {
    return _utf16(b.sublist(2), littleEndian: true);
  }
  if (b.length >= 2 && b[0] == 0xFE && b[1] == 0xFF) {
    return _utf16(b.sublist(2), littleEndian: false);
  }
  final s = utf8.decode(b, allowMalformed: true);
  return s.startsWith('﻿') ? s.substring(1) : s;
}

String _utf16(List<int> b, {required bool littleEndian}) {
  final units = <int>[
    for (var i = 0; i + 1 < b.length; i += 2)
      littleEndian ? b[i] | (b[i + 1] << 8) : (b[i] << 8) | b[i + 1],
  ];
  return String.fromCharCodes(units);
}

bool isZip(List<int> b) =>
    b.length >= 4 &&
    b[0] == 0x50 &&
    b[1] == 0x4B &&
    b[2] == 0x03 &&
    b[3] == 0x04;

/// KeePass 2 `.kdbx` signature.
bool isKdbx(List<int> b) =>
    b.length >= 4 &&
    b[0] == 0x03 &&
    b[1] == 0xD9 &&
    b[2] == 0xA2 &&
    b[3] == 0x9A;

/// Fits an imported item to template [t]: URL fields keep their first line and every URL comes
/// back for the item's URL list; choices are matched to the template's values (unmatched ones
/// become custom fields); dates become `YYYY-MM-DD`.
(ImportedItem, List<String>) normalizeImported(ImportedItem ii, Template t) {
  final fields = <String, String>{};
  final custom = [...ii.customFields];
  final primary = <String>[];
  final extra = <String>[];
  for (final e in ii.fields.entries) {
    final f = t.field(e.key);
    var v = e.value;
    switch (f?.type) {
      case 'url':
        final lines = [
          for (final l in v.split(RegExp(r'\r?\n')))
            if (l.trim().isNotEmpty) l.trim(),
        ];
        if (lines.isEmpty) continue;
        if (primary.isEmpty) {
          primary.addAll(lines);
        } else {
          extra.addAll(lines.skip(1));
        }
        v = lines.first;
      case 'choices':
        final c = matchChoice(f!.choices, v);
        if (c == null) {
          if (v.trim().isNotEmpty) {
            custom.add(ImportedCustomField(f.label ?? e.key, v.trim()));
          }
          continue;
        }
        v = c;
      case 'date':
        v = normalizeImportDate(v) ?? v;
    }
    fields[e.key] = v;
  }
  final urls = <String>[];
  for (final u in [...primary, ...extra]) {
    if (!urls.contains(u)) urls.add(u);
  }
  return (
    ImportedItem(
      templateId: ii.templateId,
      title: ii.title,
      fields: fields,
      folder: ii.folder,
      tags: ii.tags,
      favorite: ii.favorite,
      createdAt: ii.createdAt,
      updatedAt: ii.updatedAt,
      customFields: custom,
    ),
    urls,
  );
}

const Map<String, String> _choiceAliases = {
  'mc': 'mastercard',
  'americanexpress': 'amex',
};

/// The choice value matching [v] by value or label, ignoring case and punctuation, or the
/// longest choice value [v] starts with (`wpa2p` → `wpa2`). Null when none fits.
String? matchChoice(List<TemplateChoice> choices, String v) {
  String compact(String s) =>
      s.toLowerCase().replaceAll(RegExp('[^a-z0-9]'), '');
  final n = compact(v);
  if (n.isEmpty) return null;
  for (final c in choices) {
    if (compact(c.value) == n || compact(c.label) == n) return c.value;
  }
  final alias = _choiceAliases[n];
  if (alias != null && choices.any((c) => c.value == alias)) return alias;
  String? best;
  for (final c in choices) {
    final cv = compact(c.value);
    if (cv.length >= 3 &&
        n.startsWith(cv) &&
        (best == null || cv.length > compact(best).length)) {
      best = c.value;
    }
  }
  return best;
}

/// `YYYY-MM-DD` from an ISO date or time, or epoch seconds or milliseconds. Null when [v] is
/// none of those.
String? normalizeImportDate(String v) {
  final s = v.trim();
  DateTime? d;
  if (RegExp(r'^-?\d+$').hasMatch(s)) {
    final n = int.parse(s);
    d = DateTime.fromMillisecondsSinceEpoch(
      s.length >= 12 ? n : n * 1000,
      isUtc: true,
    );
  } else if (RegExp(r'^\d{4}-\d{2}-\d{2}').hasMatch(s)) {
    final p = DateTime.tryParse(s);
    d = p == null ? null : (s.length > 10 ? p.toUtc() : p);
  }
  if (d == null) return null;
  String two(int x) => x.toString().padLeft(2, '0');
  return '${d.year.toString().padLeft(4, '0')}-${two(d.month)}-${two(d.day)}';
}
