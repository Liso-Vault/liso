// SPDX-License-Identifier: Apache-2.0
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../local_http.dart';
import '../mcp/tool_definitions.dart';
import '../mcp/tools.dart';

/// One REST route: method, path pattern (`{id}` captures a segment) and the tool it calls.
class RestRoute {
  const RestRoute(
    this.method,
    this.pattern,
    this.tool, {
    this.idArg,
    this.body = false,
    this.extra = const {},
  });
  final String method;
  final String pattern;
  final String tool;

  /// The tool argument the `{id}` segment fills.
  final String? idArg;

  /// Whether the JSON body holds the arguments.
  final bool body;

  /// Fixed arguments.
  final Map<String, Object?> extra;
}

/// `liso serve` routes (documented in README.md, "liso serve").
const List<RestRoute> restRoutes = [
  RestRoute('GET', '/status', 'status'),
  RestRoute('POST', '/sync', 'sync'),
  RestRoute('GET', '/generate', 'generate_password'),
  RestRoute('GET', '/health', 'health_report'),
  RestRoute('GET', '/list/items', 'list_items'),
  RestRoute('GET', '/list/trash', 'list_items', extra: {'trash': true}),
  RestRoute('GET', '/list/folders', 'list_folders'),
  RestRoute('GET', '/list/vaults', 'list_vaults'),
  RestRoute('GET', '/list/templates', 'list_templates'),
  RestRoute('GET', '/list/files', 'list_files'),
  RestRoute('GET', '/list/members', 'list_members'),
  RestRoute('GET', '/list/devices', 'list_devices'),
  RestRoute('GET', '/list/tags', 'list_tags'),
  RestRoute('GET', '/list/ssh-keys', 'list_ssh_keys'),
  RestRoute('GET', '/list/contacts', 'list_contacts'),
  RestRoute('GET', '/list/packs', 'list_packs'),
  RestRoute('POST', '/pack/check', 'check_pack', body: true),
  RestRoute('GET', '/object/item/{id}', 'get_item', idArg: 'item'),
  RestRoute('GET', '/object/item/{id}/history', 'list_item_history', idArg: 'item'),
  RestRoute(
    'POST',
    '/restore/item/{id}/history',
    'restore_item_version',
    idArg: 'item',
    body: true,
  ),
  RestRoute('GET', '/object/secret/{id}', 'get_secret', idArg: 'item'),
  RestRoute('GET', '/object/totp/{id}', 'get_totp', idArg: 'item'),
  RestRoute('GET', '/object/exposed/{id}', 'check_breach', idArg: 'item'),
  RestRoute('GET', '/object/template/{id}', 'get_template', idArg: 'template'),
  RestRoute('GET', '/object/file/{id}', 'get_file', idArg: 'file'),
  RestRoute('POST', '/object/item', 'create_item', body: true),
  RestRoute(
    'PUT',
    '/object/item/{id}',
    'update_item',
    idArg: 'item',
    body: true,
  ),
  RestRoute('DELETE', '/object/item/{id}', 'trash_item', idArg: 'item'),
  RestRoute(
    'DELETE',
    '/object/item/{id}/permanent',
    'delete_item_permanently',
    idArg: 'item',
  ),
  RestRoute('POST', '/restore/item/{id}', 'restore_item', idArg: 'item'),
  RestRoute('POST', '/move/item/{id}', 'move_item', idArg: 'item', body: true),
  RestRoute('POST', '/object/folder', 'create_folder', body: true),
  RestRoute(
    'PUT',
    '/object/folder/{id}',
    'rename_folder',
    idArg: 'folder',
    body: true,
  ),
  RestRoute('DELETE', '/object/folder/{id}', 'delete_folder', idArg: 'folder'),
  RestRoute('POST', '/object/file', 'upload_file', body: true),
  RestRoute('POST', '/attach/file', 'attach_file', body: true),
  RestRoute('POST', '/detach/file', 'detach_file', body: true),
  RestRoute(
    'PUT',
    '/object/file/{id}',
    'rename_file',
    idArg: 'file',
    body: true,
  ),
  RestRoute('POST', '/move/file/{id}', 'move_file', idArg: 'file', body: true),
  RestRoute('DELETE', '/object/file/{id}', 'delete_file', idArg: 'file'),
  RestRoute('POST', '/object/member', 'invite_member', body: true),
  RestRoute(
    'PUT',
    '/object/member/{id}',
    'change_role',
    idArg: 'account_id',
    body: true,
  ),
  RestRoute(
    'DELETE',
    '/object/member/{id}',
    'remove_member',
    idArg: 'account_id',
  ),
  RestRoute('POST', '/run', 'run_with_secrets', body: true),
  RestRoute('POST', '/http', 'http_with_secrets', body: true),
  RestRoute('POST', '/inject', 'inject_secrets', body: true),
  RestRoute('POST', '/sign', 'sign_data', body: true),
  RestRoute('POST', '/verify', 'verify_signature', body: true),
  RestRoute('GET', '/alias/status', 'email_alias_status'),
  RestRoute('POST', '/alias', 'create_email_alias', body: true),
  RestRoute('POST', '/cipher/encrypt', 'encrypt_text', body: true),
  RestRoute('POST', '/cipher/decrypt', 'decrypt_text', body: true),
];

/// HTTP status for a tool error code.
int statusFor(String code) => switch (code) {
  'invalid_arguments' ||
  'field_not_found' ||
  'empty' ||
  'too_large' ||
  'exists' => HttpStatus.badRequest,
  'scope_denied' || 'approval_denied' || 'blocked' => HttpStatus.forbidden,
  'not_found' || 'unknown_tool' => HttpStatus.notFound,
  'ambiguous' => HttpStatus.conflict,
  'premium_required' => HttpStatus.paymentRequired,
  'locked' || 'expired' => HttpStatus.locked,
  'unsupported' => HttpStatus.notImplemented,
  'network' => HttpStatus.badGateway,
  _ => HttpStatus.internalServerError,
};

/// `liso serve`: a local REST API over [AgentTools], like `bw serve` but with the agent profile's
/// scope, permissions, approval mode, hard blocks and audit log. Responses are
/// `{"success": true, "data": ...}` or `{"success": false, "error": {"code", "message", "details"}}`.
/// `POST /tools/<name>` calls any tool with a JSON body; `GET /tools` lists them.
class LisoRestServer {
  LisoRestServer({required this.tools, required this.guard, this.log});

  final AgentTools tools;
  final LocalHttpGuard guard;
  final StringSink? log;
  HttpServer? _http;

  Future<HttpServer> bind(InternetAddress address, int port) async {
    final h = _http = await HttpServer.bind(address, port);
    tools.audit.append('server_start', {
      'profile': tools.profile.name,
      'pid': pid,
      'transport': 'serve',
      'unlocked': tools.unlocked,
    });
    h.listen(
      (r) => unawaited(
        _handle(r).catchError((Object e) {
          log?.writeln('liso serve: request failed (${e.runtimeType})');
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
    tools.audit.append('server_stop', {
      'profile': tools.profile.name,
      'transport': 'serve',
    });
  }

  static Map<String, Object?> _fail(
    String code,
    String message, [
    Object? details,
  ]) => {
    'success': false,
    'error': {'code': code, 'message': message, 'details': ?details},
  };

  /// Query parameters as tool arguments (`true`/`false` and numbers converted).
  static Map<String, Object?> _query(Map<String, List<String>> q) {
    Object? conv(String k, String v) {
      if (k == 'items') return v.split(',').where((x) => x.isNotEmpty).toList();
      if (v == 'true') return true;
      if (v == 'false') return false;
      if (const {
        'limit',
        'offset',
        'length',
        'words',
        'timeout_seconds',
      }.contains(k)) {
        return int.tryParse(v) ?? v;
      }
      return v;
    }

    return {
      for (final e in q.entries)
        if (e.value.isNotEmpty) e.key: conv(e.key, e.value.last),
    };
  }

  Future<void> _handle(HttpRequest r) async {
    final bad = guard.check(r);
    if (bad != null) {
      tools.audit.append('http_refused', {
        'reason': bad.$2,
        'transport': 'serve',
      });
      return writeJson(
        r,
        bad.$1,
        _fail(bad.$2, bad.$3),
        headers: {
          if (bad.$1 == HttpStatus.unauthorized)
            'www-authenticate': 'Bearer realm="liso"',
        },
      );
    }
    final path = r.uri.path.length > 1 && r.uri.path.endsWith('/')
        ? r.uri.path.substring(0, r.uri.path.length - 1)
        : r.uri.path;
    if (r.method == 'GET' && path == '/tools') {
      return writeJson(r, HttpStatus.ok, {
        'success': true,
        'data': {'tools': toolDefinitions},
      });
    }
    String? tool;
    final args = <String, Object?>{};
    var wantsBody = false;
    String? idKey;
    if (path.startsWith('/tools/') && r.method == 'POST') {
      tool = Uri.decodeComponent(path.substring(7));
      wantsBody = true;
    } else {
      for (final route in restRoutes) {
        if (route.method != r.method) continue;
        final id = _match(route.pattern, path);
        if (id == null) continue;
        tool = route.tool;
        args.addAll(route.extra);
        if (route.idArg != null) args[idKey = route.idArg!] = id;
        wantsBody = route.body;
        break;
      }
    }
    if (tool == null) {
      return writeJson(
        r,
        HttpStatus.notFound,
        _fail('not_found', 'no such endpoint (see README: liso serve)'),
      );
    }
    if (!AgentTools.toolNames.contains(tool)) {
      return writeJson(
        r,
        HttpStatus.notFound,
        _fail('unknown_tool', 'unknown tool'),
      );
    }
    // query parameters fill in arguments (the path id wins)
    for (final e in _query(r.uri.queryParametersAll).entries) {
      args.putIfAbsent(e.key, () => e.value);
    }
    if (tool == 'trash_item' && args['permanent'] == true) {
      tool = 'delete_item_permanently';
      args.remove('permanent');
    }
    if (wantsBody) {
      final body = await readBody(r);
      if (body == null) {
        return writeJson(
          r,
          HttpStatus.requestEntityTooLarge,
          _fail('too_large', 'request too large'),
        );
      }
      if (body.isNotEmpty) {
        Object? j;
        try {
          j = jsonDecode(utf8.decode(body));
        } on FormatException {
          return writeJson(
            r,
            HttpStatus.badRequest,
            _fail('invalid_arguments', 'the body is not JSON'),
          );
        }
        if (j is! Map<String, Object?>) {
          return writeJson(
            r,
            HttpStatus.badRequest,
            _fail('invalid_arguments', 'the body must be a JSON object'),
          );
        }
        for (final e in j.entries) {
          if (e.key != idKey) args[e.key] = e.value;
        }
      }
    } else {
      await r.drain<void>();
    }
    final ua = r.headers.value(HttpHeaders.userAgentHeader);
    final o = await tools.call(
      tool,
      args,
      clientName: ua == null ? 'liso serve client' : 'liso serve client ($ua)',
    );
    if (o.ok) {
      return writeJson(r, HttpStatus.ok, {'success': true, 'data': o.result});
    }
    return writeJson(
      r,
      statusFor(o.code!),
      _fail(o.code!, o.message!, o.details),
    );
  }

  /// Returns the `{id}` segment (or '' for patterns without one) when [path] fits [pattern].
  static String? _match(String pattern, String path) {
    final ps = pattern.split('/');
    final xs = path.split('/');
    if (ps.length != xs.length) return null;
    String id = '';
    for (var i = 0; i < ps.length; i++) {
      if (ps[i] == '{id}') {
        if (xs[i].isEmpty) return null;
        id = Uri.decodeComponent(xs[i]);
      } else if (ps[i] != xs[i]) {
        return null;
      }
    }
    return id;
  }
}
