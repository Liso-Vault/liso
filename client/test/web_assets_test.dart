// SPDX-License-Identifier: AGPL-3.0-only
@TestOn('vm')
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:liso/core/web/web_assets.dart';

void main() {
  test('web runtime files exist and match pubspec.lock and index.html', () {
    expect(
      File('web/$kSodiumJs').existsSync(),
      isTrue,
      reason: 'run tool/fetch_web_assets.sh',
    );
    expect(
      File('web/$kSqliteWasm').existsSync(),
      isTrue,
      reason: 'run tool/fetch_web_assets.sh',
    );
    final lock = File('pubspec.lock').readAsStringSync();
    final m = RegExp(r'\n  sqlite3:\n(?:    .*\n)*?    version: "([^"]+)"')
        .firstMatch(lock);
    expect(kSqliteWasm, 'sqlite3-${m!.group(1)}.wasm');
    expect(
      File('web/index.html').readAsStringSync(),
      contains('src="$kSodiumJs"'),
    );
    expect(File('web/_headers').existsSync(), isTrue);
  });
}
