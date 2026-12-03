// SPDX-License-Identifier: Apache-2.0
import 'dart:async';
import 'dart:io';

import '../command.dart';
import '../config.dart';
import '../local_http.dart';
import '../mcp/approval.dart';
import '../mcp/audit.dart';
import '../mcp/tools.dart';
import '../output.dart';
import '../plan.dart';
import '../serve/rest.dart';
import 'agent_runtime.dart';
import 'mcp.dart';

/// `liso serve`: a local REST API (like `bw serve`) on the same engine as `liso mcp`.
class ServeCommand extends LisoCommand {
  ServeCommand() {
    argParser
      ..addOption(
        'port',
        defaultsTo: '8087',
        help: 'Port (0 picks a free one).',
      )
      ..addOption(
        'hostname',
        defaultsTo: '127.0.0.1',
        help: 'Address to bind (loopback only unless --allow-remote).',
      )
      ..addFlag(
        'allow-remote',
        negatable: false,
        help: 'Allow a non-loopback --hostname (not recommended: plain HTTP).',
      )
      ..addMultiOption(
        'allow-origin',
        help: 'Accept requests from this web origin (default: none).',
        valueHelp: 'ORIGIN',
      )
      ..addOption(
        'profile',
        help: 'Agent profile (default: the profile the agent token was made for).',
      )
      ..addOption(
        'token-file',
        help: 'Read the agent token from this file (default: \$LISO_AGENT_TOKEN).',
        valueHelp: 'PATH',
      )
      ..addOption(
        'approve-for',
        help: 'Like `liso mcp --approve-for`.',
        valueHelp: 'DURATION',
      );
  }

  @override
  String get name => 'serve';
  @override
  String get description =>
      'Serve a local REST API for scripts and agents (127.0.0.1, bearer agent token, same scope and approvals as `liso mcp`).';
  @override
  String get invocation =>
      'liso serve [--port 8087] [--hostname 127.0.0.1] [--token-file <path>]';

  @override
  Future<int> run() async {
    final host = opt('hostname')!;
    if (!isLoopbackHost(host) && !flag('allow-remote')) {
      usageException(
        '--hostname must be a loopback address (127.0.0.1, ::1, localhost) unless --allow-remote is given',
      );
    }
    final port =
        int.tryParse(opt('port')!) ?? usageException('--port must be a number');
    final rt = await openAgentRuntime(
      this,
      profileName: opt('profile'),
      tokenFile: opt('token-file'),
      approveForText: opt('approve-for'),
      requireToken: true,
    );
    final err = ctx.io.err;
    final tools = AgentTools(
      liso: rt.liso,
      profile: rt.profile,
      audit: AuditLog(ctx.paths.auditLog),
      chain: ApprovalChain(
        rt.approvers,
        approveFor: rt.approveFor,
        now: ctx.overrides.now,
      ),
      packs: ctx.packs,
      transport: 'serve',
      expiresAt: rt.expiresAt,
      sessionCheck: rt.sessionCheck,
      now: ctx.overrides.now,
      log: err,
      childEnvironment: ctx.overrides.childEnvironment ?? ctx.io.env,
      httpClient: httpFactory(ctx),
      plan: PlanGate(() => rt.liso, fetch: ctx.overrides.entitlements),
    );
    final guard = LocalHttpGuard(
      token: rt.tokenText!,
      port: port,
      hosts: [host],
      allowedOrigins: multi('allow-origin').toSet(),
    );
    final server = LisoRestServer(tools: tools, guard: guard, log: err);
    final address = host == 'localhost'
        ? InternetAddress.loopbackIPv4
        : InternetAddress(host);
    final HttpServer h;
    try {
      h = await server.bind(address, port);
    } on SocketException catch (e) {
      throw CliException(
        ExitCodes.error,
        'could not listen on $host:$port (${e.osError?.message ?? e.message})',
      );
    }
    guard.port = h.port;
    if (rt.profile.approval == ApprovalMode.none) {
      err.writeln(
        'liso serve: profile "${rt.profile.name}" is in trusted mode (approval none): no prompts within its scope',
      );
    }
    err.writeln(
      'liso serve: listening on http://${host.contains(':') ? '[$host]' : host}:${h.port} '
      '(profile "${rt.profile.name}"; send Authorization: Bearer <agent token>). Ctrl+C stops it.',
    );
    ctx.overrides.onListening?.call(h.port);
    await McpCommand.untilStopped(ctx.overrides.serveUntil);
    await server.close();
    return 0;
  }
}
