// SPDX-License-Identifier: AGPL-3.0-only
// The Files previewer picks the right on-device viewer for in-memory samples, and the local
// parsers (archives, office files, email) stay within their caps.
import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:liso/core/file_types.dart';
import 'package:liso/features/files/preview/archive_view.dart';
import 'package:liso/features/files/preview/email_parser.dart';
import 'package:liso/features/files/preview/file_preview_body.dart';
import 'package:liso/features/files/preview/media_views.dart';
import 'package:liso/features/files/preview/office_parsers.dart';
import 'package:liso/features/files/preview/rich_views.dart';
import 'package:liso/l10n/l10n.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

Uint8List _utf8(String s) => Uint8List.fromList(utf8.encode(s));

Uint8List _zip(Map<String, String> files) {
  final a = Archive();
  for (final e in files.entries) {
    final b = utf8.encode(e.value);
    a.addFile(ArchiveFile(e.key, b.length, b));
  }
  return Uint8List.fromList(ZipEncoder().encode(a));
}

// A 1x1 transparent PNG.
final _png = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==',
);

Future<void> _pump(
  WidgetTester tester,
  Uint8List bytes,
  String name, {
  String mime = '',
}) async {
  SharedPreferences.setMockInitialValues({});
  await initLocalization(quiet: true);
  await tester.runAsync(() async {
    await tester.pumpWidget(
      LisoLocalization(
        child: ProviderScope(
          child: Builder(
            builder: (context) => MaterialApp(
              localizationsDelegates: context.l10nDelegates,
              supportedLocales: supportedLocales,
              locale: context.l10nLocale,
              home: Scaffold(
                body: FilePreviewBody(
                  bytes: bytes,
                  name: name,
                  mime: mime,
                  onSave: () {},
                ),
              ),
            ),
          ),
        ),
      ),
    );
    for (var i = 0; i < 10; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
      await tester.pump();
    }
  });
  await tester.pump(const Duration(milliseconds: 50));
}

void main() {
  group('previewKindOf', () {
    test('maps extensions to viewers', () {
      expect(previewKindOf('a.PNG'), PreviewKind.image);
      expect(previewKindOf('a.svg'), PreviewKind.svg);
      expect(previewKindOf('a.pdf'), PreviewKind.pdf);
      expect(previewKindOf('a.mp4'), PreviewKind.video);
      expect(previewKindOf('a.mp3'), PreviewKind.audio);
      expect(previewKindOf('README.md'), PreviewKind.markdown);
      expect(previewKindOf('a.geojson'), PreviewKind.json);
      expect(previewKindOf('a.ipynb'), PreviewKind.notebook);
      expect(previewKindOf('a.tsv'), PreviewKind.csv);
      expect(previewKindOf('a.xlsx'), PreviewKind.spreadsheet);
      expect(previewKindOf('a.pptx'), PreviewKind.slides);
      expect(previewKindOf('a.docx'), PreviewKind.document);
      expect(previewKindOf('a.tar.gz'), PreviewKind.archive);
      expect(previewKindOf('a.ics'), PreviewKind.calendar);
      expect(previewKindOf('a.vcf'), PreviewKind.contact);
      expect(previewKindOf('a.eml'), PreviewKind.email);
      expect(previewKindOf('a.srt'), PreviewKind.subtitle);
      expect(previewKindOf('a.patch'), PreviewKind.diff);
      expect(previewKindOf('a.ttf'), PreviewKind.font);
      expect(previewKindOf('a.sqlite'), PreviewKind.sqlite);
      expect(previewKindOf('index.html'), PreviewKind.html);
      expect(previewKindOf('main.dart'), PreviewKind.code);
      expect(previewKindOf('Dockerfile'), PreviewKind.code);
      expect(previewKindOf('blob.bin'), PreviewKind.other);
      expect(previewKindOf('noext', 'text/plain'), PreviewKind.text);
    });

    test('guesses MIME types from names', () {
      expect(mimeForName('x.tar.gz'), 'application/gzip');
      expect(mimeForName('x.JSON'), 'application/json');
      expect(mimeForName('x.unknown'), 'application/octet-stream');
    });
  });

  group('FilePreviewBody', () {
    testWidgets('plain text uses the code view', (tester) async {
      await _pump(tester, _utf8('hello\nworld\n'), 'notes.txt');
      expect(find.byKey(const Key('preview.code')), findsOneWidget);
      expect(find.textContaining('hello'), findsWidgets);
      expect(tester.takeException(), isNull);
    });

    testWidgets('source code is highlighted', (tester) async {
      await _pump(tester, _utf8('void main() {\n  print(1);\n}\n'), 'a.dart');
      expect(find.byKey(const Key('preview.code')), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('JSON shows a tree', (tester) async {
      await _pump(
        tester,
        _utf8('{"name": "liso", "tags": [1, 2, 3]}'),
        'a.json',
      );
      expect(find.byKey(const Key('preview.json')), findsOneWidget);
      expect(find.textContaining('name'), findsWidgets);
      expect(tester.takeException(), isNull);
    });

    testWidgets('JSONL shows a tree of lines', (tester) async {
      await _pump(tester, _utf8('{"a": 1}\n{"a": 2}\n'), 'a.jsonl');
      expect(find.byKey(const Key('preview.json')), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('CSV shows a grid', (tester) async {
      await _pump(
        tester,
        _utf8('name,age\nAda,36\n"Lin, B",41\n'),
        'people.csv',
      );
      expect(find.byKey(const Key('preview.sheet')), findsOneWidget);
      expect(find.text('Ada'), findsOneWidget);
      expect(find.text('Lin, B'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('a zip lists its entries', (tester) async {
      final zip = _zip({'docs/readme.txt': 'hi', 'top.json': '{}'});
      await _pump(tester, zip, 'bundle.zip');
      expect(find.byKey(const Key('preview.archive')), findsOneWidget);
      expect(find.text('docs'), findsOneWidget);
      expect(find.text('top.json'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('a PNG uses the image viewer', (tester) async {
      await _pump(tester, _png, 'dot.png');
      expect(find.byType(ZoomableImage), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('markdown renders and blocks remote images', (tester) async {
      await _pump(
        tester,
        _utf8(
          '# Title\n\nSome **bold** text.\n\n![logo](https://example.com/x.png)\n',
        ),
        'README.md',
      );
      expect(find.byKey(const Key('preview.markdown')), findsOneWidget);
      expect(find.textContaining('Title'), findsWidgets);
      expect(
        find.byKey(const Key('preview.markdown.image_blocked')),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('HTML is shown as source, not rendered', (tester) async {
      await _pump(
        tester,
        _utf8('<html><body><img src="https://x.test/a.png">Hi</body></html>'),
        'page.html',
      );
      expect(find.byType(HtmlSourceView), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('calendar files show event cards', (tester) async {
      await _pump(
        tester,
        _utf8(
          'BEGIN:VCALENDAR\nBEGIN:VEVENT\nSUMMARY:Standup\nDTSTART:20240131T090000Z\nEND:VEVENT\nEND:VCALENDAR\n',
        ),
        'a.ics',
      );
      expect(find.byKey(const Key('preview.calendar')), findsOneWidget);
      expect(find.text('Standup'), findsOneWidget);
    });

    testWidgets('unknown binary gets the no-preview card', (tester) async {
      await _pump(
        tester,
        Uint8List.fromList([0, 1, 2, 3, 255, 254, 0, 0]),
        'blob.bin',
      );
      expect(find.byKey(const Key('preview.none')), findsOneWidget);
      expect(find.byKey(const Key('preview.save')), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('media without plugins falls back cleanly', (tester) async {
      await _pump(tester, Uint8List(16), 'clip.mp4');
      expect(find.byKey(const Key('preview.none')), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('local parsers', () {
    test('xlsx: shared strings, inline values and sheets', () {
      final bytes = _zip({
        'xl/workbook.xml': '<workbook xmlns:r="r"><sheets><sheet name="Data" sheetId="1" r:id="rId1"/></sheets></workbook>',
        'xl/_rels/workbook.xml.rels': '<Relationships><Relationship Id="rId1" Target="worksheets/sheet1.xml"/></Relationships>',
        'xl/sharedStrings.xml':
            '<sst><si><t>Name</t></si><si><t>Ada</t></si></sst>',
        'xl/worksheets/sheet1.xml':
            '<worksheet><sheetData><row r="1"><c r="A1" t="s"><v>0</v></c><c r="C1"><v>3.5</v></c></row>'
            '<row r="2"><c r="A2" t="s"><v>1</v></c><c r="B2" t="inlineStr"><is><t>x</t></is></c></row></sheetData></worksheet>',
      });
      final book = parseXlsx(bytes);
      expect(book.sheets.single.name, 'Data');
      expect(book.sheets.single.rows, [
        ['Name', '', '3.5'],
        ['Ada', 'x'],
      ]);
    });

    test('docx: headings, paragraphs and tables', () {
      final bytes = _zip({
        'word/document.xml':
            '<w:document xmlns:w="w"><w:body>'
            '<w:p><w:pPr><w:pStyle w:val="Heading1"/></w:pPr><w:r><w:t>Title</w:t></w:r></w:p>'
            '<w:p><w:r><w:t>Hello </w:t></w:r><w:r><w:t>world</w:t></w:r></w:p>'
            '<w:tbl><w:tr><w:tc><w:p><w:r><w:t>A</w:t></w:r></w:p></w:tc></w:tr></w:tbl>'
            '</w:body></w:document>',
      });
      final doc = parseDocx(bytes);
      expect(doc.blocks[0].heading, 1);
      expect(doc.blocks[0].text, 'Title');
      expect(doc.blocks[1].text, 'Hello world');
      expect(doc.blocks[2].rows, [
        ['A'],
      ]);
    });

    test('pptx: slide titles and text in order', () {
      final bytes = _zip({
        'ppt/presentation.xml': '<p:presentation xmlns:p="p" xmlns:r="r"><p:sldIdLst><p:sldId id="256" r:id="rId2"/></p:sldIdLst></p:presentation>',
        'ppt/_rels/presentation.xml.rels': '<Relationships><Relationship Id="rId2" Target="slides/slide1.xml"/></Relationships>',
        'ppt/slides/slide1.xml':
            '<p:sld xmlns:p="p" xmlns:a="a"><p:cSld><p:spTree>'
            '<p:sp><p:nvSpPr><p:nvPr><p:ph type="title"/></p:nvPr></p:nvSpPr><p:txBody><a:p><a:r><a:t>Intro</a:t></a:r></a:p></p:txBody></p:sp>'
            '<p:sp><p:txBody><a:p><a:r><a:t>Point one</a:t></a:r></a:p></p:txBody></p:sp>'
            '</p:spTree></p:cSld></p:sld>',
      });
      final deck = parsePptx(bytes);
      expect(deck.slides.single.title, 'Intro');
      expect(deck.slides.single.paragraphs, ['Point one']);
    });

    test('ods: repeated rows and cells are capped', () {
      final bytes = _zip({
        'content.xml':
            '<office:document-content xmlns:office="o" xmlns:table="t" xmlns:text="x"><office:body><office:spreadsheet>'
            '<table:table table:name="S1"><table:table-row><table:table-cell office:value-type="string"><text:p>a</text:p></table:table-cell>'
            '<table:table-cell office:value-type="float" office:value="2"><text:p>2</text:p></table:table-cell></table:table-row>'
            '<table:table-row table:number-rows-repeated="1048575"><table:table-cell table:number-columns-repeated="16384"/></table:table-row>'
            '</table:table></office:spreadsheet></office:body></office:document-content>',
      });
      final book = parseOds(bytes);
      expect(book.sheets.single.name, 'S1');
      expect(book.sheets.single.rows.first, ['a', '2']);
      expect(book.sheets.single.rows.length, lessThanOrEqualTo(kSheetRowCap));
    });

    test('archives: listing never extracts, and inflation is capped', () {
      final zip = _zip({'a/b.txt': 'x', '../evil.txt': 'y'});
      final listing = listArchive((zip, 'zip', 'z.zip'));
      expect(listing.entries.map((e) => e.path), ['a/b.txt']);
      final out = CappedOutputStream(4);
      expect(
        () => out.writeBytes(List.filled(5, 0)),
        throwsA(isA<PreviewLimitException>()),
      );
      final gz = Uint8List.fromList(
        GZipEncoder().encode(List.filled(1000, 65)),
      );
      expect(listArchive((gz, 'gz', 'a.txt.gz')).entries.single.size, 1000);
      expect(utf8.decode(extractArchiveEntry((zip, 'zip', 'a/b.txt'))), 'x');
    });

    test('email: headers, multipart body and attachments', () {
      const eml =
          'From: =?utf-8?B?QWRh?= <ada@example.com>\r\n'
          'Subject: Hello\r\n'
          'Content-Type: multipart/mixed; boundary="b1"\r\n\r\n'
          '--b1\r\nContent-Type: text/plain; charset=utf-8\r\n'
          'Content-Transfer-Encoding: quoted-printable\r\n\r\nHi =C3=A9\r\n'
          '--b1\r\nContent-Type: application/octet-stream; name="a.bin"\r\n'
          'Content-Disposition: attachment; filename="a.bin"\r\n'
          'Content-Transfer-Encoding: base64\r\n\r\nAAEC\r\n--b1--\r\n';
      final e = parseEmail(_utf8(eml));
      expect(e.headers['from'], 'Ada <ada@example.com>');
      expect(e.headers['subject'], 'Hello');
      expect(e.body.trim(), 'Hi é');
      expect(e.attachments.single.name, 'a.bin');
      expect(e.attachments.single.bytes, [0, 1, 2]);
    });

    test('vCard and subtitles', () {
      final cards = parseVcards('BEGIN:VCARD\nFN:Ada\nTEL:123\nEND:VCARD\n');
      expect(cards.single['FN'], ['Ada']);
      final cues = parseSubtitles(
        '1\n00:00:01,000 --> 00:00:02,000\nHello\n\n',
      );
      expect(cues.single.text, 'Hello');
    });
  });
}
