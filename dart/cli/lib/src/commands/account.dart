// SPDX-License-Identifier: Apache-2.0
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:liso_crypto/liso_crypto.dart' as cr;
import 'package:liso_sdk/liso_sdk.dart';

import '../command.dart';
import '../config.dart';
import '../context.dart';
import '../output.dart';
import '../qr_terminal.dart';
import '../session.dart';

void _printSession(LisoCommand c, String session, {required bool raw, String? headline}) {
  final out = c.out;
  if (raw || c.ctx.raw) {
    c.ctx.io.out.writeln(session);
    return;
  }
  out.result({'session': session}, () {
    if (headline != null) out.say(headline);
    out.say('');
    out.say('To use this session in the current shell:');
    out.say('  export LISO_SESSION="$session"');
    out.say('PowerShell:');
    out.say('  \$env:LISO_SESSION="$session"');
    out.say('');
    out.say('Or use --session-file <path>. `liso lock` ends the session; it also expires on its own');
    out.say('(see `liso config session`). For `liso mcp`, create an agent token instead:');
    out.say('  liso mcp token create --profile <name>');
  });
}

/// Refuses when an account exists, then applies --server / --local-only (reopening the store
/// so the new server is used).
Future<Liso> _openForNewAccount(LisoCommand c) async {
  final pre = await c.ctx.open();
  if (pre.hasAccount) throw const CliException(ExitCodes.error, 'already logged in; run `liso logout` first');
  if (_checkServerFlags(c)) {
    await c.ctx.close();
    return c.ctx.open();
  }
  return pre;
}

bool _checkServerFlags(LisoCommand c) {
  final server = c.opt('server');
  final local = c.argResults!.options.contains('local-only') && c.flag('local-only');
  if (server != null && local) c.usageException('use --server or --local-only, not both');
  if (server != null) {
    final u = Uri.tryParse(server);
    if (u == null || !(u.scheme == 'https' || u.scheme == 'http') || u.host.isEmpty) {
      c.usageException('--server must be an http(s) URL');
    }
    c.ctx.config
      ..server = server
      ..localOnly = false;
    c.ctx.config.save(c.ctx.paths);
    return true;
  } else if (local) {
    c.ctx.config
      ..server = null
      ..localOnly = true;
    c.ctx.config.save(c.ctx.paths);
    return true;
  }
  return false;
}

/// `liso init`: creates a new account (not in PLAN §9.3's list, needed for local-only use).
class InitCommand extends LisoCommand {
  InitCommand() {
    argParser
      ..addOption('server', help: 'Sync server URL (saved in the config).')
      ..addFlag('local-only', negatable: false, help: 'No server: keep the vault on this machine only.')
      ..addOption('setup-code', help: 'Owner setup code of a fresh self-hosted server.')
      ..addOption('invite-code', help: 'Registration invite code.')
      ..addOption('words', allowed: ['12', '24'], defaultsTo: '24', help: 'Recovery phrase length (default 24).')
      ..addFlag('raw', negatable: false, help: 'Print only the session key (the phrase goes to stderr).');
    addPasswordOptions(this);
  }

  @override
  String get name => 'init';
  @override
  String get description => 'Create a new Liso account and unlock it (shows the recovery phrase once).';

  @override
  Future<int> run() async {
    final l = await _openForNewAccount(this);
    final cfg = ctx.config;
    if (cfg.server == null && !cfg.localOnly) {
      usageException('choose a server: --server <url> or --local-only (or `liso config server`)');
    }
    final pw = await ctx.secret(
      prompt: 'New master password',
      envVar: opt('passwordenv'),
      file: opt('passwordfile'),
      confirm: true,
    );
    final phrase = await l.createAccount(
      password: pw,
      words: int.parse(opt('words')!),
      setupCode: opt('setup-code'),
      inviteCode: opt('invite-code'),
    );
    final session = await ctx.issueSession();
    if (flag('raw') || ctx.raw) {
      ctx.io.err.writeln('Recovery phrase (write it down; it is shown only once):\n$phrase');
      ctx.io.out.writeln(session);
      return 0;
    }
    out.result(
      {
        'account_id': l.accountId,
        'liso_id': l.lisoId,
        'local_only': l.isLocalOnly,
        'recovery_phrase': phrase,
        'session': session,
      },
      () {
        out.say('Account created. Liso ID: ${l.lisoId}');
        out.say('');
        out.say('Recovery phrase (write it down and keep it offline; it is shown only once):');
        out.say('  $phrase');
        _printSession(this, session, raw: false);
      },
    );
    return 0;
  }
}

/// Default Liso Cloud sync server URL used when a consumer signs in without `--server`.
const String defaultLisoCloudUrl = 'https://api.lisovault.com';

/// Runs interactive QR device pairing on [l] (defaulting to Liso Cloud if no server is set).
Future<void> runQrPairing(CliContext ctx, Liso l, {bool codeStdin = false}) async {
  final s = await l.startPairing();
  final io = ctx.io;
  io.err.writeln('Scan this code with Liso on an unlocked device (Settings > Devices > Pair),');
  io.err.writeln('or paste the text below into `liso device approve` on another computer.');
  io.err.writeln(renderQr(s.qrText));
  io.err.writeln(s.qrText);
  io.err.writeln();
  final expires = DateTime.fromMillisecondsSinceEpoch(s.expiresAt);
  io.err.writeln('The code expires at ${expires.toLocal()}.');
  final done = s.done..ignore();
  for (;;) {
    if (!codeStdin && ctx.canPrompt) {
      io.err.write('Enter the 6-digit code shown on the approving device: ');
    }
    // stops waiting for input when the pairing fails or expires
    // Hidden like a password: the code is a one-time secret for this pairing session.
    final hide = !codeStdin && ctx.canPrompt;
    final code = await Future.any([io.readLine(hidden: hide), done.then((_) => null)]);
    if (code == null) {
      if (hide) io.restoreEcho();
      await s.cancel();
      throw const CliException(ExitCodes.usage, 'no pairing code entered');
    }
    final ok = await s.submitCode(code.trim());
    if (ok) break;
    if (s.attemptsLeft <= 0) {
      throw const CliException(ExitCodes.authFailed, 'pairing code rejected too often; pairing closed');
    }
    io.err.writeln('Wrong code, ${s.attemptsLeft} attempt(s) left.');
  }
  await done;
}

class LoginCommand extends LisoCommand {
  LoginCommand() {
    argParser
      ..addOption('server', help: 'Sync server URL (default: $defaultLisoCloudUrl; saved in the config).')
      ..addFlag('phrase-stdin', negatable: false, help: 'Read the recovery phrase from stdin.')
      ..addFlag('qr', negatable: false, help: 'Pair with an unlocked device instead (QR code and 6-digit code).')
      ..addFlag('code-stdin', negatable: false, help: 'With --qr: read the 6-digit code from stdin (no prompt).')
      ..addOption(
        'new-passwordenv',
        help: 'Also set a new master password from this variable (forgotten password).',
        valueHelp: 'VAR',
      )
      ..addFlag('raw', negatable: false, help: 'Print only the session key.');
  }

  @override
  String get name => 'login';
  @override
  String get description => 'Sign in on this machine with the recovery phrase or by QR pairing.';

  @override
  Future<int> run() async {
    var l = await _openForNewAccount(this);
    if (ctx.config.localOnly) {
      usageException('login needs a server: pass --server <url> (or `liso config server <url>`)');
    }
    if (ctx.config.server == null) {
      ctx.config
        ..server = defaultLisoCloudUrl
        ..localOnly = false;
      ctx.config.save(ctx.paths);
      await ctx.close();
      l = await ctx.open();
    }
    if (flag('qr')) return _qr(l);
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
    String? newPw;
    final npEnv = opt('new-passwordenv');
    if (npEnv != null) newPw = await ctx.secret(prompt: '', envVar: npEnv);
    await l.recoveryLogin(recoveryPhrase: phrase, newPassword: newPw);
    final session = await ctx.issueSession();
    _printSession(this, session, raw: flag('raw'), headline: 'Logged in as ${l.lisoId}.');
    return 0;
  }

  Future<int> _qr(Liso l) async {
    await runQrPairing(ctx, l, codeStdin: flag('code-stdin'));
    final session = await ctx.issueSession();
    _printSession(this, session, raw: flag('raw'), headline: 'Paired and logged in as ${l.lisoId}.');
    return 0;
  }
}

class LogoutCommand extends LisoCommand {
  @override
  String get name => 'logout';
  @override
  String get description => 'Sign out: revoke this device on the server (when unlocked) and wipe local data.';

  @override
  Future<int> run() async {
    final l = await ctx.requireAccount();
    var revoked = false;
    if (ctx.sessionText != null && !l.isLocalOnly) {
      try {
        await ctx.unlocked();
        await l.devices.signOutThisDevice();
        revoked = true;
      } on CliException {
        await l.signOut();
      }
    } else {
      await l.signOut();
    }
    ctx.agents.clear();
    final meta = File(ctx.paths.sessionMeta);
    if (meta.existsSync()) meta.deleteSync();
    out.result({'logged_out': true, 'device_revoked': revoked}, () {
      out.say('Logged out; local data wiped.');
      if (!revoked && !l.isLocalOnly) {
        out.say(
          'This device is still listed on the server: revoke it from another device '
          '(`liso device revoke`), or unlock before logging out.',
        );
      }
    });
    return 0;
  }
}

class UnlockCommand extends LisoCommand {
  UnlockCommand() {
    addPasswordOptions(this);
    argParser.addFlag('raw', negatable: false, help: 'Print only the session key.');
  }

  @override
  String get name => 'unlock';
  @override
  String get description => 'Unlock with the master password and print a session key for LISO_SESSION.';

  @override
  Future<int> run() async {
    final l = await ctx.requireAccount();
    final pw = await ctx.secret(
      prompt: 'Master password (typing is hidden)',
      envVar: opt('passwordenv'),
      file: opt('passwordfile'),
    );
    // Unlocking runs Argon2id and, for synced accounts, a full sync before anything else is
    // printed: say so, or a slow network looks like a hang.
    final host = Uri.tryParse(l.account?.serverUrl ?? '')?.host ?? '';
    out.note(l.isLocalOnly ? 'Unlocking...' : 'Unlocking and syncing with ${host.isEmpty ? 'the server' : host}...');
    await l.unlockWithPassword(pw);
    final session = await ctx.issueSession();
    ctx.warnSync();
    _printSession(this, session, raw: flag('raw'), headline: 'Your vault is unlocked.');
    return 0;
  }
}

class LockCommand extends LisoCommand {
  @override
  String get name => 'lock';
  @override
  String get description => 'End every session key and every `liso mcp` agent token of this device.';

  @override
  Future<int> run() async {
    final l = await ctx.requireAccount();
    await l.disableBiometric();
    final agents = ctx.agents.load().length;
    ctx.agents.clear();
    final meta = File(ctx.paths.sessionMeta);
    if (meta.existsSync()) meta.deleteSync();
    out.result({'locked': true, 'agent_tokens_revoked': agents}, () {
      out.say('Locked. Session keys no longer work; unset LISO_SESSION.');
      if (agents > 0) out.say('Revoked $agents agent token(s); running `liso mcp` servers lock on their next call.');
    });
    return 0;
  }
}

class SyncCommand extends LisoCommand {
  @override
  String get name => 'sync';
  @override
  String get description => 'Push local changes and pull the latest from the server.';

  @override
  Future<int> run() async {
    final l = await ctx.unlocked();
    if (l.isLocalOnly) {
      out.result({'synced': false, 'local_only': true}, () => out.say('Local-only vault: nothing to sync.'));
      return 0;
    }
    await l.syncNow();
    final vaults = l.engine.vaults;
    final dirty = [for (final v in vaults) ...l.engine.records(v.vaultId).where((r) => r.dirty)].length;
    final items = l.items.list().length;
    out.result(
      {'synced': true, 'vaults': vaults.length, 'items': items, 'pending_changes': dirty},
      () => out.say(
        'Synced ${vaults.length} vault(s), $items item(s)'
        '${dirty == 0 ? '' : ', $dirty change(s) still pending'}.',
      ),
    );
    return 0;
  }
}

String _keyFingerprint(String b64Pub) {
  try {
    return cr.toBase64Url(cr.sha256(cr.fromBase64Url(b64Pub))).substring(0, 16);
  } on Object {
    return '';
  }
}

String _keyPrefix(String b64Pub) => b64Pub.length > 16 ? '${b64Pub.substring(0, 16)}...' : b64Pub;

class StatusCommand extends LisoCommand {
  @override
  String get name => 'status';
  @override
  String get description => 'Print the login, lock and post-quantum key state as JSON.';

  @override
  Future<int> run() async {
    final l = await ctx.open();
    final acc = l.account;
    String status;
    int? expiresAt;
    if (acc == null) {
      status = 'unauthenticated';
    } else {
      final key = decodeSessionKey(ctx.sessionText);
      final wrapped = acc.biometricWrappedAmk;
      final meta = HumanSessionMeta.load(ctx.paths.sessionMeta);
      final known = wrapped != null && meta != null && meta.slot == slotFingerprint(wrapped);
      status = key != null && known && sessionOpens(acc, key) ? 'unlocked' : 'locked';
      if (known) {
        final s = ctx.config.session;
        expiresAt = [
          if (s.absoluteSeconds > 0) meta.issuedAt + s.absoluteSeconds * 1000,
          if (s.idleSeconds > 0) meta.lastUsedAt + s.idleSeconds * 1000,
        ].fold<int?>(null, (a, b) => a == null || b < a ? b : a);
      }
    }
    final pqInfo = acc == null
        ? null
        : {
            'enabled': true,
            'kem': 'xwing',
            'signature': 'ed25519+ml-dsa-65',
            'identity_pubkey': acc.info.identityPubkey,
            'pq_identity_pubkey_fingerprint': _keyFingerprint(acc.info.pqIdentityPubkey),
            'pq_identity_pubkey_prefix': _keyPrefix(acc.info.pqIdentityPubkey),
            'pq_sharing_pubkey_fingerprint': _keyFingerprint(acc.info.pqSharingPubkey),
            'pq_sharing_pubkey_prefix': _keyPrefix(acc.info.pqSharingPubkey),
          };
    out.printJson({
      'status': status,
      'server_url': acc?.serverUrl ?? ctx.config.server,
      'local_only': acc == null ? ctx.config.localOnly : acc.localOnly,
      'config_dir': ctx.configDir,
      'account_id': acc?.accountId,
      'liso_id': acc == null ? null : l.lisoId,
      'device_id': acc?.deviceId,
      'post_quantum': pqInfo,
      'session_active': acc?.biometricWrappedAmk != null,
      'session_expires_at': expiresAt,
      'agent_tokens': acc == null ? 0 : ctx.agents.prune(ctx.nowMs).length,
    });
    return 0;
  }
}

class ConfigCommand extends LisoGroup {
  ConfigCommand() {
    addSubcommand(_ConfigServer());
    addSubcommand(_ConfigSession());
    addSubcommand(_ConfigShow());
  }

  @override
  String get name => 'config';
  @override
  String get description => 'Show or change CLI settings.';
}

class _ConfigServer extends LisoCommand {
  @override
  String get name => 'server';
  @override
  String get description => 'Set the sync server: `liso config server <url>` or `liso config server local-only`.';
  @override
  String get invocation => 'liso config server <url|local-only>';

  @override
  Future<int> run() async {
    final v = one('server URL or local-only');
    final l = await ctx.open();
    if (l.hasAccount) {
      throw const CliException(ExitCodes.error, 'log out before changing the server');
    }
    if (v == 'local-only') {
      ctx.config
        ..server = null
        ..localOnly = true;
    } else {
      final u = Uri.tryParse(v);
      if (u == null || !(u.scheme == 'https' || u.scheme == 'http') || u.host.isEmpty) {
        usageException('expected an http(s) URL or local-only');
      }
      ctx.config
        ..server = v
        ..localOnly = false;
    }
    ctx.config.save(ctx.paths);
    out.result({
      'server': ctx.config.server,
      'local_only': ctx.config.localOnly,
    }, () => out.say(ctx.config.localOnly ? 'Local-only mode.' : 'Server set to ${ctx.config.server}.'));
    return 0;
  }
}

class _ConfigSession extends LisoCommand {
  _ConfigSession() {
    argParser
      ..addOption('absolute', help: 'Maximum age of a session key (e.g. 12h; 0 = no limit).', valueHelp: 'DURATION')
      ..addOption(
        'idle',
        help: 'End a session key unused for this long (e.g. 2h; 0 = no limit).',
        valueHelp: 'DURATION',
      );
  }

  @override
  String get name => 'session';
  @override
  String get description => 'Show or set how long `liso unlock` session keys last.';
  @override
  String get invocation => 'liso config session [--absolute 12h] [--idle 2h]';

  @override
  Future<int> run() async {
    final s = ctx.config.session;
    Duration? parse(String o) {
      final v = opt(o);
      if (v == null) return null;
      try {
        return parseDuration(v);
      } on FormatException catch (e) {
        usageException(e.message);
      }
    }

    final abs = parse('absolute');
    final idle = parse('idle');
    if (abs != null) s.absoluteSeconds = abs.inSeconds;
    if (idle != null) s.idleSeconds = idle.inSeconds;
    if (abs != null || idle != null) ctx.config.save(ctx.paths);
    out.result(
      s.toJson(),
      () => out.say(
        'Sessions end after ${s.absoluteSeconds == 0 ? 'no fixed time' : '${s.absoluteSeconds}s'}'
        ' and after ${s.idleSeconds == 0 ? 'no idle limit' : '${s.idleSeconds}s idle'}.',
      ),
    );
    return 0;
  }
}

class _ConfigShow extends LisoCommand {
  @override
  String get name => 'show';
  @override
  String get description => 'Print the configuration (no secrets).';

  @override
  Future<int> run() async {
    out.printJson({'config_dir': ctx.configDir, ...ctx.config.toJson()});
    return 0;
  }
}
