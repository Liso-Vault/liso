// SPDX-License-Identifier: AGPL-3.0-only
import 'package:sqlite3/common.dart';
import 'package:sqlite3/sqlite3.dart' as ffi;

Future<CommonSqlite3> loadSqlite() async => ffi.sqlite3;
