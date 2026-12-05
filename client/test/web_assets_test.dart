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

  test('web loading screen, version display, and Wasm bootstrap are wired', () {
    final html = File('web/index.html').readAsStringSync();
    expect(html, contains('id="splash"'));
    expect(html, contains('id="splash-logo"'));
    expect(html, contains('id="boot-version"'));
    expect(html, contains('<script src="boot.js"></script>'));
    expect(
      html.indexOf('src="boot.js"'),
      lessThan(html.indexOf('src="flutter_bootstrap.js"')),
      reason: 'boot.js must run before flutter_bootstrap.js to observe startup fetches',
    );
    // Strict CSP forbids inline executable scripts (application/ld+json is data, not JS).
    expect(
      RegExp(r'<script(?![^>]*(?:src=|type="application/ld\+json"))').hasMatch(html),
      isFalse,
      reason: 'web/index.html must not contain inline JS scripts',
    );

    final bootJs = File('web/boot.js').readAsStringSync();
    expect(bootJs, contains('window.lisoBoot'));
    expect(bootJs, contains('version.json'));
    expect(bootJs, contains('flutter-first-frame'));

    final bootstrap = File('web/flutter_bootstrap.js').readAsStringSync();
    expect(bootstrap, contains('/* liso-boot-files */'));
    expect(bootstrap, contains('wasmAllowList: { blink: true, gecko: true, webkit: true }'));
    expect(bootstrap, contains('canvasKitBaseUrl: "canvaskit/"'));
    expect(bootstrap, contains('fontFallbackBaseUrl: "fallback-fonts/"'));
    expect(bootstrap, contains('boot.step("engine")'));
    expect(bootstrap, contains('boot.step("app")'));

    // Web Push worker for agent approvals (packages/liso_push): same-origin, allowed by the CSP,
    // shows only generic text and never caches or intercepts fetches.
    final pushSw = File('web/push_sw.js').readAsStringSync();
    expect(pushSw, contains("addEventListener('push'"));
    expect(pushSw, contains("addEventListener('notificationclick'"));
    expect(pushSw, contains('liso_push='));
    expect(pushSw, isNot(contains("addEventListener('fetch'")));
    final headers = File('web/_headers').readAsStringSync();
    expect(headers, contains("worker-src 'self'"));

    final manifest = File('web/manifest.json').readAsStringSync();
    expect(manifest, contains('"name": "Liso"'));
    expect(manifest, isNot(contains('A new Flutter project')));
  });
}
