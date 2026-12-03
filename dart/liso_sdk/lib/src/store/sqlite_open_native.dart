// SPDX-License-Identifier: Apache-2.0
import 'package:sqlite3/common.dart';
import 'package:sqlite3/sqlite3.dart';

/// Opens [path] (or an in-memory database for `:memory:`) with the native sqlite3 library.
CommonDatabase openNativeDatabase(String path) =>
    path == ':memory:' ? sqlite3.openInMemory() : sqlite3.open(path);
