// SPDX-License-Identifier: Apache-2.0
import 'dart:convert';
import 'dart:io';

import 'package:liso_crypto/liso_crypto.dart' as cr;
import 'package:liso_sdk/liso_sdk.dart';

import '../command.dart';

/// `liso send create|list|open|delete` — zero-knowledge ephemeral encrypted links.
class SendCommand extends LisoGroup {
  SendCommand() {
    addSubcommand(_SendCreate());
    addSubcommand(_SendList());
    addSubcommand(_SendOpen());
    addSubcommand(_SendDelete());
  }

  @override
  String get name => 'send';

  @override
  String get description =>
      'Create, list, open, or revoke zero-knowledge ephemeral Liso Sends.';
}

class _SendCreate extends LisoCommand {
  _SendCreate() {
    argParser
      ..addOption('title', defaultsTo: 'Shared Secret', help: 'Title inside the encrypted payload.')
      ..addOption('text', help: 'Text to encrypt (reads stdin if omitted).')
      ..addOption('notes', help: 'Optional notes inside the encrypted payload.')
      ..addOption('password', help: 'Optional recipient passphrase (prefer --password-env).')
      ..addOption('password-env', help: 'Environment variable containing recipient passphrase.')
      ..addOption('max-views', defaultsTo: '1', help: 'Maximum views before burn-after-reading.')
      ..addOption('ttl-hours', defaultsTo: '24', help: 'Expiration in hours (1..720).');
  }

  @override
  String get name => 'create';

  @override
  String get description => 'Encrypt and upload an ephemeral Send link.';

  @override
  Future<int> run() async {
    final l = await ctx.unlocked();
    final title = opt('title') ?? 'Shared Secret';
    final text = opt('text') ?? await stdin.transform(utf8.decoder).join();
    if (text.isEmpty) usageException('pass --text or pipe content on stdin');
    final maxViews = int.tryParse(opt('max-views') ?? '1');
    final ttlHours = (int.tryParse(opt('ttl-hours') ?? '24') ?? 24).clamp(1, 720);
    final pwEnv = opt('password-env');
    final password = pwEnv != null ? Platform.environment[pwEnv] : opt('password');
    final created = await l.sends.create(
      title: title,
      text: text,
      notes: opt('notes'),
      password: password,
      maxViews: maxViews,
      ttl: Duration(hours: ttlHours),
    );
    out.result(
      {
        'id': created.summary.id,
        'share_url': created.shareUrl,
        'expires_at': created.summary.expiresAt,
        'max_views': created.summary.maxViews,
      },
      () => out.say(created.shareUrl),
      rawValue: created.shareUrl,
    );
    return 0;
  }
}

class _SendList extends LisoCommand {
  @override
  String get name => 'list';

  @override
  String get description => 'List active Sends owned by this account.';

  @override
  Future<int> run() async {
    final l = await ctx.unlocked();
    final sends = await l.sends.list();
    out.result(
      {
        'sends': [
          for (final s in sends)
            {
              'id': s.id,
              'views': s.views,
              'max_views': s.maxViews,
              'has_password': s.hasPassword,
              'expires_at': s.expiresAt,
            },
        ],
      },
      () {
        if (sends.isEmpty) {
          out.say('No active sends.');
          return;
        }
        out.table(
          ['ID', 'VIEWS', 'PASSWORD'],
          [
            for (final s in sends)
              [s.id, '${s.views}/${s.maxViews ?? "∞"}', s.hasPassword ? 'yes' : 'no'],
          ],
        );
      },
    );
    return 0;
  }
}

class _SendOpen extends LisoCommand {
  _SendOpen() {
    argParser
      ..addOption('password', help: 'Recipient passphrase if required (prefer --password-env).')
      ..addOption('password-env', help: 'Environment variable containing recipient passphrase.');
  }

  @override
  String get name => 'open';

  @override
  String get description => 'Fetch and decrypt a Send URL (<url>#k=<key>).';

  @override
  Future<int> run() async {
    final url = one('Send URL');
    final pwEnv = opt('password-env');
    final password = pwEnv != null ? Platform.environment[pwEnv] : opt('password');
    final payload = await SendService.fetchShareUrl(
      url,
      password: password,
    );
    out.result(
      payload.toJson(),
      () => out.say(payload.text),
      rawValue: payload.text,
    );
    return 0;
  }
}

class _SendDelete extends LisoCommand {
  @override
  String get name => 'delete';

  @override
  String get description => 'Revoke and immediately delete an active Send by id.';

  @override
  Future<int> run() async {
    final id = one('Send id');
    final l = await ctx.unlocked();
    await l.sends.delete(id);
    out.result({'ok': true}, () => out.say('Send deleted.'));
    return 0;
  }
}

/// `liso sign` — sign text with this account's hybrid Ed25519+ML-DSA-65 identity keys.
class SignCommand extends LisoCommand {
  SignCommand() {
    argParser.addOption('message', abbr: 'm', help: 'Message to sign (or read stdin).');
  }

  @override
  String get name => 'sign';

  @override
  String get description => 'Sign a message with your post-quantum (Ed25519+ML-DSA-65) Liso identity keys.';

  @override
  Future<int> run() async {
    final l = await ctx.unlocked();
    final msg = opt('message') ?? utf8.decode(await ctx.io.readAllStdin());
    if (msg.isEmpty) usageException('pass --message or pipe stdin');
    final armored = l.signing.signText(msg);
    out.result(
      {
        'signed': armored,
        'alg': 'ed25519+ml-dsa-65',
        'quantum_safe': true,
        'signer': l.lisoId,
        'pubkey': l.signing.publicKeyB64Url,
        'pq_pubkey': l.signing.pqPublicKeyB64Url,
      },
      () => out.say(armored),
      rawValue: armored,
    );
    return 0;
  }
}

/// `liso verify` — verify an armored post-quantum (`ed25519+ml-dsa-65`) Liso signed message (no unlock required).
class VerifyCommand extends LisoCommand {
  VerifyCommand() {
    argParser
      ..addOption('pubkey', help: 'Expected base64url Ed25519 public key.')
      ..addOption('pq-pubkey', help: 'Expected base64url ML-DSA-65 public key.');
  }

  @override
  String get name => 'verify';

  @override
  String get description => 'Verify an armored post-quantum (Ed25519+ML-DSA-65) Liso signed message.';

  @override
  Future<int> run() async {
    await cr.ready();
    final input = rest.isNotEmpty
        ? File(rest.first).readAsStringSync()
        : utf8.decode(await ctx.io.readAllStdin());
    final res = SigningService.verifyText(
      input,
      expectedPublicKey: opt('pubkey'),
      expectedPqPublicKey: opt('pq-pubkey'),
    );
    out.result(
      {
        'valid': true,
        'alg': res.alg,
        'quantum_safe': res.quantumSafe,
        'signer': res.signer,
        'pubkey': res.publicKey,
        'pq_pubkey': res.pqPublicKey,
        'message': res.message,
      },
      () => out.say('Valid ${res.alg} signature (post-quantum verified) from ${res.signer} (${res.publicKey})'),
      rawValue: res.message,
    );
    return 0;
  }
}

/// `liso cxf export|import` — FIDO Credential Exchange Format v1 JSON.
class CxfCommand extends LisoGroup {
  CxfCommand() {
    addSubcommand(_CxfExport());
    addSubcommand(_CxfImport());
  }

  @override
  String get name => 'cxf';

  @override
  String get description =>
      'Export or import credentials in FIDO Credential Exchange Format (CXF v1).';
}

class _CxfExport extends LisoCommand {
  _CxfExport() {
    argParser.addOption('output', abbr: 'o', help: 'Write CXF JSON to file (default stdout).');
  }

  @override
  String get name => 'export';

  @override
  String get description => 'Export the personal vault as FIDO CXF v1 JSON.';

  @override
  Future<int> run() async {
    final l = await ctx.unlocked();
    final doc = l.exchange.exportCxf();
    final text = const JsonEncoder.withIndent('  ').convert(doc);
    final path = opt('output');
    if (path != null) {
      File(path).writeAsStringSync('$text\n');
      out.result({'ok': true, 'path': path}, () => out.say('Exported CXF to $path'));
    } else {
      out.result(doc, () => out.say(text), rawValue: text);
    }
    return 0;
  }
}

class _CxfImport extends LisoCommand {
  @override
  String get name => 'import';

  @override
  String get description => 'Import a FIDO CXF v1 JSON file into the personal vault.';

  @override
  Future<int> run() async {
    final path = one('CXF JSON file path');
    final l = await ctx.unlocked();
    final content = File(path).readAsStringSync();
    final res = await l.exchange.importCxf(content);
    out.result(
      {
        'imported': res.imported,
        'skipped': res.skipped,
        'folders_created': res.foldersCreated,
      },
      () => out.say('Imported ${res.imported} items (${res.foldersCreated} folders created).'),
    );
    return 0;
  }
}
