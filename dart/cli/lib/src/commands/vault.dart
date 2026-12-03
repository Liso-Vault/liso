// SPDX-License-Identifier: Apache-2.0
import 'dart:async';

import 'package:liso_contracts/liso_contracts.dart';
import 'package:liso_sdk/liso_sdk.dart';

import '../command.dart';
import '../items_view.dart';
import '../output.dart';

/// `liso vault member list|invite|role|remove` (shared vaults, PLAN §5.4).
class VaultCommand extends LisoGroup {
  VaultCommand() {
    addSubcommand(_MemberGroup());
  }
  @override
  String get name => 'vault';
  @override
  String get description => 'Shared vaults: members, invites and roles.';
}

class _MemberGroup extends LisoGroup {
  _MemberGroup() {
    addSubcommand(_MemberList());
    addSubcommand(_MemberInvite());
    addSubcommand(_MemberRole());
    addSubcommand(_MemberRemove());
  }
  @override
  String get name => 'member';
  @override
  String get description =>
      'List, invite, change the role of, or remove members of a shared vault.';
}

Map<String, Object?> membersJson(Liso l, VaultMembersResponse r) => {
  'vault_id': r.vaultId,
  'current_epoch': r.currentEpoch,
  'members': [
    for (final m in r.members)
      {
        'account_id': m.accountId,
        'role': m.role.wire,
        'status': m.status.wire,
        'this_account': m.accountId == l.accountId,
        'updated_at': m.updatedAt,
      },
  ],
};

VaultRole _parseRole(LisoCommand c, String s) {
  try {
    final r = VaultRole.fromJson(s.toLowerCase());
    if (r == VaultRole.owner) {
      c.usageException('role must be admin, editor or viewer');
    }
    return r;
  } on FormatException {
    c.usageException('role must be admin, editor or viewer');
  }
}

abstract class _MemberCommand extends LisoCommand {
  /// The shared vault named by the first positional argument; [manage] requires owner/admin.
  Future<(Liso, String)> sharedVault(String q, {bool manage = false}) async {
    final l = await ctx.unlocked();
    if (l.isLocalOnly) {
      throw const CliException(
        ExitCodes.error,
        'shared vaults need a sync server (this vault is local-only)',
      );
    }
    final vid = resolveVault(l, q);
    final v = l.engine.vault(vid);
    if (v.kind != VaultKind.shared.wire) {
      throw CliException(
        ExitCodes.error,
        '"${sanitizeText(vaultLabel(l, vid))}" is not a shared vault',
      );
    }
    if (manage &&
        v.role != VaultRole.owner.wire &&
        v.role != VaultRole.admin.wire) {
      throw const CliException(
        ExitCodes.denied,
        'only owners and admins can manage members',
      );
    }
    return (l, vid);
  }

  void printMembers(Liso l, VaultMembersResponse r, String done) {
    final j = membersJson(l, r);
    out.result(j, () {
      if (done.isNotEmpty) out.say(done);
      out.table(
        ['ACCOUNT', 'ROLE', 'STATUS', ''],
        [
          for (final m in (j['members']! as List).cast<Map<String, Object?>>())
            [
              '${m['account_id']}',
              '${m['role']}',
              '${m['status']}',
              m['this_account'] == true ? 'you' : '',
            ],
        ],
      );
    });
  }
}

class _MemberList extends _MemberCommand {
  @override
  String get name => 'list';
  @override
  String get description => 'List members of a shared vault.';
  @override
  String get invocation => 'liso vault member list <vault>';

  @override
  Future<int> run() async {
    final (l, vid) = await sharedVault(one('vault id or name'));
    printMembers(l, await l.sharing.members(vid), '');
    return 0;
  }
}

class _MemberInvite extends _MemberCommand {
  _MemberInvite() {
    argParser.addOption(
      'role',
      allowed: ['admin', 'editor', 'viewer'],
      defaultsTo: 'viewer',
    );
  }
  @override
  String get name => 'invite';
  @override
  String get description =>
      'Invite a Liso ID (they accept in their app; compare Safety Numbers).';
  @override
  String get invocation =>
      'liso vault member invite <vault> <liso-id> [--role viewer|editor|admin]';

  @override
  Future<int> run() async {
    if (rest.length != 2) usageException('expected <vault> <liso-id>');
    final (l, vid) = await sharedVault(rest[0], manage: true);
    final role = _parseRole(this, opt('role')!);
    if (role == VaultRole.admin &&
        l.engine.vault(vid).role != VaultRole.owner.wire) {
      throw const CliException(
        ExitCodes.denied,
        'only the owner can invite admins',
      );
    }
    final r = await l.sharing.invite(vid, rest[1], role: role);
    printMembers(l, r, 'Invited ${rest[1]} as ${role.wire}.');
    return 0;
  }
}

class _MemberRole extends _MemberCommand {
  @override
  String get name => 'role';
  @override
  String get description => 'Change a member\'s role.';
  @override
  String get invocation =>
      'liso vault member role <vault> <account-id> <admin|editor|viewer>';

  @override
  Future<int> run() async {
    if (rest.length != 3) {
      usageException('expected <vault> <account-id> <role>');
    }
    final (l, vid) = await sharedVault(rest[0], manage: true);
    final role = _parseRole(this, rest[2]);
    if (role == VaultRole.admin &&
        l.engine.vault(vid).role != VaultRole.owner.wire) {
      throw const CliException(
        ExitCodes.denied,
        'only the owner can make admins',
      );
    }
    printMembers(
      l,
      await l.sharing.setRole(vid, rest[1], role),
      'Role set to ${role.wire}.',
    );
    return 0;
  }
}

class _MemberRemove extends _MemberCommand {
  _MemberRemove() {
    argParser.addFlag(
      'yes',
      abbr: 'y',
      negatable: false,
      help: 'Do not ask for confirmation.',
    );
  }
  @override
  String get name => 'remove';
  @override
  String get description => 'Remove a member and rotate the vault key.';
  @override
  String get invocation =>
      'liso vault member remove <vault> <account-id> [--yes]';

  @override
  Future<int> run() async {
    if (rest.length != 2) usageException('expected <vault> <account-id>');
    final (l, vid) = await sharedVault(rest[0], manage: true);
    if (rest[1] == l.accountId) {
      throw const CliException(ExitCodes.usage, 'use the app to leave a vault');
    }
    if (!flag('yes')) {
      final ok =
          ctx.io.stdinIsTerminal &&
          await ctx.confirm('Remove ${rest[1]} and rotate the vault key?');
      if (!ok) {
        throw const CliException(
          ExitCodes.denied,
          'not confirmed (pass --yes)',
        );
      }
    }
    printMembers(
      l,
      await l.sharing.removeMember(vid, rest[1]),
      'Removed ${rest[1]}; the vault key was rotated.',
    );
    return 0;
  }
}
