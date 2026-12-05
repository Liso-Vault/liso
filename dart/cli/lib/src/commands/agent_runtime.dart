// SPDX-License-Identifier: Apache-2.0
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:liso_crypto/liso_crypto.dart' as cr;
import 'package:liso_sdk/liso_sdk.dart';

import '../command.dart';
import '../config.dart';
import '../context.dart';
import '../mcp/approval.dart';
import '../mcp/approval_remote.dart';
import '../mcp/audit.dart';
import '../output.dart';
import '../session.dart';
import '../version.dart';

/// What `liso mcp` (stdio or `--http`) and `liso serve` start with: the vault opened with an
/// agent token, its profile, the approvers and the live token check.
class AgentRuntime {
  AgentRuntime({
    required this.liso,
    required this.profile,
    required this.slot,
    required this.lockedReason,
    required this.tokenText,
    required this.approvers,
    required this.approveFor,
    required this.sessionCheck,
    this.remote,
    ApprovalPauses? pauses,
    this.trusts,
  }) : pauses = pauses ?? MemoryApprovalPauses();

  final Liso liso;
  final McpProfile profile;
  final AgentSlot? slot;
  final String? lockedReason;
  final String? tokenText;
  /// Local approvers (desktop app, native dialog), in order.
  final List<Approver> approvers;

  /// The user's other devices, when the profile's `--remote-approve` is not `none`.
  final Approver? remote;

  /// "Deny and pause" state, persisted in `agents.json`.
  final ApprovalPauses pauses;

  /// "Trust this agent" state (SPEC §15.12), persisted in `agents.json`; null while locked.
  final AgentTrusts? trusts;
  final Duration? approveFor;
  final Future<String?> Function() sessionCheck;

  DateTime? get expiresAt => slot == null
      ? null
      : DateTime.fromMillisecondsSinceEpoch(slot!.expiresAt);

  /// The approval race for this runtime ([fallback]: MCP elicitation, when allowed).
  ApprovalRace race({List<Approver> fallback = const [], DateTime Function()? now}) => ApprovalRace(
    approvers,
    remote: remote,
    fallback: fallback,
    approveFor: approveFor,
    pauses: pauses,
    trusts: trusts,
    now: now,
  );
}

/// The remote approver for [profile] (null when its `--remote-approve` is `none`).
RemoteApprover? remoteApproverFor(
  CliContext ctx,
  Liso liso,
  McpProfile profile, {
  Duration? approveFor,
}) {
  if (profile.remoteApprove == RemoteApproveScope.none) return null;
  return RemoteApprover(
    service: () => approvalServiceFor(ctx.overrides, liso),
    scope: profile.remoteApprove,
    hostname: approvalHostname(ctx.overrides),
    maxGrant: approveFor != null && approveFor > Duration.zero ? approveFor : ApprovalRace.appGrantLimit,
    clientVersionFallback: lisoCliVersion,
    onRejectedAnswer: (r, rejection) => AuditLog(ctx.paths.auditLog).append('remote_answer_rejected', {
      'profile': r.profile,
      'tool': r.tool,
      'action': r.action.name,
      'reason': rejection.reason.name,
    }),
    now: ctx.overrides.now,
  );
}

/// The agent token from `--token-file` or `LISO_AGENT_TOKEN`.
String? agentTokenText(CliContext ctx, String? tokenFile) {
  if (tokenFile != null) {
    final f = File(tokenFile);
    if (!f.existsSync()) {
      throw const CliException(ExitCodes.usage, 'token file not found');
    }
    final lines = f.readAsLinesSync();
    return lines.isEmpty ? null : lines.first.trim();
  }
  final t = ctx.io.env['LISO_AGENT_TOKEN'];
  return t == null || t.trim().isEmpty ? null : t.trim();
}

/// The approvers from `config.json` (desktop app over IPC, native dialog), or the test override.
List<Approver> configuredApprovers(CliContext ctx) {
  final settings = ctx.config.approvals;
  return ctx.overrides.approvers ??
      [
        if (settings.desktopApp)
          DesktopIpcApprover(
            socketPath: DesktopIpcApprover.defaultSocketPath(
              ctx.paths.approvalRunDir,
              ctx.io.env,
            ),
            pairingKey: loadApprovalKey(ctx.paths.approvalKey),
            launchApp: () => launchLisoDesktopApp(ctx.io.env),
          ),
        if (settings.nativeDialog) NativeDialogApprover(env: ctx.io.env),
      ];
}

/// HTTP client factory for outbound calls tools make (breach checks).
http.Client Function()? httpFactory(CliContext ctx) {
  final o = ctx.overrides.httpClient;
  return o == null ? null : () => _NoClose(o);
}

class _NoClose extends http.BaseClient {
  _NoClose(this.inner);
  final http.Client inner;
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) =>
      inner.send(request);
  @override
  void close() {}
}

/// Opens the vault with the agent token. With [requireToken] a missing or bad token is an
/// error; otherwise the runtime starts locked and tools report [AgentRuntime.lockedReason].
Future<AgentRuntime> openAgentRuntime(
  LisoCommand c, {
  String? profileName,
  String? tokenFile,
  String? approveForText,
  bool requireToken = false,
}) async {
  final ctx = c.ctx;
  var profile = profileName == null
      ? McpProfile.defaultProfile
      : ctx.config.profiles[profileName] ??
            (profileName == McpProfile.defaultProfile.name
                ? McpProfile.defaultProfile
                : throw CliException(
                    ExitCodes.notFound,
                    'no MCP profile "$profileName" (see `liso mcp profile list`)',
                  ));
  String? lockedReason;
  AgentSlot? slot;
  final l = await ctx.open();
  final tokenText = agentTokenText(ctx, tokenFile);
  if (!l.hasAccount) {
    lockedReason = 'Liso is not logged in on this machine: run `liso login` or `liso init`';
  } else if (tokenText == null) {
    lockedReason = ctx.sessionText != null
        ? '`liso mcp` (like `liso serve`) does not run on a `liso unlock` session key; create an agent token with '
              '`liso mcp token create --profile <name>` and pass it as LISO_AGENT_TOKEN'
        : 'no agent token: create one with `liso mcp token create --profile <name>` and pass it as LISO_AGENT_TOKEN';
  } else {
    try {
      final (_, p, s) = await ctx.unlockedAgent(
        tokenText,
        profileName: profileName,
      );
      profile = p;
      slot = s;
    } on CliException catch (e) {
      if (e.exitCode == ExitCodes.denied) rethrow;
      lockedReason = e.message;
    }
  }
  if (requireToken && lockedReason != null) {
    throw CliException(ExitCodes.locked, lockedReason);
  }
  Duration? approveFor;
  if (approveForText != null) {
    try {
      approveFor = parseDuration(approveForText);
    } on FormatException catch (e) {
      c.usageException(e.message);
    }
    final max = profile.approveForMaxSeconds;
    if (max == null || max <= 0) {
      c.usageException(
        'profile "${profile.name}" does not allow --approve-for (set it with `liso mcp profile add --approve-for-max`)',
      );
    }
    if (approveFor > Duration(seconds: max)) {
      c.usageException(
        '--approve-for is limited to ${max}s by profile "${profile.name}"',
      );
    }
  }
  final paths = ctx.paths;
  final bound = slot;
  return AgentRuntime(
    liso: l,
    profile: profile,
    slot: slot,
    lockedReason: lockedReason,
    tokenText: tokenText,
    approvers: configuredApprovers(ctx),
    remote: remoteApproverFor(ctx, l, profile, approveFor: approveFor),
    pauses: AgentFilePauses(AgentRegistry(paths.agents)),
    trusts: bound == null || profile.approval == ApprovalMode.none
        ? null
        : AgentFileTrusts(
            AgentRegistry(paths.agents),
            profile: profile.name,
            policyHash: profile.policyHash,
            trustKey: cr.agentTrustKey(l.keys.amk),
            accountId: cr.uuidToBytes(l.accountId),
          ),
    approveFor: approveFor,
    sessionCheck: bound == null
        ? () async => 'locked'
        : () async {
            final live = AgentRegistry(paths.agents)
                .load()
                .where((x) => x.id == bound.id && x.wrapped == bound.wrapped)
                .firstOrNull;
            if (live == null) {
              return 'the agent token was revoked (`liso lock`, `liso mcp token revoke` or `liso mcp profile remove`)';
            }
            if (live.expired(ctx.nowMs)) return 'the agent token expired';
            final cfg = CliConfig.load(paths);
            final current =
                cfg.profiles[bound.profile] ??
                (bound.profile == McpProfile.defaultProfile.name
                    ? McpProfile.defaultProfile
                    : null);
            if (current == null || current.policyHash != bound.policy) {
              return 'the profile "${bound.profile}" was changed or removed; create a new agent token';
            }
            return null;
          },
  );
}
