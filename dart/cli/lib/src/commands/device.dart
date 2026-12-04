// SPDX-License-Identifier: Apache-2.0
import 'dart:async';
import 'dart:convert';

import 'package:liso_sdk/liso_sdk.dart';

import '../command.dart';
import '../output.dart';

class DeviceCommand extends LisoGroup {
  DeviceCommand() {
    addSubcommand(_DeviceList());
    addSubcommand(_DeviceRevoke());
    addSubcommand(_DeviceApprove());
  }
  @override
  String get name => 'device';
  @override
  String get description => 'List, revoke or approve (pair) devices.';
}

String _when(int? ms) => ms == null ? '' : DateTime.fromMillisecondsSinceEpoch(ms).toUtc().toIso8601String();

class _DeviceList extends LisoCommand {
  @override
  String get name => 'list';
  @override
  String get description => 'List this account\'s devices.';

  @override
  Future<int> run() async {
    final l = await ctx.unlocked();
    final rows = [
      for (final d in await l.devices.list())
        {
          'id': d.info.deviceId,
          'name': d.info.nameValue,
          'platform': d.info.platform.wire,
          'created_at': d.info.createdAt,
          'last_seen_at': d.info.lastSeenAt,
          'revoked': d.revoked,
          'this_device': d.isThisDevice,
          'verified': d.verified,
        },
    ];
    out.result(rows, () => out.table(
      ['ID', 'NAME', 'PLATFORM', 'LAST SEEN', 'STATE'],
      [
        for (final r in rows)
          [
            '${r['id']}',
            sanitizeText('${r['name'] ?? ''}', max: 40),
            '${r['platform']}',
            _when(r['last_seen_at'] as int?),
            [
              if (r['this_device'] == true) 'this device',
              if (r['revoked'] == true) 'revoked',
              if (r['verified'] != true) 'UNVERIFIED',
            ].join(', '),
          ],
      ],
    ));
    return 0;
  }
}

class _DeviceRevoke extends LisoCommand {
  _DeviceRevoke() {
    argParser.addFlag('yes', abbr: 'y', negatable: false, help: 'Do not ask for confirmation.');
  }
  @override
  String get name => 'revoke';
  @override
  String get description => 'Revoke a device (revoking this device signs out).';
  @override
  String get invocation => 'liso device revoke <device-id>';

  @override
  Future<int> run() async {
    final id = one('device id');
    final l = await ctx.unlocked();
    if (!flag('yes')) {
      final ok = ctx.io.stdinIsTerminal && await ctx.confirm('Revoke device $id?');
      if (!ok) throw const CliException(ExitCodes.denied, 'not confirmed (pass --yes)');
    }
    final info = await l.devices.revoke(id);
    out.result({'id': info.deviceId, 'revoked': true}, () => out.say('Revoked $id'));
    return 0;
  }
}

/// The approving side of QR pairing (PLAN §5.3) for a terminal: paste the QR text.
class _DeviceApprove extends LisoCommand {
  _DeviceApprove() {
    addPasswordOptions(this);
    argParser
      ..addFlag('yes', negatable: false, help: 'Skip the "is the device in front of you" question.')
      ..addOption('timeout', defaultsTo: '120', help: 'Seconds to wait for the new device.');
  }
  @override
  String get name => 'approve';
  @override
  String get description => 'Approve a pairing request: give a new device full access to this account.';
  @override
  String get invocation => 'liso device approve <qr-text|->';

  @override
  Future<int> run() async {
    final arg = one('QR text (or - to read it from stdin)');
    final text = arg == '-' ? utf8.decode(await ctx.io.readAllStdin()).trim() : arg;
    final qr = decodePairingQr(text);
    final l = await ctx.unlocked();
    // re-authenticate before giving away the AMK (PLAN §5.3 step 2)
    final pw = await ctx.secret(prompt: 'Master password (to approve)', envVar: opt('passwordenv'), file: opt('passwordfile'));
    if (!await l.verifyPassword(pw)) throw const CliException(ExitCodes.authFailed, 'wrong password');
    final s = await l.approvePairing(qr);
    final timeout = Duration(seconds: int.tryParse(opt('timeout')!) ?? 120);
    s.done.ignore();
    final peer = await s.peer.timeout(timeout, onTimeout: () {
      unawaited(s.cancel());
      throw const CliException(ExitCodes.network, 'the new device did not connect in time');
    });
    final where = [peer.city, peer.country].whereType<String>().join(', ');
    ctx.io.err
      ..writeln('New device: ${peer.platform.wire}'
          '${peer.deviceName == null ? '' : ' "${sanitizeText(peer.deviceName!, max: 60)}"'}'
          '${where.isEmpty ? '' : ' near $where (as seen by the server)'}')
      ..writeln('WARNING: this gives FULL vault access to the device showing the QR code.')
      ..writeln('Only continue if that device is in front of you.');
    if (!flag('yes')) {
      final ok = await ctx.confirm('Continue?');
      if (!ok) {
        await s.cancel();
        throw const CliException(ExitCodes.denied, 'pairing cancelled');
      }
    }
    ctx.io.err.writeln('Type this code on the new device:  ${s.code.substring(0, 3)} ${s.code.substring(3)}');
    if (ctx.json) out.printJson({'code': s.code, 'peer_platform': peer.platform.wire, 'kem': qr.kem.wire});
    await s.done.timeout(timeout, onTimeout: () {
      unawaited(s.cancel());
      throw const CliException(ExitCodes.network, 'pairing timed out');
    });
    out.result({'paired': true, 'kem': qr.kem.wire}, () => out.say('Device paired (${qr.kem.wire}).'));
    return 0;
  }
}
