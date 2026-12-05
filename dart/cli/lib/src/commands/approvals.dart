// SPDX-License-Identifier: Apache-2.0
import 'package:liso_contracts/liso_contracts.dart';
import 'package:liso_sdk/liso_sdk.dart';

import '../command.dart';
import '../context.dart';
import '../output.dart';
import '../version.dart';

/// `liso approvals ...`: remote agent approvals on the user's other devices.
class ApprovalsCommand extends LisoGroup {
  ApprovalsCommand() {
    addSubcommand(_ApprovalsTest());
  }

  @override
  String get name => 'approvals';
  @override
  String get description => 'Remote agent approvals on your other devices (test delivery).';
}

/// Detail text of the test request (shown on the approval sheet).
const String approvalTestDetail = 'Test approval from liso CLI';

class _ApprovalsTest extends LisoCommand {
  _ApprovalsTest() {
    argParser.addOption(
      'timeout',
      help: 'How long to wait for an answer, in seconds (at most 120).',
      defaultsTo: '120',
    );
  }

  @override
  String get name => 'test';
  @override
  String get description =>
      'Send a harmless test request to your approver devices and report which device answered.';

  @override
  Future<int> run() async {
    final secs = int.tryParse(opt('timeout')!) ?? usageException('--timeout must be a number of seconds');
    if (secs < 1 || secs > LisoLimits.approvalSeconds) usageException('--timeout must be 1 to 120 seconds');
    final l = await ctx.unlocked();
    if (l.isLocalOnly && ctx.overrides.approvals == null) {
      throw const CliException(ExitCodes.error, 'remote approvals need a sync server (this account is local-only)');
    }
    final svc = approvalServiceFor(ctx.overrides, l) ??
        (throw const CliException(ExitCodes.network, 'not connected to the sync server'));
    final bool supported;
    try {
      supported = await svc.serverSupportsAgentApprovals();
    } on LisoSdkException catch (e) {
      throw CliException(ExitCodes.network, 'could not reach the sync server (${e.message})');
    }
    if (!supported) {
      throw const CliException(ExitCodes.error, 'this sync server does not relay agent approvals (update it)');
    }
    final approvers = await svc.approverDevicesFresh(force: true);
    if (approvers.isEmpty) {
      throw const CliException(
        ExitCodes.error,
        'no approver devices: turn on "Approve agent requests on this device" in a Liso app '
        '(Settings > Security > Agent approvals)',
      );
    }
    final AgentApprovalHandle h;
    try {
      h = await svc.createRequest(
        action: AgentApprovalAction.read,
        tool: 'approvals_test',
        profile: 'test',
        client: AgentApprovalClient(nameValue: 'liso CLI', version: lisoCliVersion),
        detail: approvalTestDetail,
        hostname: approvalHostname(ctx.overrides),
        grantable: false,
      );
    } on LisoSdkException catch (e) {
      throw CliException(ExitCodes.network, 'could not send the test request (${e.message})');
    }
    if (!ctx.json) {
      out.say('Sent a test request to ${approvers.length} approver device(s). Waiting up to ${secs}s...');
    }
    final res = await svc.waitForAnswer(
      h,
      deadline: DateTime.fromMillisecondsSinceEpoch(ctx.nowMs).add(Duration(seconds: secs)),
    );
    switch (res) {
      case AgentApprovalAnswered(:final verified):
        final decision = verified.approved ? 'approved' : 'denied';
        final label = sanitizeText(verified.approverLabel, max: 60);
        out.result(
          {
            'approval_id': h.approvalId,
            'outcome': decision,
            'approver_device_id': verified.approverDeviceId,
            'approver': label,
            'approver_devices': approvers.length,
          },
          () => out.say('Delivery works: $label ${decision == 'approved' ? 'approved' : 'denied'} the test request '
              '(device ${verified.approverDeviceId}).'),
        );
        return 0;
      case AgentApprovalAnswerRejected(:final rejection):
        out.result(
          {'approval_id': h.approvalId, 'outcome': 'invalid', 'reason': rejection.reason.name},
          () => out.say('An answer arrived but failed verification (${rejection.reason.name}); it was ignored.'),
        );
        return ExitCodes.error;
      case AgentApprovalNotAnswered(:final state):
        await svc.cancel(h);
        out.result(
          {'approval_id': h.approvalId, 'outcome': 'no_answer', 'state': state?.wire},
          () => out.say('No device answered in time${state == null ? '' : ' (${state.wire})'}. '
              'Check that a Liso app with approvals turned on is running, or has notifications allowed.'),
        );
        return ExitCodes.error;
    }
  }
}
