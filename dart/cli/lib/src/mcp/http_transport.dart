// SPDX-License-Identifier: Apache-2.0
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:liso_crypto/liso_crypto.dart' as cr;

import '../local_http.dart';
import 'server.dart';

/// The MCP Streamable HTTP transport for local clients (`liso mcp --http`).
///
/// - One endpoint, `/mcp`. `POST` carries one JSON-RPC message (or a batch); responses come
///   back as `application/json` (no server-to-client stream, so no elicitation over HTTP).
///   Notifications and responses get `202 Accepted`. `GET` returns 405, `DELETE` ends the
///   session.
/// - `initialize` creates a session; its id comes back in `Mcp-Session-Id` and every later
///   request must send it (unknown or ended ids get 404, so the client starts over).
/// - Every request passes [LocalHttpGuard]: Host check (DNS rebinding), no browser origins, and
///   `Authorization: Bearer <agent token>`.
class McpHttpTransport {
  McpHttpTransport({required this.server, required this.guard, this.log});

  final LisoMcpServer server;
  final LocalHttpGuard guard;
  final StringSink? log;
  final Map<String, McpSession> _sessions = {};
  HttpServer? _http;

  static const String path = '/mcp';

  /// Binds to [address]:[port] (0 picks a free port) and serves until [close].
  Future<HttpServer> bind(InternetAddress address, int port) async {
    final h = _http = await HttpServer.bind(address, port);
    server.audit.append('server_start', {
      'profile': server.profile.name,
      'pid': pid,
      'transport': 'http',
      'unlocked': server.tools.unlocked,
    });
    h.listen(
      (r) => unawaited(
        _handle(r).catchError((Object e) {
          log?.writeln('liso mcp --http: request failed (${e.runtimeType})');
          try {
            r.response.statusCode = HttpStatus.internalServerError;
            unawaited(r.response.close());
          } on Object {
            // already answered
          }
        }),
      ),
    );
    return h;
  }

  Future<void> close() async {
    await _http?.close(force: true);
    server.audit.append('server_stop', {
      'profile': server.profile.name,
      'transport': 'http',
    });
  }

  Map<String, Object?> _err(String code, String message) => {
    'error': {'code': code, 'message': message},
  };

  Future<void> _handle(HttpRequest r) async {
    final bad = guard.check(r);
    if (bad != null) {
      server.audit.append('http_refused', {
        'reason': bad.$2,
        'transport': 'http',
      });
      return writeJson(
        r,
        bad.$1,
        _err(bad.$2, bad.$3),
        headers: {
          if (bad.$1 == HttpStatus.unauthorized)
            'www-authenticate': 'Bearer realm="liso"',
        },
      );
    }
    if (r.uri.path != path) {
      return writeJson(
        r,
        HttpStatus.notFound,
        _err('not_found', 'the MCP endpoint is $path'),
      );
    }
    final sid = r.headers.value('mcp-session-id');
    switch (r.method) {
      case 'GET':
        return writeJson(
          r,
          HttpStatus.methodNotAllowed,
          _err('method_not_allowed', 'no server-to-client stream'),
          headers: {'allow': 'POST, DELETE'},
        );
      case 'DELETE':
        if (sid == null || _sessions.remove(sid) == null) {
          return writeJson(
            r,
            HttpStatus.notFound,
            _err('unknown_session', 'unknown session'),
          );
        }
        r.response.statusCode = HttpStatus.noContent;
        return r.response.close();
      case 'POST':
        break;
      default:
        return writeJson(
          r,
          HttpStatus.methodNotAllowed,
          _err('method_not_allowed', 'use POST'),
        );
    }
    final ct = r.headers.contentType?.mimeType;
    if (ct != 'application/json') {
      return writeJson(
        r,
        HttpStatus.unsupportedMediaType,
        _err('unsupported_media_type', 'send application/json'),
      );
    }
    final body = await readBody(r);
    if (body == null) {
      return writeJson(
        r,
        HttpStatus.requestEntityTooLarge,
        _err('too_large', 'request too large'),
      );
    }
    Object? msg;
    try {
      msg = jsonDecode(utf8.decode(body));
    } on FormatException {
      return writeJson(r, HttpStatus.badRequest, LisoMcpServer.parseError);
    }
    final batch = msg is List ? msg : [msg];
    final isInit = batch.any((m) => m is Map && m['method'] == 'initialize');
    McpSession session;
    String? newId;
    if (isInit) {
      if (batch.length != 1) {
        return writeJson(
          r,
          HttpStatus.badRequest,
          _err('invalid_request', 'initialize must be sent alone'),
        );
      }
      session = McpSession();
      newId = cr.toBase64Url(cr.randomBytes(24));
      _sessions[newId] = session;
    } else {
      if (sid == null) {
        return writeJson(
          r,
          HttpStatus.badRequest,
          _err('missing_session', 'send the Mcp-Session-Id header'),
        );
      }
      final known = _sessions[sid];
      if (known == null) {
        return writeJson(
          r,
          HttpStatus.notFound,
          _err('unknown_session', 'unknown or ended session; initialize again'),
        );
      }
      session = known;
    }
    final out = <Map<String, Object?>>[];
    for (final m in batch) {
      final res = await server.handleMessage(m, session);
      if (res != null) out.add(res);
    }
    final headers = {'mcp-session-id': ?newId};
    if (out.isEmpty) {
      r.response.statusCode = HttpStatus.accepted;
      headers.forEach(r.response.headers.set);
      return r.response.close();
    }
    return writeJson(
      r,
      HttpStatus.ok,
      msg is List ? out : out.single,
      headers: headers,
    );
  }
}
