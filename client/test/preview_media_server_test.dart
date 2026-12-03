// SPDX-License-Identifier: AGPL-3.0-only
@TestOn('vm')
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:liso/features/files/preview/preview_media_server.dart';

Future<(int, Map<String, String>, List<int>)> _req(
  Uri uri, {
  String method = 'GET',
  String? range,
  String? host,
}) async {
  final client = HttpClient();
  try {
    final req = await client.openUrl(method, uri);
    if (range != null) req.headers.set(HttpHeaders.rangeHeader, range);
    if (host != null) req.headers.host = host;
    final res = await req.close();
    final body = <int>[];
    await res.forEach(body.addAll);
    final headers = <String, String>{};
    res.headers.forEach((k, v) => headers[k] = v.join(','));
    return (res.statusCode, headers, body);
  } finally {
    client.close(force: true);
  }
}

void main() {
  final bytes = Uint8List.fromList(List.generate(1000, (i) => i % 256));

  test('serves the whole body with no-store and the right type', () async {
    final s = await LoopbackMediaServer.start(
      bytes,
      mime: 'video/mp4',
      ext: 'mp4',
    );
    addTearDown(s.stop);
    expect(s.uri.host, '127.0.0.1');
    expect(s.uri.path, matches(RegExp(r'^/[0-9a-f]{64}\.mp4$')));
    final (code, h, body) = await _req(s.uri);
    expect(code, 200);
    expect(h['content-type'], 'video/mp4');
    expect(h['cache-control'], 'no-store');
    expect(h['accept-ranges'], 'bytes');
    expect(body, bytes);
  });

  test('answers byte ranges with 206 and 416', () async {
    final s = await LoopbackMediaServer.start(bytes, mime: 'audio/mpeg');
    addTearDown(s.stop);
    var (code, h, body) = await _req(s.uri, range: 'bytes=10-19');
    expect(code, 206);
    expect(h['content-range'], 'bytes 10-19/1000');
    expect(body, bytes.sublist(10, 20));

    (code, h, body) = await _req(s.uri, range: 'bytes=990-');
    expect(code, 206);
    expect(body, bytes.sublist(990));

    (code, h, body) = await _req(s.uri, range: 'bytes=-5');
    expect(code, 206);
    expect(h['content-range'], 'bytes 995-999/1000');
    expect(body, bytes.sublist(995));

    (code, h, body) = await _req(s.uri, range: 'bytes=0-5000');
    expect(code, 206);
    expect(body.length, 1000);

    (code, h, body) = await _req(s.uri, range: 'bytes=1000-');
    expect(code, 416);
    expect(h['content-range'], 'bytes */1000');

    (code, h, body) = await _req(s.uri, method: 'HEAD');
    expect(code, 200);
    expect(h['content-length'], '1000');
    expect(body, isEmpty);
  });

  test('refuses wrong tokens, hosts and methods', () async {
    final s = await LoopbackMediaServer.start(
      bytes,
      mime: 'video/mp4',
      ext: 'mp4',
    );
    addTearDown(s.stop);
    final wrong = s.uri.replace(path: '/${'0' * 64}.mp4');
    expect((await _req(wrong)).$1, 404);
    expect((await _req(s.uri.replace(path: '/'))).$1, 404);
    expect((await _req(s.uri.replace(query: 'x=1'))).$1, 404);
    expect((await _req(s.uri, host: 'evil.example')).$1, 403);
    expect((await _req(s.uri, method: 'POST')).$1, 405);
  });

  test('stops after close and on stopAll', () async {
    final a = await LoopbackMediaServer.start(bytes, mime: 'video/mp4');
    final uri = a.uri;
    await a.stop();
    expect(a.isRunning, isFalse);
    expect(() => a.uri, throwsStateError);
    await expectLater(_req(uri), throwsA(isA<SocketException>()));

    final b = await LoopbackMediaServer.start(bytes, mime: 'video/mp4');
    final c = await LoopbackMediaServer.start(bytes, mime: 'video/mp4');
    expect(LoopbackMediaServer.liveCount, 2);
    final bUri = b.uri;
    await LoopbackMediaServer.stopAll();
    expect(LoopbackMediaServer.liveCount, 0);
    expect(b.isRunning || c.isRunning, isFalse);
    await expectLater(_req(bUri), throwsA(isA<SocketException>()));
  });

  test('parseByteRange ignores what RFC 9110 lets a server ignore', () {
    expect(parseByteRange(null, 10), isNull);
    expect(parseByteRange('items=0-1', 10), isNull);
    expect(parseByteRange('bytes=0-1,4-5', 10), isNull);
    expect(parseByteRange('bytes=5-2', 10), isNull);
    expect(parseByteRange('bytes=-0', 10)!.unsatisfiable, isTrue);
    final r = parseByteRange('bytes=2-4', 10)!;
    expect((r.start, r.end), (2, 4));
  });
}
