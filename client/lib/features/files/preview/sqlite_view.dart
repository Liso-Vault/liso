// SPDX-License-Identifier: AGPL-3.0-only
// SQLite database browser. Casama queried databases on its server; Liso opens the decrypted
// bytes in an in-memory virtual file system (nothing is written to disk), read-only, with
// `trusted_schema=OFF`, and only runs `SELECT * FROM <table> LIMIT n` on real tables (never
// views or triggers), so opening a file runs none of its SQL.
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:sqlite3/common.dart';
import 'package:typed_data/typed_buffers.dart';

import '../../../l10n/l10n.dart';
import 'office_parsers.dart' show SheetBook, SheetData;
import 'office_views.dart';
import 'sqlite_engine.dart';

const int kSqliteRowCap = 500;
const int kSqliteTableCap = 64;

int _vfsCounter = 0;

String _cell(Object? v) => switch (v) {
  null => 'NULL',
  final Uint8List b => '<${b.length} B>',
  final List<int> b => '<${b.length} B>',
  _ => '$v',
};

/// Reads up to [kSqliteTableCap] tables and [kSqliteRowCap] rows each into a sheet book.
Future<SheetBook> readSqlite(Uint8List bytes) async {
  final sqlite = await loadSqlite();
  final name = 'liso-preview-${_vfsCounter++}';
  final vfs = InMemoryFileSystem(name: name);
  vfs.fileData['/preview.db'] = Uint8Buffer()..addAll(bytes);
  sqlite.registerVirtualFileSystem(vfs);
  CommonDatabase? db;
  try {
    db = sqlite.open('/preview.db', vfs: name, mode: OpenMode.readOnly);
    db.execute('PRAGMA trusted_schema = OFF');
    db.execute('PRAGMA query_only = ON');
    final tables = db.select(
      "SELECT name FROM sqlite_master WHERE type = 'table' "
      "AND name NOT LIKE 'sqlite_%' ORDER BY name LIMIT $kSqliteTableCap",
    );
    final sheets = <SheetData>[];
    for (final t in tables.rows) {
      final table = '${t.first}';
      final quoted = '"${table.replaceAll('"', '""')}"';
      int? count;
      try {
        final c = db.select('SELECT count(*) FROM $quoted');
        count = c.rows.first.first as int?;
      } on Object {
        count = null;
      }
      final rs = db.select('SELECT * FROM $quoted LIMIT ${kSqliteRowCap + 1}');
      final rows = <List<String>>[
        rs.columnNames,
        for (final r in rs.rows.take(kSqliteRowCap))
          [for (final v in r) _cell(v)],
      ];
      sheets.add(
        SheetData(
          table,
          rows,
          totalRows: count,
          truncated: rs.rows.length > kSqliteRowCap,
        ),
      );
    }
    return SheetBook(sheets, headerRow: true);
  } finally {
    db?.close();
    sqlite.unregisterVirtualFileSystem(vfs);
    vfs.fileData.clear();
  }
}

class SqliteView extends StatelessWidget {
  const SqliteView({super.key, required this.bytes, required this.onError});
  final Uint8List bytes;
  final WidgetBuilder onError;

  @override
  Widget build(BuildContext context) => PreviewLoader<SheetBook>(
    load: () => readSqlite(bytes),
    onError: (c, _) => onError(c),
    builder: (c, book) => book.sheets.isEmpty
        ? Center(child: Text(t('preview_no_tables')))
        : SpreadsheetView(book: book, rowCap: kSqliteRowCap),
  );
}
