// SPDX-License-Identifier: Apache-2.0
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:liso_crypto/liso_crypto.dart' as cr;

/// Request checks shared by `liso serve` and `liso mcp --http` (local HTTP servers):
///
/// - **Host header** must name the address the server listens on (`127.0.0.1:<port>`,
///   `localhost:<port>`, `[::1]:<port>`, or the configured host), which defeats DNS rebinding
///   (a page on `evil.example` that resolves to 127.0.0.1 still sends `Host: evil.example`).
/// - **Origin**: requests from web pages (an `Origin` header) are refused unless the origin is
///   listed with `--allow-origin`. Browsers always send `Origin` on cross-site `fetch`.
/// - **Bearer token**: `Authorization: Bearer <agent token>`, compared in constant time.
class LocalHttpGuard {
  LocalHttpGuard({
    required this.token,
    required this.port,
    Iterable<String> hosts = const [],
    this.allowedOrigins = const {},
  }) : hosts = {
         '127.0.0.1',
         'localhost',
         '[::1]',
         ...hosts.map(
           (h) => h.contains(':') && !h.startsWith('[')
               ? '[${h.toLowerCase()}]'
               : h.toLowerCase(),
         ),
       };

  final String token;

  /// The listening port (set after binding when the OS picked it).
  int port;
  final Set<String> hosts;
  final Set<String> allowedOrigins;

  /// Returns `(status, code, message)` when [r] must be refused, else null.
  (int, String, String)? check(HttpRequest r) {
    final host = r.headers.value(HttpHeaders.hostHeader)?.toLowerCase();
    if (host == null ||
        !hosts.any((h) => host == '$h:$port' || (port == 80 && host == h))) {
      return (
        HttpStatus.misdirectedRequest,
        'bad_host',
        'the Host header does not name this local server',
      );
    }
    final origin = r.headers.value('origin');
    if (origin != null && !allowedOrigins.contains(origin)) {
      return (
        HttpStatus.forbidden,
        'bad_origin',
        'requests from web pages are not accepted',
      );
    }
    final auth = r.headers.value(HttpHeaders.authorizationHeader) ?? '';
    final m = RegExp(
      r'^Bearer\s+(\S+)$',
      caseSensitive: false,
    ).firstMatch(auth.trim());
    if (m == null || !constantTimeEquals(m.group(1)!, token)) {
      return (
        HttpStatus.unauthorized,
        'unauthorized',
        'a valid "Authorization: Bearer <agent token>" header is required',
      );
    }
    return null;
  }

  static bool constantTimeEquals(String a, String b) =>
      cr.bytesEqual(cr.sha256(cr.utf8Bytes(a)), cr.sha256(cr.utf8Bytes(b)));
}

/// Whether [host] is a loopback name or address.
bool isLoopbackHost(String host) {
  final h = host.toLowerCase();
  if (h == 'localhost') return true;
  final a = InternetAddress.tryParse(h.replaceAll(RegExp(r'^\[|\]$'), ''));
  return a != null && a.isLoopback;
}

/// Reads a request body up to [max] bytes; null when it is larger.
Future<List<int>?> readBody(HttpRequest r, {int max = 4 * 1024 * 1024}) async {
  final b = BytesBuilder(copy: false);
  await for (final chunk in r) {
    if (b.length + chunk.length > max) return null;
    b.add(chunk);
  }
  return b.takeBytes();
}

/// Writes a JSON response.
Future<void> writeJson(
  HttpRequest r,
  int status,
  Object? body, {
  Map<String, String> headers = const {},
}) async {
  final res = r.response
    ..statusCode = status
    ..headers.contentType = ContentType.json
    ..headers.set('cache-control', 'no-store')
    ..headers.set('x-content-type-options', 'nosniff');
  headers.forEach(res.headers.set);
  res.write(jsonEncode(body));
  await res.close();
}
