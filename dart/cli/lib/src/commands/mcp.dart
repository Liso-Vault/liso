// SPDX-License-Identifier: Apache-2.0
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:args/args.dart';

import 'package:liso_crypto/liso_crypto.dart' as cr;

import '../command.dart';
import '../config.dart';
import '../local_http.dart';
import '../mcp/approval.dart';
import '../mcp/audit.dart';
import '../mcp/http_transport.dart';
import '../mcp/server.dart';
import '../output.dart';
import '../plan.dart';
import '../session.dart';
import '../version.dart';
import 'agent_runtime.dart';
import 'mcp_setup.dart';

/// `liso mcp [--profile <name>] [--approve-for <duration>]`, plus `liso mcp profile ...`,
/// `liso mcp token ...`, `liso mcp link-app` and `liso mcp audit ...`.
///
/// The server runs only on an agent token (`LISO_AGENT_TOKEN` or `--token-file`) made by
/// `liso mcp token create`; it refuses `liso unlock` session keys, and CLI commands refuse
/// agent tokens. See [AgentSlot].
class McpCommand extends LisoCommand {
  @override
  final ArgParser argParser = ArgParser(allowTrailingOptions: false)
    ..addOption('profile', help: 'Agent profile (default: the profile the agent token was made for).')
    ..addOption('token-file', help: 'Read the agent token from the first line of this file (default: \$LISO_AGENT_TOKEN).', valueHelp: 'PATH')
    ..addOption('approve-for', help: 'After an approval, allow the same read/update of the same item for this long (e.g. 5m; only up to the profile\'s --approve-for-max).', valueHelp: 'DURATION')
    ..addFlag('http', negatable: false, help: 'Serve the MCP Streamable HTTP transport on 127.0.0.1 instead of stdio (bearer agent token).')
    ..addOption('port', help: 'Port for --http (default 8788; 0 picks a free one).', defaultsTo: '8788')
    ..addOption('host', help: 'Address for --http (loopback only unless --allow-remote).', defaultsTo: '127.0.0.1')
    ..addFlag('allow-remote', negatable: false, help: 'Allow a non-loopback --host (not recommended).')
    ..addMultiOption('allow-origin', help: 'Accept requests from this web origin (default: none).', valueHelp: 'ORIGIN');

  @override
  String get name => 'mcp';
  @override
  String get description => 'Run the stdio MCP server for AI agents, or manage profiles, agent tokens and the audit log.';
  @override
  String get invocation => 'liso mcp [--profile <name>] [--token-file <path>] [--approve-for <duration>] [--http [--port N]]\n'
      '       liso mcp connect [--client <name|auto>]\n'
      '       liso mcp setup --client claude-code|claude-desktop|cursor|codex|vscode|windsurf [--write]\n'
      '       liso mcp doctor [--client <name>]\n'
      '       liso mcp profile add|set|list|show|remove ...\n'
      '       liso mcp token create|list|revoke ...\n'
      '       liso mcp link-app [--rotate] [--print]\n'
      '       liso mcp audit verify|tail\n'
      '       liso mcp trust list | revoke [<profile> | --all]';

  static const Duration defaultTokenTtl = Duration(days: 30);
  static const Duration maxTokenTtl = Duration(days: 365);
  static const Duration maxApproveFor = Duration(hours: 8);

  @override
  Future<int> run() async {
    if (rest.isNotEmpty) {
      return switch (rest.first) {
        'profile' => _profile(rest.sublist(1)),
        'token' => _token(rest.sublist(1)),
        'link-app' => _linkApp(rest.sublist(1)),
        'audit' => _audit(rest.sublist(1)),
        'trust' => _trust(rest.sublist(1)),
        'connect' => mcpConnect(this, rest.sublist(1)),
        'setup' => mcpSetup(this, rest.sublist(1)),
        'doctor' => mcpDoctor(this, rest.sublist(1)),
        _ => usageException('unknown mcp subcommand ${rest.first}'),
      };
    }
    return _serve();
  }

  Future<int> _serve() async {
    final err = ctx.io.err;
    final http = flag('http');
    final rt = await openAgentRuntime(
      this,
      profileName: opt('profile'),
      tokenFile: opt('token-file'),
      approveForText: opt('approve-for'),
      requireToken: http,
    );
    final profile = rt.profile;
    if (rt.lockedReason != null) err.writeln('liso mcp: ${rt.lockedReason} (tools will report it)');
    if (profile.elicitation && !http) {
      err.writeln('liso mcp: warning: profile "${profile.name}" accepts MCP elicitation approvals, which the MCP client draws and answers');
    }
    if (profile.approval == ApprovalMode.none) {
      err.writeln('liso mcp: profile "${profile.name}" is in trusted mode (approval none): no prompts within its scope');
    }
    final server = LisoMcpServer(
      input: http ? null : ctx.overrides.mcpInput ?? stdin,
      output: http ? null : ctx.overrides.mcpOutput ?? stdout,
      liso: rt.liso,
      profile: profile,
      audit: AuditLog(ctx.paths.auditLog),
      approvers: rt.approvers,
      remoteApprover: rt.remote,
      pauses: rt.pauses,
      trusts: rt.trusts,
      packs: ctx.packs,
      approveFor: rt.approveFor,
      elicitation: profile.elicitation && !http,
      log: err,
      version: lisoCliVersion,
      lockedReason: rt.lockedReason,
      expiresAt: rt.expiresAt,
      now: ctx.overrides.now,
      sessionCheck: rt.sessionCheck,
      childEnvironment: ctx.overrides.childEnvironment ?? ctx.io.env,
      httpClient: httpFactory(ctx),
      transport: http ? 'http' : 'stdio',
      plan: PlanGate(() => rt.liso, fetch: ctx.overrides.entitlements),
    );
    if (!http) {
      await server.serve();
      return 0;
    }
    final host = opt('host')!;
    if (!isLoopbackHost(host) && !flag('allow-remote')) {
      usageException('--host must be a loopback address (127.0.0.1, ::1, localhost) unless --allow-remote is given');
    }
    final port = int.tryParse(opt('port')!) ?? usageException('--port must be a number');
    final address = host == 'localhost' ? InternetAddress.loopbackIPv4 : InternetAddress(host);
    final guard = LocalHttpGuard(token: rt.tokenText!, port: port, hosts: [host], allowedOrigins: multi('allow-origin').toSet());
    final transport = McpHttpTransport(server: server, guard: guard, log: err);
    final h = await transport.bind(address, port);
    guard.port = h.port;
    err.writeln('liso mcp: Streamable HTTP on http://${host.contains(':') ? '[$host]' : host}:${h.port}${McpHttpTransport.path} '
        '(profile "${profile.name}"; send Authorization: Bearer <agent token>)');
    ctx.overrides.onListening?.call(h.port);
    await untilStopped(ctx.overrides.serveUntil);
    await transport.close();
    return 0;
  }

  /// Waits for Ctrl+C / SIGTERM (or the test hook).
  static Future<void> untilStopped(Future<void>? until) async {
    if (until != null) return until;
    final done = Completer<void>();
    final subs = [
      ProcessSignal.sigint.watch().listen((_) {
        if (!done.isCompleted) done.complete();
      }),
      if (!Platform.isWindows)
        ProcessSignal.sigterm.watch().listen((_) {
          if (!done.isCompleted) done.complete();
        }),
    ];
    await done.future;
    for (final s in subs) {
      await s.cancel();
    }
  }

  // ---------------------------------------------------------------- profiles

  Future<int> _profile(List<String> args) async {
    if (args.isEmpty) usageException('expected profile add|set|list|show|remove');
    final cfg = ctx.config;
    switch (args.first) {
      case 'add':
        final p = ArgParser()
          ..addMultiOption('vault', help: 'Allowed vault id or name (repeat; default all).')
          ..addMultiOption('folder', help: 'Allowed folder id or name (repeat; default any).')
          ..addMultiOption('tag', help: 'Items must have one of these tags (repeat).')
          ..addFlag('read', defaultsTo: true, help: 'Read secret values (get_secret, get_item secrets, get_totp, health_report, check_breach).')
          ..addFlag('write', defaultsTo: false, help: 'Create, change, trash, restore and move items and folders.')
          ..addFlag('delete', defaultsTo: false, negatable: false, help: 'Also delete items permanently and remove shared-vault members.')
          ..addFlag('files', defaultsTo: false, negatable: false, help: 'Encrypted files: list, download (and upload/rename/move with --write).')
          ..addFlag('share', defaultsTo: false, negatable: false, help: 'Shared-vault members: list, invite, change roles.')
          ..addFlag('exec', defaultsTo: false, negatable: false, help: 'run_with_secrets: run commands with liso:// references in their environment.')
          ..addOption('approval', allowed: ['each', 'first-use', 'writes', 'none'], defaultsTo: 'first-use',
              help: 'When to ask the user: each (every secret read and write), first-use (once per item per session; '
                  'creates, deletes and sharing always ask), writes (reads free), none (trusted: no prompts).')
          ..addOption('file-dir', help: 'Directory get_file may save to and upload_file may read from.', valueHelp: 'DIR')
          ..addOption('ttl', help: 'Maximum lifetime of one `liso mcp` session (e.g. 8h).')
          ..addFlag('elicitation', defaultsTo: false, negatable: false,
              help: 'Also accept approvals through MCP elicitation (the MCP client draws and answers that form).')
          ..addOption('approve-for-max', help: 'Allow `liso mcp --approve-for` up to this long (max 8h).', valueHelp: 'DURATION')
          ..addOption('remote-approve', allowed: RemoteApproveScope.values.map((v) => v.wire), defaultsTo: 'writes',
              help: 'Which requests your other devices may approve (they race the local approvers): none, reads, '
                  'writes (reads and changes; the default) or all.')
          ..addOption('token-ttl', help: 'Lifetime of the agent token printed when a session is unlocked (default 30d).', valueHelp: 'DURATION')
          ..addFlag('no-token', negatable: false, help: 'Do not create an agent token.')
          ..addFlag('force', negatable: false, help: 'Replace an existing profile (its agent tokens stop working).');
        ArgResults r;
        try {
          r = p.parse(args.sublist(1));
        } on FormatException catch (e) {
          usageException(e.message);
        }
        if (r.rest.length != 1) usageException('liso mcp profile add <name> [options]\n${p.usage}');
        final name = r.rest.single;
        if (!RegExp(r'^[A-Za-z0-9._-]{1,40}$').hasMatch(name)) usageException('profile names use A-Z a-z 0-9 . _ -');
        if (cfg.profiles.containsKey(name) && r['force'] != true) {
          throw CliException(ExitCodes.error, 'profile "$name" exists (pass --force to replace)');
        }
        Duration? dur(String o) {
          final v = r[o] as String?;
          if (v == null) return null;
          try {
            return parseDuration(v);
          } on FormatException catch (e) {
            usageException(e.message);
          }
        }

        final approveMax = dur('approve-for-max');
        if (approveMax != null && approveMax > maxApproveFor) usageException('--approve-for-max is limited to 8h');
        final tokenTtl = _tokenTtl(dur('token-ttl'));
        final wantToken = r['no-token'] != true && ctx.sessionText != null;
        if (wantToken) await ctx.unlocked(); // fail before saving if the session is bad
        String? fileDir;
        if (r['file-dir'] case final String d) {
          if (!Directory(d).existsSync()) usageException('--file-dir does not exist');
          fileDir = Directory(d).absolute.resolveSymbolicLinksSync();
        }
        final prof = McpProfile(
          name: name,
          vaults: r['vault'] as List<String>,
          folders: r['folder'] as List<String>,
          tags: r['tag'] as List<String>,
          read: r['read'] as bool,
          write: r['write'] as bool,
          delete: r['delete'] as bool,
          files: r['files'] as bool,
          share: r['share'] as bool,
          exec: r['exec'] as bool,
          approval: ApprovalMode.parse(r['approval'] as String),
          fileDir: fileDir,
          ttlSeconds: dur('ttl')?.inSeconds,
          createdAt: DateTime.now().millisecondsSinceEpoch,
          elicitation: r['elicitation'] as bool,
          approveForMaxSeconds: approveMax?.inSeconds,
          remoteApprove: RemoteApproveScope.parse(r['remote-approve'] as String),
        );
        if (prof.approval == ApprovalMode.none) {
          ctx.io.err.writeln('warning: --approval none is trusted mode: the agent reads and changes everything in this '
              'profile\'s scope without asking. Scope, permission flags, the audit log and the key-material block still apply.');
        }
        if (prof.delete && !prof.write) usageException('--delete needs --write');
        if (prof.elicitation) {
          ctx.io.err.writeln('warning: with --elicitation the MCP client shows (and can answer) approval requests '
              'itself; a compromised or headless client can approve its own requests.');
        }
        cfg.profiles[name] = prof;
        cfg.save(ctx.paths);
        ctx.agents.revoke((s) => s.profile == name);
        String? token;
        int? expires;
        if (wantToken) {
          final (slot, t) = await ctx.issueAgentToken(prof, tokenTtl);
          token = t;
          expires = slot.expiresAt;
        }
        out.result({...prof.toDisplayJson(), ...prof.toJson(), 'token': ?token, 'token_expires_at': ?expires}, () {
          out.say('Saved MCP profile "$name".');
          if (token != null) {
            _sayToken(token, name, expires!);
          } else {
            out.say('Create an agent token for it: liso mcp token create --profile $name');
          }
        });
        return 0;
      case 'set':
        final p = ArgParser()
          ..addOption('remote-approve', allowed: RemoteApproveScope.values.map((v) => v.wire),
              help: 'Which requests your other devices may approve: none, reads, writes or all.');
        ArgResults r;
        try {
          r = p.parse(args.sublist(1));
        } on FormatException catch (e) {
          usageException(e.message);
        }
        if (r.rest.length != 1) usageException('liso mcp profile set <name> --remote-approve none|reads|writes|all\n${p.usage}');
        final name = r.rest.single;
        final remote = r['remote-approve'] as String? ?? usageException('nothing to set (pass --remote-approve)');
        final cur = cfg.profiles[name] ??
            (name == McpProfile.defaultProfile.name ? McpProfile.defaultProfile : null) ??
            (throw CliException(ExitCodes.notFound, 'no profile "$name"'));
        final prof = cur.withRemoteApprove(RemoteApproveScope.parse(remote));
        cfg.profiles[name] = prof;
        cfg.save(ctx.paths);
        out.result({...prof.toDisplayJson(), ...prof.toJson()}, () {
          out.say('Profile "$name": remote approval ${_remoteText(prof.remoteApprove)}.');
          out.say('Agent tokens keep working; restart running `liso mcp` servers to apply it.');
        });
        return 0;
      case 'list':
        final rows = [for (final e in cfg.profiles.values) {...e.toDisplayJson(), ...e.toJson(), 'approval': e.approval.wire}];
        out.result(rows, () => out.table(
          ['NAME', 'VAULTS', 'FOLDERS', 'TAGS', 'PERMISSIONS', 'APPROVAL', 'REMOTE', 'TTL', 'ELICITATION'],
          [
            for (final r in rows)
              [
                '${r['name']}',
                (r['vaults']! as List).isEmpty ? 'all' : (r['vaults']! as List).join(','),
                (r['folders']! as List).isEmpty ? 'any' : (r['folders']! as List).join(','),
                (r['tags']! as List).join(','),
                (r['permissions']! as List).join('+'),
                '${r['approval']}',
                '${r['remote_approve']}',
                r['ttl_seconds'] == null ? '' : '${r['ttl_seconds']}s',
                r['elicitation'] == true ? 'yes' : 'no',
              ],
          ],
        ));
        return 0;
      case 'show':
        if (args.length != 2) usageException('liso mcp profile show <name>');
        final prof = cfg.profiles[args[1]] ?? (throw CliException(ExitCodes.notFound, 'no profile "${args[1]}"'));
        out.result({...prof.toDisplayJson(), ...prof.toJson(), 'approval': prof.approval.wire}, () {
          out.say('Profile "${prof.name}"');
          out.say('  scope:       vaults ${prof.vaults.isEmpty ? 'all' : prof.vaults.join(', ')}; '
              'folders ${prof.folders.isEmpty ? 'any' : prof.folders.join(', ')}; tags ${prof.tags.isEmpty ? 'any' : prof.tags.join(', ')}');
          out.say('  permissions: ${prof.permissions.isEmpty ? '(list only)' : prof.permissions.join(', ')}');
          out.say('  approval:    ${prof.approval.wire}');
          out.say('  remote:      ${_remoteText(prof.remoteApprove)}');
          if (prof.fileDir != null) out.say('  file dir:    ${prof.fileDir}');
          if (prof.ttlSeconds != null) out.say('  ttl:         ${prof.ttlSeconds}s');
          if (prof.approveForMaxSeconds != null) out.say('  approve-for: up to ${prof.approveForMaxSeconds}s');
          if (prof.elicitation) out.say('  elicitation: allowed');
        });
        return 0;
      case 'remove':
        if (args.length != 2) usageException('liso mcp profile remove <name>');
        if (cfg.profiles.remove(args[1]) == null) throw CliException(ExitCodes.notFound, 'no profile "${args[1]}"');
        cfg.save(ctx.paths);
        final n = ctx.agents.revoke((s) => s.profile == args[1]);
        out.result({'removed': args[1], 'agent_tokens_revoked': n},
            () => out.say('Removed profile "${args[1]}"${n == 0 ? '' : ' and revoked $n agent token(s)'}'));
        return 0;
    }
    usageException('expected profile add|set|list|show|remove');
  }

  static String _remoteText(RemoteApproveScope s) => switch (s) {
    RemoteApproveScope.none => 'off (local approvers only)',
    RemoteApproveScope.reads => 'reads (your devices may approve secret reads)',
    RemoteApproveScope.writes => 'writes (your devices may approve reads and changes)',
    RemoteApproveScope.all => 'all (your devices may approve every request)',
  };

  Duration _tokenTtl(Duration? d) {
    final ttl = d ?? defaultTokenTtl;
    if (ttl <= Duration.zero || ttl > maxTokenTtl) usageException('the token lifetime must be between 1s and 365d');
    return ttl;
  }

  void _sayToken(String token, String profile, int expiresAt) {
    out.say('Agent token for profile "$profile" (shown once; expires ${DateTime.fromMillisecondsSinceEpoch(expiresAt).toLocal()}):');
    out.say('  $token');
    out.say('Give it to the MCP client as LISO_AGENT_TOKEN; `liso mcp setup --client <name>` prints the config, e.g.:');
    out.say('  claude mcp add liso --env LISO_AGENT_TOKEN=<token> -- liso mcp');
    out.say('It works only for `liso mcp` with this profile. `liso lock` or `liso mcp token revoke` ends it.');
  }

  // ---------------------------------------------------------------- agent tokens

  Future<int> _token(List<String> args) async {
    if (args.isEmpty) usageException('expected token create|list|revoke');
    switch (args.first) {
      case 'create':
        final p = ArgParser()
          ..addOption('profile', help: 'Profile the token is bound to (default: "default", all vaults read only).')
          ..addOption('ttl', help: 'Token lifetime (default 30d, max 365d).', valueHelp: 'DURATION')
          ..addFlag('raw', negatable: false, help: 'Print only the token.');
        ArgResults r;
        try {
          r = p.parse(args.sublist(1));
        } on FormatException catch (e) {
          usageException(e.message);
        }
        if (r.rest.isNotEmpty) usageException('liso mcp token create [--profile <name>] [--ttl 30d]\n${p.usage}');
        final name = r['profile'] as String? ?? McpProfile.defaultProfile.name;
        final prof = ctx.config.profiles[name] ??
            (name == McpProfile.defaultProfile.name
                ? McpProfile.defaultProfile
                : throw CliException(ExitCodes.notFound, 'no MCP profile "$name" (see `liso mcp profile list`)'));
        Duration? ttl;
        if (r['ttl'] case final String t) {
          try {
            ttl = parseDuration(t);
          } on FormatException catch (e) {
            usageException(e.message);
          }
        }
        final (slot, token) = await ctx.issueAgentToken(prof, _tokenTtl(ttl));
        if (r['raw'] == true || ctx.raw) {
          ctx.io.out.writeln(token);
          return 0;
        }
        out.result({'id': slot.id, 'profile': name, 'expires_at': slot.expiresAt, 'token': token},
            () => _sayToken(token, name, slot.expiresAt));
        return 0;
      case 'list':
        final rows = [for (final s in ctx.agents.prune(ctx.nowMs)) s.toPublicJson()];
        out.result(rows, () => out.table(
          ['ID', 'PROFILE', 'CREATED', 'EXPIRES'],
          [
            for (final r in rows)
              [
                '${r['id']}',
                '${r['profile']}',
                DateTime.fromMillisecondsSinceEpoch(r['created_at']! as int).toLocal().toString(),
                DateTime.fromMillisecondsSinceEpoch(r['expires_at']! as int).toLocal().toString(),
              ],
          ],
        ));
        return 0;
      case 'revoke':
        final p = ArgParser()
          ..addOption('profile', help: 'Revoke every token of this profile.')
          ..addFlag('all', negatable: false, help: 'Revoke every agent token.');
        ArgResults r;
        try {
          r = p.parse(args.sublist(1));
        } on FormatException catch (e) {
          usageException(e.message);
        }
        final prof = r['profile'] as String?;
        final all = r['all'] as bool;
        if ([prof != null, all, r.rest.isNotEmpty].where((x) => x).length != 1) {
          usageException('liso mcp token revoke <id> | --profile <name> | --all');
        }
        final ids = r.rest.toSet();
        final n = ctx.agents.revoke((s) => all || s.profile == prof || ids.contains(s.id));
        if (n == 0 && ids.isNotEmpty) throw const CliException(ExitCodes.notFound, 'no such agent token');
        out.result({'revoked': n}, () => out.say('Revoked $n agent token(s).'));
        return 0;
    }
    usageException('expected token create|list|revoke');
  }

  // ---------------------------------------------------------------- desktop app pairing

  Future<int> _linkApp(List<String> args) async {
    final p = ArgParser()
      ..addFlag('rotate', negatable: false, help: 'Replace the pairing key (the app must link again).')
      ..addFlag('print', negatable: false, help: 'Also print the key, to paste into an app that cannot read this directory.');
    ArgResults r;
    try {
      r = p.parse(args);
    } on FormatException catch (e) {
      usageException(e.message);
    }
    await cr.ready();
    ctx.paths.ensureApprovalDir();
    final path = ctx.paths.approvalKey;
    var key = loadApprovalKey(path);
    final created = key == null || r['rotate'] == true;
    if (created) {
      key = cr.randomBytes(approvalKeyLength);
      writePrivateFile(path, '${cr.toBase64Url(key)}\n');
    }
    final text = cr.toBase64Url(key);
    cr.wipe(key);
    out.result({'path': path, 'created': created, if (r['print'] == true) 'key': text}, () {
      out.say(created ? 'Created the desktop-app pairing key.' : 'The desktop-app pairing key already exists.');
      out.say('  $path (${Platform.isWindows ? 'readable only by you' : 'mode 0600'})');
      out.say('The Liso desktop app reads this key (or takes it pasted from --print) and keeps it in its');
      out.say('keychain. Approval answers without a valid MAC under this key are denied.');
      if (r['print'] == true) out.say('Key: $text');
    });
    return 0;
  }

  // ---------------------------------------------------------------- audit

  /// `liso mcp trust list | revoke [<profile> | --all]`: "Trust this agent" grants (SPEC §15.12).
  /// Revoking needs no unlock (it only removes trust); running `liso mcp` servers stop honoring
  /// the trust from their next request that reads the file (a new process) or at once after a
  /// restart of the AI app.
  Future<int> _trust(List<String> args) async {
    final reg = AgentRegistry(ctx.paths.agents);
    final sub = args.isEmpty ? 'list' : args.first;
    switch (sub) {
      case 'list':
        final all = listAgentTrusts(reg);
        out.result(
          {
            'trusts': [
              for (final e in all.entries)
                {'profile': e.key, 'until': e.value.until.millisecondsSinceEpoch, 'by': e.value.by},
            ],
          },
          () {
            if (all.isEmpty) {
              out.say('No agent is trusted right now.');
              return;
            }
            for (final e in all.entries) {
              out.say('Profile "${e.key}" trusted until ${e.value.until.toLocal()} (by ${sanitizeText(e.value.by, max: 60)})');
            }
          },
        );
        return 0;
      case 'revoke':
        final rest = args.sublist(1);
        final all = rest.contains('--all');
        final names = rest.where((a) => a != '--all').toList();
        if (all == names.isNotEmpty) usageException('liso mcp trust revoke <profile> | --all');
        final n = revokeAgentTrust(reg, all ? null : names.single);
        out.result(
          {'revoked': n},
          () => out.say(n == 0 ? 'Nothing to revoke.' : 'Revoked trust for ${all ? '$n profile(s)' : 'profile "${names.single}"'}.'),
        );
        return 0;
    }
    usageException('liso mcp trust list | revoke [<profile> | --all]');
  }

  Future<int> _audit(List<String> args) async {
    if (args.isEmpty) usageException('expected audit verify|tail');
    final path = ctx.paths.auditLog;
    switch (args.first) {
      case 'verify':
        final r = verifyAuditLog(path);
        out.result(
          {
            'ok': r.ok,
            'entries': r.entries,
            'first_bad_line': r.firstBadLine,
            'problem': r.problem,
            'anchored': r.anchored,
            'path': path,
          },
          () => out.say(r.ok
              ? 'Audit log intact: ${r.entries} entries, ending at the anchored tail ($path)'
              : r.firstBadLine != null
              ? 'Audit log BROKEN at line ${r.firstBadLine}: ${r.problem}'
              : 'Audit log BROKEN: ${r.problem}'),
        );
        return r.ok ? 0 : ExitCodes.error;
      case 'tail':
        final n = args.length > 1 ? int.tryParse(args[1]) ?? 20 : 20;
        final f = File(path);
        final lines = f.existsSync() ? f.readAsLinesSync().where((x) => x.trim().isNotEmpty).toList() : <String>[];
        final last = lines.length > n ? lines.sublist(lines.length - n) : lines;
        if (ctx.json) {
          out.printJson([for (final x in last) jsonDecode(x)]);
        } else {
          for (final x in last) {
            ctx.io.out.writeln(x);
          }
        }
        return 0;
    }
    usageException('expected audit verify|tail');
  }
}
