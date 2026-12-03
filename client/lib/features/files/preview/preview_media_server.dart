// SPDX-License-Identifier: AGPL-3.0-only
// A one-file HTTP server on the loopback interface that hands decrypted media bytes to the
// platform player (AVPlayer, ExoPlayer) straight from memory, so plaintext never touches disk
// (docs/PLAN.md: "previews decrypt to RAM; no temp files").
//
//  * Bound to 127.0.0.1 on a random port; nothing outside the device can reach it.
//  * Serves exactly one path, `/<64 hex token>[.<ext>]`, where the token is 32 bytes from
//    Random.secure(), so another app on the device cannot guess the URL. Every other path,
//    a Host other than 127.0.0.1, or a method other than GET/HEAD is refused.
//  * Supports single byte ranges (206/416), which players use to seek and probe.
//  * `Cache-Control: no-store` so no HTTP cache keeps a copy.
//  * [stop] closes the socket and drops the reference to the bytes. The player widget stops it
//    when the preview closes, and the vault-lock listener stops every live server.
//
// dart:io only: never imported on the web, where the player uses an in-memory blob: URL.
import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

class LoopbackMediaServer {
  LoopbackMediaServer._(this._server, this._bytes, this._path, this.mime);

  HttpServer? _server;
  Uint8List? _bytes;
  final String _path;
  final String mime;

  static final Set<LoopbackMediaServer> _live = {};

  /// Number of servers still running (tests and diagnostics).
  static int get liveCount => _live.length;

  /// Starts a server for [bytes]. [ext] (letters and digits only) is appended to the URL path
  /// because some players pick a demuxer from it; the file name never appears.
  static Future<LoopbackMediaServer> start(
    Uint8List bytes, {
    required String mime,
    String ext = '',
  }) async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.autoCompress = false;
    server.serverHeader = null;
    server.idleTimeout = const Duration(seconds: 30);
    server.defaultResponseHeaders.clear();
    final cleanExt = ext.toLowerCase().replaceAll(RegExp('[^a-z0-9]'), '');
    final path = '/${_token()}${cleanExt.isEmpty ? '' : '.$cleanExt'}';
    final s = LoopbackMediaServer._(server, bytes, path, mime);
    _live.add(s);
    server.listen(s._handle, onError: (_) {}, cancelOnError: false);
    return s;
  }

  /// Stops every running server (vault lock). Never throws.
  static Future<void> stopAll() async {
    for (final s in _live.toList()) {
      await s.stop();
    }
  }

  static String _token() {
    final r = Random.secure();
    return List.generate(
      32,
      (_) => r.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
  }

  bool get isRunning => _server != null;

  /// `http://127.0.0.1:<port>/<token>.<ext>`.
  Uri get uri {
    final server = _server;
    if (server == null) throw StateError('stopped');
    return Uri.parse('http://127.0.0.1:${server.port}$_path');
  }

  /// Closes the socket (dropping open connections) and releases the bytes.
  Future<void> stop() async {
    _live.remove(this);
    final server = _server;
    _server = null;
    _bytes = null;
    try {
      await server?.close(force: true);
    } on Object {
      // already closed
    }
  }

  static bool _hostOk(String? host) {
    if (host == null) return false;
    final h = host.trim().toLowerCase();
    return h == '127.0.0.1' || h.startsWith('127.0.0.1:');
  }

  Future<void> _handle(HttpRequest req) async {
    final res = req.response;
    try {
      res.headers.set(HttpHeaders.cacheControlHeader, 'no-store');
      final bytes = _bytes;
      final method = req.method;
      if (bytes == null) {
        res.statusCode = HttpStatus.serviceUnavailable;
      } else if (!_hostOk(req.headers.value(HttpHeaders.hostHeader))) {
        res.statusCode = HttpStatus.forbidden;
      } else if (req.uri.path != _path || req.uri.hasQuery) {
        res.statusCode = HttpStatus.notFound;
      } else if (method != 'GET' && method != 'HEAD') {
        res.statusCode = HttpStatus.methodNotAllowed;
        res.headers.set(HttpHeaders.allowHeader, 'GET, HEAD');
      } else {
        _serve(req, res, bytes, head: method == 'HEAD');
      }
    } on Object {
      res.statusCode = HttpStatus.internalServerError;
    }
    try {
      await res.close();
    } on Object {
      // the player dropped the connection (seek, close); nothing to do
    }
  }

  void _serve(
    HttpRequest req,
    HttpResponse res,
    Uint8List bytes, {
    required bool head,
  }) {
    final len = bytes.length;
    res.headers.set(HttpHeaders.contentTypeHeader, mime);
    res.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
    final range = parseByteRange(
      req.headers.value(HttpHeaders.rangeHeader),
      len,
    );
    int start = 0;
    int end = len - 1;
    if (range == null) {
      res.statusCode = HttpStatus.ok;
    } else if (range.unsatisfiable) {
      res.statusCode = HttpStatus.requestedRangeNotSatisfiable;
      res.headers.set(HttpHeaders.contentRangeHeader, 'bytes */$len');
      res.contentLength = 0;
      return;
    } else {
      start = range.start;
      end = range.end;
      res.statusCode = HttpStatus.partialContent;
      res.headers.set(HttpHeaders.contentRangeHeader, 'bytes $start-$end/$len');
    }
    final count = len == 0 ? 0 : end - start + 1;
    res.contentLength = count;
    if (!head && count > 0) {
      res.add(Uint8List.sublistView(bytes, start, end + 1));
    }
  }
}

/// A parsed `Range` header. [unsatisfiable] means answer 416.
class ByteRange {
  const ByteRange(this.start, this.end) : unsatisfiable = false;
  const ByteRange.unsatisfiable() : start = 0, end = -1, unsatisfiable = true;
  final int start;
  final int end;
  final bool unsatisfiable;
}

/// Parses a single `bytes=` range against a body of [length] bytes. Returns null to serve the
/// whole body (no header, a malformed header, another unit, or several ranges, all of which
/// RFC 9110 lets a server ignore).
ByteRange? parseByteRange(String? header, int length) {
  if (header == null) return null;
  final h = header.trim();
  if (!h.toLowerCase().startsWith('bytes=')) return null;
  final spec = h.substring(6).trim();
  if (spec.contains(',')) return null;
  final m = RegExp(r'^(\d*)-(\d*)$').firstMatch(spec);
  if (m == null) return null;
  final a = m.group(1)!;
  final b = m.group(2)!;
  if (a.isEmpty && b.isEmpty) return null;
  if (a.isEmpty) {
    final suffix = int.tryParse(b);
    if (suffix == null) return null;
    if (suffix == 0 || length == 0) return const ByteRange.unsatisfiable();
    return ByteRange(max(0, length - suffix), length - 1);
  }
  final start = int.tryParse(a);
  if (start == null) return null;
  if (start >= length) return const ByteRange.unsatisfiable();
  var end = b.isEmpty ? length - 1 : (int.tryParse(b) ?? -1);
  if (end < 0) return null;
  if (end < start) return null;
  if (end >= length) end = length - 1;
  return ByteRange(start, end);
}
