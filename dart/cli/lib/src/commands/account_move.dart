// SPDX-License-Identifier: Apache-2.0
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:liso_contracts/liso_contracts.dart';
import 'package:liso_sdk/liso_sdk.dart';

import '../command.dart';
import '../output.dart';

/// `liso account ...`: move this account to another server (normally Liso Cloud) and let the
/// other devices follow (docs/superpowers/plans/2026-12-04-move-to-liso-cloud.md).
class AccountCommand extends LisoGroup {
  AccountCommand() {
    addSubcommand(_AccountMove());
    addSubcommand(_AccountFollow());
    addSubcommand(_AccountRemoveOldCopy());
    addSubcommand(_AccountMoveStatus());
  }

  @override
  String get name => 'account';
  @override
  String get description => 'Move this account to another server (Liso Cloud) and follow a move.';
}

/// Maps [MoveException] to an exit code; other errors pass through to [mapError].
Future<T> _moveErrors<T>(Future<T> Function() body) async {
  try {
    return await body();
  } on MoveException catch (e) {
    final code = switch (e.failure) {
      MoveFailure.wrongPhrase => ExitCodes.authFailed,
      MoveFailure.accountIdTaken => ExitCodes.conflict,
      MoveFailure.quota => ExitCodes.denied,
      MoveFailure.nothingToDo => ExitCodes.notFound,
      _ => ExitCodes.error,
    };
    throw CliException(code, e.message, details: e.details);
  }
}

String _when(int? ms) =>
    ms == null ? '' : DateTime.fromMillisecondsSinceEpoch(ms).toUtc().toIso8601String();

String _bytes(int n) {
  if (n < 1024) return '$n B';
  if (n < 1024 * 1024) return '${(n / 1024).toStringAsFixed(1)} KB';
  if (n < 1024 * 1024 * 1024) return '${(n / (1024 * 1024)).toStringAsFixed(1)} MB';
  return '${(n / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
}

String _normalizeUrl(LisoCommand c, String? v) {
  if (v == null) c.usageException('--to <url> is required (for example https://api.lisovault.com)');
  final u = Uri.tryParse(v);
  if (u == null || !(u.scheme == 'https' || u.scheme == 'http') || u.host.isEmpty) {
    c.usageException('--to must be an http(s) URL');
  }
  return v;
}

/// Points the CLI config at the account's new server, so `liso status` and later logins agree.
void _saveServer(LisoCommand c, Liso l) {
  final s = l.account?.serverUrl;
  if (s == null) return;
  c.ctx.config
    ..server = s
    ..localOnly = false;
  c.ctx.config.save(c.ctx.paths);
}

Map<String, Object?> _inventoryJson(MoveInventory inv) => {
  'source_url': inv.sourceUrl,
  'source_reachable': inv.sourceReachable,
  'vaults': [
    for (final v in inv.vaults)
      {
        'id': v.vaultId,
        'name': v.name,
        'personal': v.personal,
        'owned': v.owned,
        'items': v.items,
        'files': v.files,
        'file_bytes': v.fileBytes,
      },
  ],
  'items': inv.items,
  'files': inv.files,
  'file_bytes': inv.fileBytes,
  'totp_items': inv.totpCount,
  'unsupported_records': inv.unsupportedRecords,
  'pending_changes': inv.pendingChanges,
  'travel_mode': inv.travelModeOn,
  'other_devices': inv.otherDevices,
  'sends': inv.sends,
  'emergency_contacts': inv.emergencyContacts,
};

Map<String, Object?> _noticeJson(MovedNotice n) => {
  'to_server': n.toServer,
  'moved_at': n.movedAt,
  'from_device': n.fromDevice,
  'vault_map': n.vaultMap,
  'dropped': n.dropped,
};

/// The notice this device knows, else one the current server reports (checked against the
/// account's identity keys by the SDK).
Future<MovedNotice?> _findNotice(Liso l) async {
  final known = await l.moves.knownNotice();
  if (known != null) return known;
  if (l.isLocalOnly) return null;
  try {
    return await l.moves.fetchServerNotice();
  } on Object catch (e) {
    final n = await l.moves.noticeFromError(e);
    if (n != null) return n;
    if (e is LisoApiException && (e.status == 404 || e.status == 405 || e.status == 501)) {
      return null; // a server without POST /v1/account/moved
    }
    if (e is LisoNetworkException) return null;
    rethrow;
  }
}

class _AccountMove extends LisoCommand {
  _AccountMove() {
    argParser
      ..addOption('to', help: 'Server to move to (Liso Cloud: https://api.lisovault.com).', valueHelp: 'URL')
      ..addFlag('cancel', negatable: false, help: 'Cancel an unfinished move: delete the copy on the target.')
      ..addFlag('keep-shared-copies',
          defaultsTo: true, help: 'Also copy vaults other people shared with you, as vaults you own.')
      ..addMultiOption('skip-vault', help: 'Leave this vault on the old server (repeatable).', valueHelp: 'VAULT_ID')
      ..addFlag('allow-unreachable-source',
          negatable: false, help: 'Move what this device holds even if the old server cannot be reached.')
      ..addFlag('phrase-stdin', negatable: false, help: 'Read the recovery phrase from stdin.')
      ..addFlag('yes', abbr: 'y', negatable: false, help: 'Do not ask for confirmation.');
  }

  @override
  String get name => 'move';
  @override
  String get description => 'Move this account to another server, keeping its id, keys and devices.';
  @override
  String get invocation =>
      'liso account move --to <url> [--no-keep-shared-copies] [--skip-vault <id>...] [--yes] | --cancel';

  @override
  Future<int> run() => _moveErrors(() async {
    if (flag('cancel')) return _cancel();
    final target = _normalizeUrl(this, opt('to'));
    final l = await ctx.unlocked();
    final skip = multi('skip-vault').toSet();

    final inv = await l.moves.inventory();
    final known = {for (final v in inv.vaults) v.vaultId};
    for (final id in skip) {
      if (!known.contains(id)) usageException('--skip-vault: no vault $id on this device');
      if (id == l.personalVaultId) usageException('the personal vault always moves');
    }
    if (inv.localOnly && skip.isNotEmpty) {
      usageException('--skip-vault needs a server account; a This Device Only account moves everything');
    }
    if (inv.travelModeOn) {
      throw const CliException(ExitCodes.error, 'turn off Travel Mode before moving');
    }
    if (!inv.sourceReachable && !flag('allow-unreachable-source')) {
      throw const CliException(ExitCodes.network,
          'the old server cannot be reached; retry, or pass --allow-unreachable-source to move what this device holds');
    }
    final keepShared = flag('keep-shared-copies');
    _printInventory(inv, target, skip, keepShared);

    if (!flag('yes')) {
      final ok = !flag('phrase-stdin') && await ctx.confirm('Move this account to $target?');
      if (!ok) throw const CliException(ExitCodes.denied, 'not confirmed (pass --yes)');
    }
    final phrase = await _readPhrase();
    if (!await l.moves.checkPhrase(phrase)) {
      throw const CliException(ExitCodes.authFailed, 'this recovery phrase does not belong to the account');
    }

    final progress = _ProgressPrinter(this);
    final sub = l.moves.progress.listen(progress.add);
    // Ctrl+C pauses the copy at the next safe point; nothing on this device has changed yet.
    final cancel = MoveCancelToken();
    final signals = [
      ProcessSignal.sigint.watch().listen((_) => cancel.cancel()),
      if (!Platform.isWindows)
        ProcessSignal.sigterm.watch().listen((_) => cancel.cancel()),
    ];
    try {
      await l.moves.moveTo(
        Uri.parse(target),
        recoveryPhrase: phrase,
        skipVaults: skip,
        copySharedWithMe: keepShared,
        allowUnreachableSource: flag('allow-unreachable-source'),
        cancel: cancel,
      );
    } on MoveException catch (e) {
      if (e.failure != MoveFailure.cancelled) rethrow;
      throw const CliException(
        ExitCodes.denied,
        'move paused; nothing changed on this device. Run the same command again to resume, '
        'or `liso account move --cancel` to delete the copy on the new server',
      );
    } finally {
      for (final s in signals) {
        await s.cancel();
      }
      await Future<void>.delayed(Duration.zero);
      await sub.cancel();
    }
    _saveServer(this, l);
    final st = await l.moves.state();
    out.result(
      {
        'moved': true,
        'server_url': l.account!.serverUrl,
        'source_url': inv.sourceUrl,
        'account_id': l.accountId,
        'vault_map': st?.vaultMap ?? const {},
        'skipped_vaults': skip.toList(),
        'skipped_files': st?.skippedFiles ?? 0,
        'inventory': _inventoryJson(inv),
      },
      () {
        out.say('Moved. This device now syncs with ${l.account!.serverUrl}.');
        if (inv.sourceUrl != null) {
          out.say('Your other devices are told about the move; on each one, open Liso or run');
          out.say('`liso account follow`. When they have all switched, delete the old copy with');
          out.say('`liso account remove-old-copy` (`liso account move-status` shows who is left).');
        }
      },
    );
    return 0;
  });

  Future<int> _cancel() async {
    final l = await ctx.unlocked();
    final st = await l.moves.state();
    if (st == null || st.isDone) {
      out.result({'cancelled': false, 'reason': 'no unfinished move'},
          () => out.say('There is no unfinished move to cancel.'));
      return 0;
    }
    if (!flag('yes')) {
      final ok = await ctx.confirm('Cancel the move to ${st.target} and delete the copy there?');
      if (!ok) throw const CliException(ExitCodes.denied, 'not confirmed (pass --yes)');
    }
    await l.moves.cancel();
    out.result({'cancelled': true, 'target': st.target},
        () => out.say('Move cancelled; the copy on ${st.target} was deleted. Nothing changed on this device.'));
    return 0;
  }

  Future<String> _readPhrase() async {
    String phrase;
    if (flag('phrase-stdin')) {
      phrase = utf8.decode(await ctx.io.readAllStdin()).trim();
    } else {
      phrase = await ctx.secret(prompt: 'Recovery phrase', what: 'recovery phrase');
    }
    phrase = phrase.split(RegExp(r'\s+')).where((w) => w.isNotEmpty).join(' ').toLowerCase();
    if (!Liso.validateRecoveryPhrase(phrase)) {
      throw const CliException(ExitCodes.authFailed, 'that is not a valid recovery phrase');
    }
    return phrase;
  }

  void _printInventory(MoveInventory inv, String target, Set<String> skip, bool keepShared) {
    // Human mode only: --json prints the result once at the end.
    if (ctx.json || ctx.raw || ctx.printer.quiet) return;
    out.say('Move from ${inv.sourceUrl ?? 'this device only'} to $target');
    out.say('');
    out.table(
      ['VAULT', 'NAME', 'ITEMS', 'FILES', 'MOVES'],
      [
        for (final v in inv.vaults)
          [
            v.vaultId,
            sanitizeText(v.name ?? (v.personal ? 'Personal' : ''), max: 40),
            '${v.items}',
            v.files == 0 ? '0' : '${v.files} (${_bytes(v.fileBytes)})',
            skip.contains(v.vaultId)
                ? 'no (skipped)'
                : v.sharedWithMe
                ? (keepShared ? 'as your copy' : 'no (shared with you)')
                : 'yes',
          ],
      ],
    );
    out.say('');
    out.say('${inv.items} item(s), ${inv.files} file(s) (${_bytes(inv.fileBytes)}).');
    if (inv.totpCount > 0) {
      out.say('${inv.totpCount} item(s) hold a 2FA secret; showing codes may need a paid plan on the target.');
    }
    if (inv.unsupportedRecords > 0) {
      out.say('${inv.unsupportedRecords} record(s) were written by a newer app and will not move; update first.');
    }
    if (inv.pendingChanges > 0) {
      out.say('${inv.pendingChanges} local change(s) have not reached the old server yet; they move too.');
    }
    if (inv.otherDevices != null && inv.otherDevices! > 0) {
      out.say('${inv.otherDevices} other device(s) will be asked to switch.');
    }
    if ((inv.sends ?? 0) > 0) out.say('${inv.sends} Send(s) stay on the old server.');
    if ((inv.emergencyContacts ?? 0) > 0) {
      out.say('${inv.emergencyContacts} emergency access link(s) stay on the old server; set them up again.');
    }
    out.say('Your account id, Liso ID, recovery phrase and master password stay the same.');
    out.say('');
  }
}

/// Prints move progress to stderr, one line per stage and about every 10% inside a stage.
class _ProgressPrinter {
  _ProgressPrinter(this.c);
  final LisoCommand c;
  MoveStage? _stage;
  int _lastTenth = -1;

  static const _labels = {
    MoveStage.register: 'Registering the account on the target',
    MoveStage.vaults: 'Creating vaults',
    MoveStage.records: 'Copying records',
    MoveStage.files: 'Copying files',
    MoveStage.verify: 'Verifying the copy',
    MoveStage.notice: 'Telling the old server and your other devices',
    MoveStage.switching: 'Switching this device over',
    MoveStage.done: 'Done',
  };

  void add(MoveProgress p) {
    if (p.stage != _stage) {
      _stage = p.stage;
      _lastTenth = -1;
      c.out.note('${_labels[p.stage]}...');
    }
    if (p.total > 0 && p.stage != MoveStage.done) {
      final tenth = (p.fraction * 10).floor();
      if (tenth > _lastTenth) {
        _lastTenth = tenth;
        c.out.note('  ${p.done}/${p.total}');
      }
    } else if (p.bytesDone > 0) {
      final mb = p.bytesDone ~/ (8 * 1024 * 1024);
      if (mb > _lastTenth) {
        _lastTenth = mb;
        c.out.note('  ${_bytes(p.bytesDone)}');
      }
    }
  }
}

class _AccountFollow extends LisoCommand {
  _AccountFollow() {
    argParser.addFlag('yes', abbr: 'y', negatable: false, help: 'Do not ask for confirmation.');
  }

  @override
  String get name => 'follow';
  @override
  String get description => 'Switch this device to the server your account moved to.';

  @override
  Future<int> run() => _moveErrors(() async {
    final l = await ctx.unlocked();
    final from = l.account?.serverUrl;
    final n = await _findNotice(l);
    if (n == null) {
      throw const CliException(ExitCodes.notFound, 'no move to follow: this account has not moved');
    }
    final names = {
      for (final v in (await l.moves.inventory(sync: false)).vaults) v.vaultId: v.name,
    };
    out.say('Your account moved to ${n.toServer}'
        '${n.fromDevice == null ? '' : ' (from "${sanitizeText(n.fromDevice!, max: 60)}")'}'
        ' on ${_when(n.movedAt)}.');
    if (n.dropped.isNotEmpty) {
      out.say('These vaults stayed on the old server and leave this device:');
      for (final id in n.dropped) {
        out.say('  $id  ${sanitizeText(names[id] ?? '', max: 60)}');
      }
    }
    out.say('This device keeps its id and key; it is enrolled on the new server and re-downloads the vault.');
    if (!flag('yes')) {
      final ok = await ctx.confirm('Switch this device to ${n.toServer}?');
      if (!ok) throw const CliException(ExitCodes.denied, 'not confirmed (pass --yes)');
    }
    await l.moves.follow(n);
    _saveServer(this, l);
    out.result(
      {'followed': true, 'server_url': l.account!.serverUrl, 'source_url': from, 'notice': _noticeJson(n)},
      () => out.say('Switched. This device now syncs with ${l.account!.serverUrl}.'),
    );
    return 0;
  });
}

class _AccountRemoveOldCopy extends LisoCommand {
  _AccountRemoveOldCopy() {
    argParser
      ..addFlag('delete-shared-vaults',
          negatable: false, help: 'Also delete shared vaults you own that still have other members there.')
      ..addFlag('yes', abbr: 'y', negatable: false, help: 'Do not ask for confirmation.');
  }

  @override
  String get name => 'remove-old-copy';
  @override
  String get description => 'After a move, delete the account on the old server.';

  @override
  Future<int> run() => _moveErrors(() async {
    final l = await ctx.unlocked();
    final st = await l.moves.state();
    final source = st?.sourceUrl;
    if (st == null || !st.isDone || source == null) {
      throw const CliException(ExitCodes.notFound, 'no old copy to remove (no finished move from a server)');
    }
    final left = await l.moves.devicesLeftBehind();
    out.say('This deletes your account on $source. Your account on ${l.account!.serverUrl} is not touched.');
    if (left == null) {
      out.say('The old server cannot be reached to list devices that have not switched.');
    } else if (left.isNotEmpty) {
      out.say('${left.length} device(s) have not switched yet; they are signed out there and must follow:');
      for (final d in left) {
        out.say('  ${d.deviceId}  ${sanitizeText(d.nameValue ?? '', max: 40)}');
      }
    }
    if (!flag('yes')) {
      final ok = await ctx.confirm('Delete the old copy on $source?');
      if (!ok) throw const CliException(ExitCodes.denied, 'not confirmed (pass --yes)');
    }
    final AccountDeleteResponse res;
    try {
      res = await l.moves.removeOldCopy(deleteOwnedSharedVaults: flag('delete-shared-vaults'));
    } on LisoApiException catch (e) {
      if (e.code == ErrorCode.ownerTransferRequired) {
        throw CliException(
          ExitCodes.conflict,
          'you own shared vaults on the old server that other people still use: hand them over there, '
          'or pass --delete-shared-vaults to delete them',
          details: e.details,
        );
      }
      rethrow;
    }
    out.result(
      {
        'removed': true,
        'source_url': source,
        'vaults_deleted': res.vaultsDeleted,
        'vaults_left': res.vaultsLeft,
        'devices_left_behind': [for (final d in left ?? const <DeviceInfo>[]) d.deviceId],
      },
      () => out.say('Deleted the old copy on $source (${res.vaultsDeleted.length} vault(s)).'),
    );
    return 0;
  });
}

class _AccountMoveStatus extends LisoCommand {
  @override
  String get name => 'move-status';
  @override
  String get description => 'Show an unfinished or finished move, a move to follow, and devices left behind.';

  @override
  Future<int> run() => _moveErrors(() async {
    final l = await ctx.requireAccount();
    var unlocked = false;
    try {
      await ctx.unlocked();
      unlocked = true;
    } on CliException {
      // locked: only what this device stored is shown
    }
    final st = await l.moves.state();
    MovedNotice? notice;
    try {
      notice = unlocked ? await _findNotice(l) : await l.moves.knownNotice();
    } on LisoApiException {
      notice = await l.moves.knownNotice();
    }
    List<DeviceInfo>? left;
    if (unlocked && st != null && st.isDone && st.sourceUrl != null) {
      left = await l.moves.devicesLeftBehind();
    }
    final data = {
      'server_url': l.account?.serverUrl,
      'local_only': l.isLocalOnly,
      'unlocked': unlocked,
      'move': st?.toJson(),
      'notice': notice == null ? null : _noticeJson(notice),
      'devices_left_behind': left == null
          ? null
          : [
              for (final d in left) {'id': d.deviceId, 'name': d.nameValue},
            ],
    };
    out.result(data, () {
      if (st == null && notice == null) {
        out.say('No move. This account is on ${l.account?.serverUrl ?? 'this device only'}.');
      }
      if (st != null && !st.isDone) {
        out.say('Unfinished move to ${st.target} (started ${_when(st.startedAt)}).');
        out.say('Run `liso account move --to ${st.target}` to resume or `liso account move --cancel`.');
      }
      if (st != null && st.isDone) {
        out.say('Moved to ${st.target} on ${_when(st.finishedAt)}.');
        if (st.sourceUrl != null) {
          if (left == null) {
            out.say(unlocked ? 'The old server cannot be reached.' : 'Unlock to see devices that have not switched.');
          } else if (left.isEmpty) {
            out.say('Every device has switched; run `liso account remove-old-copy` to delete the old copy.');
          } else {
            out.say('${left.length} device(s) have not switched yet:');
            for (final d in left) {
              out.say('  ${d.deviceId}  ${sanitizeText(d.nameValue ?? '', max: 40)}');
            }
          }
        }
      }
      if (notice != null) {
        out.say('Your account moved to ${notice.toServer}. Run `liso account follow` to switch this device.');
      }
    });
    return 0;
  });
}
