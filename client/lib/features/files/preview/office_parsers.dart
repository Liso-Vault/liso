// SPDX-License-Identifier: AGPL-3.0-only
// Local, capped parsers for office files: spreadsheets (CSV/TSV, XLSX, ODS), documents (DOCX,
// ODT) and slides (PPTX, ODP). Casama converted Office files on its server; Liso never sends
// a file anywhere, so these read the ZIP + XML parts on the device instead. They return plain
// data so they can run in a background isolate, and stop at the row/paragraph caps below.
// XML is parsed with package:xml's default entity mapping (no DTDs, no external entities).
import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:xml/xml_events.dart';

/// Rows kept per sheet, and columns per row.
const int kSheetRowCap = 5000;
const int kSheetColCap = 200;

/// Largest single ZIP part (decompressed) the parsers read.
const int kOfficePartCap = 64 * 1024 * 1024;

/// Parts and paragraphs kept for documents and slides.
const int kDocBlockCap = 20000;
const int kSlideCap = 500;

class SheetData {
  const SheetData(
    this.name,
    this.rows, {
    this.totalRows,
    this.truncated = false,
  });
  final String name;
  final List<List<String>> rows;
  final int? totalRows;
  final bool truncated;
}

class SheetBook {
  const SheetBook(this.sheets, {this.headerRow = false});
  final List<SheetData> sheets;

  /// CSV/TSV: the first row is a header. Workbooks show column letters instead.
  final bool headerRow;
}

class OfficeParseException implements Exception {
  const OfficeParseException(this.reason);
  final String reason;
  @override
  String toString() => 'OfficeParseException($reason)';
}

// ---------------------------------------------------------------------------
// CSV / TSV
// ---------------------------------------------------------------------------

/// Splits CSV text into rows of cells: quoted cells may hold separators, newlines and doubled
/// quotes. Ported from Casama's parseCsv.
List<List<String>> parseCsv(
  String text, {
  String separator = ',',
  int maxRows = 1 << 30,
}) {
  final rows = <List<String>>[];
  var row = <String>[];
  final cell = StringBuffer();
  var quoted = false;
  for (var i = 0; i < text.length && rows.length < maxRows; i++) {
    final ch = text[i];
    if (quoted) {
      if (ch == '"') {
        if (i + 1 < text.length && text[i + 1] == '"') {
          cell.write('"');
          i++;
        } else {
          quoted = false;
        }
      } else {
        cell.write(ch);
      }
    } else if (ch == '"' && cell.isEmpty) {
      quoted = true;
    } else if (ch == separator) {
      if (row.length < kSheetColCap) row.add(cell.toString());
      cell.clear();
    } else if (ch == '\n' || ch == '\r') {
      if (ch == '\r' && i + 1 < text.length && text[i + 1] == '\n') i++;
      if (row.length < kSheetColCap) row.add(cell.toString());
      cell.clear();
      if (!(row.length == 1 && row.first.isEmpty)) rows.add(row);
      row = <String>[];
    } else {
      cell.write(ch);
    }
  }
  if ((cell.isNotEmpty || row.isNotEmpty) && rows.length < maxRows) {
    row.add(cell.toString());
    rows.add(row);
  }
  return rows;
}

/// Comma, semicolon or tab, whichever the first line uses most.
String sniffSeparator(String text, String ext) {
  if (ext == 'tsv') return '\t';
  final nl = text.indexOf('\n');
  final first = nl < 0 ? text : text.substring(0, nl);
  var best = ',';
  var bestCount = ','.allMatches(first).length;
  for (final s in const [';', '\t', '|']) {
    final n = s.allMatches(first).length;
    if (n > bestCount) {
      best = s;
      bestCount = n;
    }
  }
  return best;
}

SheetBook parseCsvBook((String, String) input) {
  final (text, ext) = input;
  final sep = sniffSeparator(text, ext);
  final rows = parseCsv(text, separator: sep, maxRows: kSheetRowCap + 2);
  final truncated = rows.length > kSheetRowCap + 1;
  return SheetBook([
    SheetData(
      ext.toUpperCase(),
      truncated ? rows.sublist(0, kSheetRowCap + 1) : rows,
      truncated: truncated,
    ),
  ], headerRow: true);
}

// ---------------------------------------------------------------------------
// ZIP helpers
// ---------------------------------------------------------------------------

Archive _openZip(Uint8List bytes) {
  try {
    return ZipDecoder().decodeBytes(bytes);
  } on Object {
    throw const OfficeParseException('zip');
  }
}

ArchiveFile? _part(Archive zip, String path) {
  final want = path.startsWith('/') ? path.substring(1) : path;
  for (final f in zip) {
    if (f.isFile && f.name == want) return f;
  }
  return null;
}

/// A ZIP part as text, refusing parts that claim to decompress past [kOfficePartCap].
String? _partText(Archive zip, String path) {
  final f = _part(zip, path);
  if (f == null) return null;
  if (f.size > kOfficePartCap) throw const OfficeParseException('too_large');
  final b = f.readBytes();
  if (b == null) return null;
  if (b.length > kOfficePartCap) throw const OfficeParseException('too_large');
  return utf8.decode(b, allowMalformed: true);
}

String _local(String qname) {
  final i = qname.indexOf(':');
  return i < 0 ? qname : qname.substring(i + 1);
}

String? _attr(XmlStartElementEvent e, String local) {
  for (final a in e.attributes) {
    if (_local(a.name) == local) return a.value;
  }
  return null;
}

/// The relationship id (`r:id`) of an element; a plain `id` attribute is something else.
String? _relId(XmlStartElementEvent e) {
  for (final a in e.attributes) {
    if (a.name.contains(':') && _local(a.name) == 'id') return a.value;
  }
  return null;
}

/// `Id -> Target` from a `.rels` part.
Map<String, String> _rels(String? xml) {
  final out = <String, String>{};
  if (xml == null) return out;
  for (final e in parseEvents(xml).whereType<XmlStartElementEvent>()) {
    if (_local(e.name) == 'Relationship') {
      final id = _attr(e, 'Id');
      final target = _attr(e, 'Target');
      if (id != null && target != null) out[id] = target;
    }
  }
  return out;
}

String _resolve(String base, String target) {
  if (target.startsWith('/')) return target.substring(1);
  final parts = base.split('/')..removeLast();
  for (final p in target.split('/')) {
    if (p == '..') {
      if (parts.isNotEmpty) parts.removeLast();
    } else if (p != '.') {
      parts.add(p);
    }
  }
  return parts.join('/');
}

// ---------------------------------------------------------------------------
// XLSX
// ---------------------------------------------------------------------------

int _colIndex(String ref) {
  var n = 0;
  for (final c in ref.codeUnits) {
    if (c >= 65 && c <= 90) {
      n = n * 26 + (c - 64);
    } else if (c >= 97 && c <= 122) {
      n = n * 26 + (c - 96);
    } else {
      break;
    }
  }
  return n - 1;
}

List<String> _sharedStrings(String? xml) {
  final out = <String>[];
  if (xml == null) return out;
  StringBuffer? si;
  var inT = false;
  var inRph = false;
  for (final e in parseEvents(xml)) {
    if (e is XmlStartElementEvent) {
      final n = _local(e.name);
      if (n == 'si') {
        si = StringBuffer();
        if (e.isSelfClosing) {
          out.add('');
          si = null;
        }
      } else if (n == 'rPh') {
        inRph = !e.isSelfClosing;
      } else if (n == 't' && !e.isSelfClosing) {
        inT = true;
      }
    } else if (e is XmlEndElementEvent) {
      final n = _local(e.name);
      if (n == 'si' && si != null) {
        out.add(si.toString());
        si = null;
        if (out.length > 2000000) break;
      } else if (n == 't') {
        inT = false;
      } else if (n == 'rPh') {
        inRph = false;
      }
    } else if (e is XmlTextEvent && inT && !inRph) {
      si?.write(e.value);
    } else if (e is XmlCDATAEvent && inT && !inRph) {
      si?.write(e.value);
    }
  }
  return out;
}

SheetData _xlsxSheet(String name, String xml, List<String> shared) {
  final rows = <List<String>>[];
  List<String>? row;
  var rowIndex = -1;
  var col = -1;
  String? type;
  StringBuffer? value;
  var capture = false;
  var total = 0;
  var truncated = false;
  for (final e in parseEvents(xml)) {
    if (e is XmlStartElementEvent) {
      switch (_local(e.name)) {
        case 'row':
          final r = int.tryParse(_attr(e, 'r') ?? '');
          rowIndex = r != null ? r - 1 : rowIndex + 1;
          total = rowIndex + 1;
          if (rowIndex >= kSheetRowCap) {
            truncated = true;
            row = null;
          } else {
            while (rows.length < rowIndex) {
              rows.add(<String>[]);
            }
            row = <String>[];
          }
          col = -1;
          if (e.isSelfClosing && row != null) rows.add(row);
        case 'c':
          final ref = _attr(e, 'r');
          col = ref != null ? _colIndex(ref) : col + 1;
          type = _attr(e, 't');
          value = StringBuffer();
          if (e.isSelfClosing) value = null;
        case 'v' || 't':
          capture = !e.isSelfClosing;
      }
    } else if (e is XmlEndElementEvent) {
      switch (_local(e.name)) {
        case 'v' || 't':
          capture = false;
        case 'c':
          final v = value?.toString();
          if (row != null && v != null && col >= 0 && col < kSheetColCap) {
            final text = switch (type) {
              's' => () {
                final i = int.tryParse(v);
                return i != null && i >= 0 && i < shared.length
                    ? shared[i]
                    : '';
              }(),
              'b' => v == '1' ? 'TRUE' : 'FALSE',
              _ => v,
            };
            while (row.length < col) {
              row.add('');
            }
            if (row.length == col) row.add(text);
          }
          value = null;
        case 'row':
          if (row != null) rows.add(row);
          row = null;
      }
    } else if (capture && value != null) {
      if (e is XmlTextEvent) value.write(e.value);
      if (e is XmlCDATAEvent) value.write(e.value);
    }
  }
  return SheetData(name, rows, totalRows: total, truncated: truncated);
}

SheetBook parseXlsx(Uint8List bytes) {
  final zip = _openZip(bytes);
  final workbook = _partText(zip, 'xl/workbook.xml');
  if (workbook == null) throw const OfficeParseException('workbook');
  final rels = _rels(_partText(zip, 'xl/_rels/workbook.xml.rels'));
  final shared = _sharedStrings(_partText(zip, 'xl/sharedStrings.xml'));
  final sheets = <SheetData>[];
  for (final e in parseEvents(workbook).whereType<XmlStartElementEvent>()) {
    if (_local(e.name) != 'sheet') continue;
    if (sheets.length >= 64) break;
    final name = _attr(e, 'name') ?? 'Sheet${sheets.length + 1}';
    final rid = _relId(e);
    final target = rels[rid];
    if (target == null) continue;
    final xml = _partText(zip, _resolve('xl/workbook.xml', target));
    if (xml == null) continue;
    sheets.add(_xlsxSheet(name, xml, shared));
  }
  if (sheets.isEmpty) throw const OfficeParseException('no_sheets');
  return SheetBook(sheets);
}

// ---------------------------------------------------------------------------
// OpenDocument (ODS / ODT / ODP) content.xml
// ---------------------------------------------------------------------------

SheetBook parseOds(Uint8List bytes) {
  final zip = _openZip(bytes);
  final xml = _partText(zip, 'content.xml');
  if (xml == null) throw const OfficeParseException('content');
  final sheets = <SheetData>[];
  String? sheetName;
  var rows = <List<String>>[];
  List<String>? row;
  var rowRepeat = 1;
  var cellRepeat = 1;
  StringBuffer? cell;
  String? cellValue;
  var paragraphs = 0;
  var total = 0;
  var truncated = false;

  void endSheet() {
    while (rows.isNotEmpty && rows.last.every((c) => c.isEmpty)) {
      rows.removeLast();
    }
    sheets.add(
      SheetData(
        sheetName ?? 'Sheet${sheets.length + 1}',
        rows,
        totalRows: total,
        truncated: truncated,
      ),
    );
  }

  for (final e in parseEvents(xml)) {
    if (e is XmlStartElementEvent) {
      switch (e.name) {
        case 'table:table':
          sheetName = _attr(e, 'name');
          rows = [];
          total = 0;
          truncated = false;
        case 'table:table-row':
          rowRepeat =
              (int.tryParse(_attr(e, 'number-rows-repeated') ?? '') ?? 1).clamp(
                1,
                kSheetRowCap,
              );
          row = <String>[];
          if (e.isSelfClosing) row = null;
        case 'table:table-cell' || 'table:covered-table-cell':
          cellRepeat =
              (int.tryParse(_attr(e, 'number-columns-repeated') ?? '') ?? 1)
                  .clamp(1, kSheetColCap);
          final type = _attr(e, 'value-type');
          cellValue = switch (type) {
            'float' || 'percentage' || 'currency' => _attr(e, 'value'),
            'date' => _attr(e, 'date-value'),
            'time' => _attr(e, 'time-value'),
            'boolean' => _attr(e, 'boolean-value'),
            _ => null,
          };
          cell = StringBuffer();
          paragraphs = 0;
          if (e.isSelfClosing) {
            for (
              var i = 0;
              i < cellRepeat && (row?.length ?? 0) < kSheetColCap;
              i++
            ) {
              row?.add(cellValue ?? '');
            }
            cell = null;
          }
        case 'text:p':
          if (cell != null && paragraphs++ > 0) cell.write('\n');
        case 'text:s':
          final n = int.tryParse(_attr(e, 'c') ?? '') ?? 1;
          cell?.write(' ' * n.clamp(1, 64));
        case 'text:tab':
          cell?.write('\t');
        case 'text:line-break':
          cell?.write('\n');
      }
    } else if (e is XmlEndElementEvent) {
      switch (e.name) {
        case 'table:table-cell' || 'table:covered-table-cell':
          final text = cell?.toString() ?? '';
          final v = text.isNotEmpty ? text : (cellValue ?? '');
          for (
            var i = 0;
            i < cellRepeat && (row?.length ?? 0) < kSheetColCap;
            i++
          ) {
            row?.add(v);
          }
          cell = null;
        case 'table:table-row':
          final r = row;
          if (r != null) {
            while (r.isNotEmpty && r.last.isEmpty) {
              r.removeLast();
            }
            for (var i = 0; i < rowRepeat; i++) {
              total++;
              if (rows.length >= kSheetRowCap) {
                if (r.isNotEmpty) truncated = true;
                break;
              }
              rows.add(r);
            }
          }
          row = null;
        case 'table:table':
          endSheet();
          if (sheets.length >= 64) return SheetBook(sheets);
      }
    } else if (cell != null) {
      if (e is XmlTextEvent) cell.write(e.value);
      if (e is XmlCDATAEvent) cell.write(e.value);
    }
  }
  if (sheets.isEmpty) throw const OfficeParseException('no_sheets');
  return SheetBook(sheets);
}

/// One block of a text document.
class DocBlock {
  const DocBlock.text(this.text, {this.heading = 0, this.listLevel = -1})
    : rows = null;
  const DocBlock.table(List<List<String>> this.rows)
    : text = '',
      heading = 0,
      listLevel = -1;

  final String text;

  /// 1-6 for headings, 0 for body text.
  final int heading;

  /// 0+ for list items, -1 otherwise.
  final int listLevel;
  final List<List<String>>? rows;
}

class DocContent {
  const DocContent(this.blocks, {this.truncated = false});
  final List<DocBlock> blocks;
  final bool truncated;
}

DocContent parseDocx(Uint8List bytes) {
  final zip = _openZip(bytes);
  final xml = _partText(zip, 'word/document.xml');
  if (xml == null) throw const OfficeParseException('document');
  final blocks = <DocBlock>[];
  StringBuffer? para;
  var heading = 0;
  var listLevel = -1;
  var inText = false;
  var tableDepth = 0;
  List<List<String>>? table;
  List<String>? tRow;
  StringBuffer? tCell;
  var truncated = false;

  for (final e in parseEvents(xml)) {
    if (blocks.length >= kDocBlockCap) {
      truncated = true;
      break;
    }
    if (e is XmlStartElementEvent) {
      switch (e.name) {
        case 'w:tbl':
          tableDepth++;
          if (tableDepth == 1) table = [];
        case 'w:tr':
          if (tableDepth == 1) tRow = [];
        case 'w:tc':
          if (tableDepth == 1) tCell = StringBuffer();
        case 'w:p':
          para = StringBuffer();
          heading = 0;
          listLevel = -1;
          if (e.isSelfClosing) {
            if (tableDepth == 0) blocks.add(const DocBlock.text(''));
            para = null;
          }
        case 'w:pStyle':
          final v = (_attr(e, 'val') ?? '').toLowerCase();
          final m = RegExp(r'^heading(\d)$').firstMatch(v);
          if (m != null) heading = int.parse(m.group(1)!).clamp(1, 6);
          if (v == 'title') heading = 1;
          if (v == 'subtitle') heading = 2;
        case 'w:ilvl':
          listLevel = int.tryParse(_attr(e, 'val') ?? '') ?? 0;
        case 'w:numPr':
          if (listLevel < 0) listLevel = 0;
        case 'w:t':
          inText = !e.isSelfClosing;
        case 'w:tab':
          para?.write('\t');
        case 'w:br' || 'w:cr':
          para?.write('\n');
      }
    } else if (e is XmlEndElementEvent) {
      switch (e.name) {
        case 'w:t':
          inText = false;
        case 'w:p':
          final text = para?.toString() ?? '';
          if (tableDepth > 0) {
            if (tCell != null) {
              if (tCell.isNotEmpty) tCell.write('\n');
              tCell.write(text);
            }
          } else {
            blocks.add(
              DocBlock.text(text, heading: heading, listLevel: listLevel),
            );
          }
          para = null;
        case 'w:tc':
          if (tableDepth == 1 && tCell != null) tRow?.add(tCell.toString());
          tCell = null;
        case 'w:tr':
          if (tableDepth == 1 && tRow != null && (table?.length ?? 0) < 2000) {
            table?.add(tRow);
          }
          tRow = null;
        case 'w:tbl':
          if (tableDepth == 1 && table != null) {
            blocks.add(DocBlock.table(table));
          }
          tableDepth--;
          if (tableDepth == 0) table = null;
      }
    } else if (inText && para != null) {
      if (e is XmlTextEvent) para.write(e.value);
      if (e is XmlCDATAEvent) para.write(e.value);
    }
  }
  return DocContent(_trimBlank(blocks), truncated: truncated);
}

List<DocBlock> _trimBlank(List<DocBlock> blocks) {
  final out = <DocBlock>[];
  for (final b in blocks) {
    // Collapse runs of empty paragraphs into one.
    if (b.rows == null && b.text.trim().isEmpty) {
      if (out.isEmpty || (out.last.rows == null && out.last.text.isEmpty)) {
        continue;
      }
      out.add(const DocBlock.text(''));
    } else {
      out.add(b);
    }
  }
  return out;
}

DocContent parseOdt(Uint8List bytes) {
  final zip = _openZip(bytes);
  final xml = _partText(zip, 'content.xml');
  if (xml == null) throw const OfficeParseException('content');
  final blocks = <DocBlock>[];
  final paraStack = <(StringBuffer, int)>[];
  var listDepth = -1;
  var tableDepth = 0;
  List<List<String>>? table;
  List<String>? tRow;
  StringBuffer? tCell;
  var inBody = false;
  var truncated = false;

  for (final e in parseEvents(xml)) {
    if (blocks.length >= kDocBlockCap) {
      truncated = true;
      break;
    }
    if (e is XmlStartElementEvent) {
      switch (e.name) {
        case 'office:text':
          inBody = true;
        case 'text:list':
          listDepth++;
        case 'table:table':
          tableDepth++;
          if (tableDepth == 1) table = [];
        case 'table:table-row':
          if (tableDepth == 1) tRow = [];
        case 'table:table-cell':
          if (tableDepth == 1) tCell = StringBuffer();
        case 'text:p' || 'text:h':
          if (!inBody) break;
          final level = e.name == 'text:h'
              ? (int.tryParse(_attr(e, 'outline-level') ?? '') ?? 1).clamp(1, 6)
              : 0;
          if (e.isSelfClosing) {
            if (tableDepth == 0) blocks.add(const DocBlock.text(''));
          } else {
            paraStack.add((StringBuffer(), level));
          }
        case 'text:s':
          final n = int.tryParse(_attr(e, 'c') ?? '') ?? 1;
          if (paraStack.isNotEmpty) {
            paraStack.last.$1.write(' ' * n.clamp(1, 64));
          }
        case 'text:tab':
          if (paraStack.isNotEmpty) paraStack.last.$1.write('\t');
        case 'text:line-break':
          if (paraStack.isNotEmpty) paraStack.last.$1.write('\n');
      }
    } else if (e is XmlEndElementEvent) {
      switch (e.name) {
        case 'office:text':
          inBody = false;
        case 'text:list':
          listDepth--;
        case 'text:p' || 'text:h':
          if (paraStack.isEmpty) break;
          final (buf, level) = paraStack.removeLast();
          final text = buf.toString();
          if (paraStack.isNotEmpty) {
            paraStack.last.$1.write(text);
          } else if (tableDepth > 0) {
            if (tCell != null) {
              if (tCell.isNotEmpty) tCell.write('\n');
              tCell.write(text);
            }
          } else {
            blocks.add(
              DocBlock.text(text, heading: level, listLevel: listDepth),
            );
          }
        case 'table:table-cell':
          if (tableDepth == 1 && tCell != null) tRow?.add(tCell.toString());
          tCell = null;
        case 'table:table-row':
          if (tableDepth == 1 && tRow != null && (table?.length ?? 0) < 2000) {
            table?.add(tRow);
          }
          tRow = null;
        case 'table:table':
          if (tableDepth == 1 && table != null) {
            blocks.add(DocBlock.table(table));
          }
          tableDepth--;
      }
    } else if (paraStack.isNotEmpty) {
      if (e is XmlTextEvent) paraStack.last.$1.write(e.value);
      if (e is XmlCDATAEvent) paraStack.last.$1.write(e.value);
    }
  }
  return DocContent(_trimBlank(blocks), truncated: truncated);
}

// ---------------------------------------------------------------------------
// Slides (PPTX / ODP): the text of each slide, in order
// ---------------------------------------------------------------------------

class SlideText {
  const SlideText(this.title, this.paragraphs, {this.notes = const []});
  final String title;
  final List<String> paragraphs;
  final List<String> notes;
}

class SlideDeck {
  const SlideDeck(this.slides, {this.truncated = false});
  final List<SlideText> slides;
  final bool truncated;
}

SlideText _pptxSlide(String xml) {
  final paras = <String>[];
  var title = '';
  var inTitle = false;
  var spDepth = 0;
  var titleSpDepth = -1;
  StringBuffer? para;
  var inT = false;
  for (final e in parseEvents(xml)) {
    if (e is XmlStartElementEvent) {
      switch (e.name) {
        case 'p:sp':
          spDepth++;
        case 'p:ph':
          final type = _attr(e, 'type');
          if (type == 'title' || type == 'ctrTitle') {
            inTitle = true;
            titleSpDepth = spDepth;
          }
        case 'a:p':
          para = StringBuffer();
          if (e.isSelfClosing) para = null;
        case 'a:t':
          inT = !e.isSelfClosing;
        case 'a:br':
          para?.write('\n');
      }
    } else if (e is XmlEndElementEvent) {
      switch (e.name) {
        case 'p:sp':
          if (spDepth == titleSpDepth) {
            inTitle = false;
            titleSpDepth = -1;
          }
          spDepth--;
        case 'a:t':
          inT = false;
        case 'a:p':
          final text = para?.toString().trim() ?? '';
          if (text.isNotEmpty) {
            if (inTitle && title.isEmpty) {
              title = text;
            } else if (inTitle) {
              title = '$title $text';
            } else if (paras.length < 500) {
              paras.add(text);
            }
          }
          para = null;
      }
    } else if (inT && para != null) {
      if (e is XmlTextEvent) para.write(e.value);
      if (e is XmlCDATAEvent) para.write(e.value);
    }
  }
  return SlideText(title, paras);
}

List<String> _pptxNotes(String? xml) {
  if (xml == null) return const [];
  final s = _pptxSlide(xml);
  // Notes pages hold a slide-number placeholder; keep only real text.
  return [
    for (final p in s.paragraphs)
      if (!RegExp(r'^\d+$').hasMatch(p)) p,
  ];
}

SlideDeck parsePptx(Uint8List bytes) {
  final zip = _openZip(bytes);
  final pres = _partText(zip, 'ppt/presentation.xml');
  if (pres == null) throw const OfficeParseException('presentation');
  final rels = _rels(_partText(zip, 'ppt/_rels/presentation.xml.rels'));
  final slides = <SlideText>[];
  var truncated = false;
  for (final e in parseEvents(pres).whereType<XmlStartElementEvent>()) {
    if (e.name != 'p:sldId') continue;
    if (slides.length >= kSlideCap) {
      truncated = true;
      break;
    }
    final target = rels[_relId(e)];
    if (target == null) continue;
    final path = _resolve('ppt/presentation.xml', target);
    final xml = _partText(zip, path);
    if (xml == null) continue;
    final slide = _pptxSlide(xml);
    final file = path.split('/').last;
    final slideRels = _rels(_partText(zip, 'ppt/slides/_rels/$file.rels'));
    String? notesXml;
    for (final t in slideRels.values) {
      if (t.contains('notesSlide')) {
        notesXml = _partText(zip, _resolve(path, t));
        break;
      }
    }
    slides.add(
      SlideText(slide.title, slide.paragraphs, notes: _pptxNotes(notesXml)),
    );
  }
  if (slides.isEmpty) throw const OfficeParseException('no_slides');
  return SlideDeck(slides, truncated: truncated);
}

SlideDeck parseOdp(Uint8List bytes) {
  final zip = _openZip(bytes);
  final xml = _partText(zip, 'content.xml');
  if (xml == null) throw const OfficeParseException('content');
  final slides = <SlideText>[];
  List<String>? paras;
  List<String>? notes;
  var title = '';
  var inNotes = false;
  var titleFrame = false;
  final stack = <StringBuffer>[];
  for (final e in parseEvents(xml)) {
    if (e is XmlStartElementEvent) {
      switch (e.name) {
        case 'draw:page':
          paras = [];
          notes = [];
          title = '';
        case 'presentation:notes':
          inNotes = true;
        case 'draw:frame':
          titleFrame = _attr(e, 'class') == 'title';
        case 'text:p' || 'text:h':
          if (!e.isSelfClosing) stack.add(StringBuffer());
        case 'text:s':
          if (stack.isNotEmpty) stack.last.write(' ');
        case 'text:line-break':
          if (stack.isNotEmpty) stack.last.write('\n');
      }
    } else if (e is XmlEndElementEvent) {
      switch (e.name) {
        case 'presentation:notes':
          inNotes = false;
        case 'draw:frame':
          titleFrame = false;
        case 'text:p' || 'text:h':
          if (stack.isEmpty) break;
          final text = stack.removeLast().toString().trim();
          if (stack.isNotEmpty) {
            stack.last.write(text);
          } else if (text.isNotEmpty) {
            if (inNotes) {
              notes?.add(text);
            } else if (titleFrame && title.isEmpty) {
              title = text;
            } else if ((paras?.length ?? 0) < 500) {
              paras?.add(text);
            }
          }
        case 'draw:page':
          if (paras != null) {
            slides.add(SlideText(title, paras, notes: notes ?? const []));
          }
          paras = null;
          if (slides.length >= kSlideCap) {
            return SlideDeck(slides, truncated: true);
          }
      }
    } else if (stack.isNotEmpty) {
      if (e is XmlTextEvent) stack.last.write(e.value);
      if (e is XmlCDATAEvent) stack.last.write(e.value);
    }
  }
  if (slides.isEmpty) throw const OfficeParseException('no_slides');
  return SlideDeck(slides);
}
