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

  test('pages are no-cache and no-transform (no edge-injected scripts)', () {
    // The first rule ("/*") covers index.html, deep links (served index.html) and scripts.
    final lines = File('web/_headers').readAsLinesSync();
    final start = lines.indexOf('/*');
    expect(start, greaterThanOrEqualTo(0));
    final block = lines
        .skip(start + 1)
        .takeWhile((l) => l.startsWith('  '))
        .map((l) => l.trim());
    final cc = block.firstWhere((l) => l.startsWith('Cache-Control:'));
    final directives = cc
        .substring('Cache-Control:'.length)
        .split(',')
        .map((d) => d.trim())
        .toSet();
    expect(directives, containsAll(['no-cache', 'no-transform']));
    expect(block, contains(startsWith('Content-Security-Policy:')));
  });
}
