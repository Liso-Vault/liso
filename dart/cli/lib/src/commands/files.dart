// SPDX-License-Identifier: Apache-2.0
import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:liso_contracts/liso_contracts.dart';
import 'package:liso_sdk/liso_sdk.dart';
import 'package:path/path.dart' as p;

import '../command.dart';
import '../config.dart';
import '../item_input.dart';
import '../items_view.dart';
import '../output.dart';

/// `liso file list|get|upload|rename|move|delete`: encrypted files (PLAN §6.6).
class FileCommand extends LisoGroup {
  FileCommand() {
    addSubcommand(_FileList());
    addSubcommand(_FileGet());
    addSubcommand(_FileUpload());
    addSubcommand(_FileRename());
    addSubcommand(_FileMove());
    addSubcommand(_FileDelete());
  }
  @override
  String get name => 'file';
  @override
  String get description =>
      'List, download, upload, rename, move or delete encrypted files.';
}

Map<String, Object?> fileSummary(
  Liso l,
  String vaultId,
  FileManifestRecord m,
) => {
  'id': m.fileId,
  'name': m.nameValue,
  'mime': m.mime,
  'size': m.size,
  'folder_id': l.files.folderOf(vaultId, m),
  'folder': folderName(l, vaultId, l.files.folderOf(vaultId, m)),
  'vault_id': vaultId,
  'vault': vaultLabel(l, vaultId),
  'created_at': m.createdAt,
};

abstract class _FileLookup extends LisoCommand {
  _FileLookup() {
    argParser.addOption('vault', help: 'Only look in this vault (id or name).');
  }

  /// A file by id or exact name (case-insensitive).
  Future<(Liso, String, FileManifestRecord)> lookup(String q) async {
    final l = await ctx.unlocked();
    final v = opt('vault');
    final vaults = v == null
        ? [for (final x in l.engine.vaults) x.vaultId]
        : [resolveVault(l, v)];
    final hits = <(String, FileManifestRecord)>[];
    for (final vid in vaults) {
      for (final m in l.files.list(vid)) {
        if (m.fileId == q) return (l, vid, m);
        if (m.nameValue.toLowerCase() == q.toLowerCase()) hits.add((vid, m));
      }
    }
    if (hits.isEmpty) {
      throw CliException(ExitCodes.notFound, 'no file matches "$q"');
    }
    if (hits.length > 1) {
      throw CliException(
        ExitCodes.ambiguous,
        '${hits.length} files match "$q"; use an id',
        details: [
          for (final h in hits.take(20))
            {'id': h.$2.fileId, 'title': h.$2.nameValue},
        ],
      );
    }
    return (l, hits.single.$1, hits.single.$2);
  }
}

String _size(int n) => n < 1024
    ? '$n B'
    : n < 1024 * 1024
    ? '${(n / 1024).toStringAsFixed(1)} KiB'
    : '${(n / 1048576).toStringAsFixed(1)} MiB';

class _FileList extends LisoCommand {
  _FileList() {
    argParser
      ..addOption('vault', help: 'Vault id or name (default: all).')
      ..addOption(
        'folder',
        help: 'Only files in this folder (id or name; none: the vault root).',
      )
      ..addOption('search', abbr: 's', help: 'Match file names.');
  }
  @override
  String get name => 'list';
  @override
  String get description => 'List files (names, sizes, folders).';

  @override
  Future<int> run() async {
    final l = await ctx.unlocked();
    final v = opt('vault');
    final vaults = v == null
        ? [for (final x in l.engine.vaults) x.vaultId]
        : [resolveVault(l, v)];
    final q = opt('search')?.toLowerCase();
    final folder = opt('folder');
    final rows = <Map<String, Object?>>[];
    for (final vid in vaults) {
      String? fid;
      if (folder != null && folder != 'none') {
        final f = resolveFolder(l, vid, folder);
        if (f == null) continue;
        fid = f.id;
      }
      for (final m in l.files.list(vid)) {
        if (folder != null && l.files.folderOf(vid, m) != fid) continue;
        if (q != null && !m.nameValue.toLowerCase().contains(q)) continue;
        rows.add(fileSummary(l, vid, m));
      }
    }
    out.result(
      rows,
      () => out.table(
        ['ID', 'NAME', 'SIZE', 'FOLDER', 'VAULT'],
        [
          for (final r in rows)
            [
              '${r['id']}',
              sanitizeText('${r['name']}'),
              _size(r['size']! as int),
              sanitizeText('${r['folder'] ?? ''}'),
              sanitizeText('${r['vault']}'),
            ],
        ],
      ),
    );
    return 0;
  }
}

class _FileGet extends _FileLookup {
  _FileGet() {
    argParser
      ..addOption(
        'output',
        abbr: 'o',
        help: 'Write to this file (mode 0600; default: the file name in the current folder; - for stdout).',
      )
      ..addFlag('force', negatable: false, help: 'Overwrite the output file.');
  }
  @override
  String get name => 'get';
  @override
  String get description => 'Download and decrypt a file.';
  @override
  String get invocation => 'liso file get <id|name> [--output <path|->]';

  @override
  Future<int> run() async {
    final (l, vid, m) = await lookup(one('file id or name'));
    final bytes = await l.files.download(vid, m.fileId);
    final o =
        opt('output') ??
        p.basename(m.nameValue.replaceAll(RegExp(r'[/\\]'), '_'));
    if (o == '-') {
      final sink = ctx.io.out;
      if (sink is IOSink) {
        sink.add(bytes);
      } else {
        sink.write(String.fromCharCodes(bytes));
      }
      return 0;
    }
    final f = File(o);
    if (f.existsSync() && !flag('force')) {
      throw CliException(
        ExitCodes.error,
        '$o exists (pass --force to overwrite)',
      );
    }
    f.parent.createSync(recursive: true);
    f.writeAsBytesSync(const [], flush: true);
    restrictPermissions(o);
    f.writeAsBytesSync(bytes, flush: true);
    out.result(
      {'id': m.fileId, 'output': o, 'size': bytes.length},
      () => out.say('Saved ${m.fileId} to $o'),
      rawValue: o,
    );
    return 0;
  }
}

class _FileUpload extends LisoCommand {
  _FileUpload() {
    argParser
      ..addOption('name', help: 'Name in the vault (default: the file name).')
      ..addOption('vault', help: 'Vault id or name (default: personal vault).')
      ..addOption('folder', help: 'Folder id or name.')
      ..addOption('mime', help: 'MIME type (default: from the extension).')
      ..addOption(
        'item',
        help: 'Also attach the file to this item (id or search).',
      );
  }
  @override
  String get name => 'upload';
  @override
  String get description =>
      'Encrypt and upload a file (- reads stdin; needs --name).';
  @override
  String get invocation =>
      'liso file upload <path|-> [--name <name>] [--folder <folder>] [--item <item>]';

  @override
  Future<int> run() async {
    final path = one('file path (or -)');
    final Uint8List bytes;
    if (path == '-') {
      bytes = Uint8List.fromList(await ctx.io.readAllStdin());
    } else {
      final f = File(path);
      if (!f.existsSync()) {
        throw CliException(ExitCodes.notFound, 'no file $path');
      }
      bytes = f.readAsBytesSync();
    }
    final name =
        opt('name') ??
        (path == '-'
            ? usageException('--name is required with -')
            : p.basename(path));
    final l = await ctx.unlocked();
    final vid = opt('vault') == null
        ? l.personalVaultId
        : resolveVault(l, opt('vault')!);
    String? folderId;
    if (opt('folder') case final f?) {
      folderId =
          (resolveFolder(l, vid, f) ??
                  (throw CliException(ExitCodes.notFound, 'no folder "$f"')))
              .id;
    }
    final m = await l.files.upload(
      vid,
      bytes,
      name: name,
      mime: opt('mime') ?? guessMime(name),
      folderId: folderId,
    );
    if (opt('item') case final q?) {
      final vi = resolveItem(l, q, l.items.list(vaultId: vid));
      await l.files.attach(vid, vi.item.id, m.fileId);
    }
    await pushChanges(ctx, l);
    out.result(
      fileSummary(l, vid, m),
      () => out.say('Uploaded ${m.fileId} (${_size(m.size)})'),
      rawValue: m.fileId,
    );
    return 0;
  }
}

/// A MIME type from the file extension (common types only).
String guessMime(String name) => switch (p.extension(name).toLowerCase()) {
  '.txt' || '.md' || '.log' => 'text/plain',
  '.json' => 'application/json',
  '.csv' => 'text/csv',
  '.pdf' => 'application/pdf',
  '.png' => 'image/png',
  '.jpg' || '.jpeg' => 'image/jpeg',
  '.gif' => 'image/gif',
  '.webp' => 'image/webp',
  '.zip' => 'application/zip',
  '.pem' || '.key' || '.pub' => 'application/x-pem-file',
  '.xml' => 'application/xml',
  '.html' || '.htm' => 'text/html',
  _ => 'application/octet-stream',
};

class _FileRename extends _FileLookup {
  @override
  String get name => 'rename';
  @override
  String get description => 'Rename a file.';
  @override
  String get invocation => 'liso file rename <id|name> <new-name>';

  @override
  Future<int> run() async {
    if (rest.length != 2) usageException('expected <file> <new-name>');
    final (l, vid, m) = await lookup(rest[0]);
    final n = await l.files.rename(vid, m.fileId, rest[1]);
    await pushChanges(ctx, l);
    out.result(
      fileSummary(l, vid, n),
      () => out.say('Renamed ${n.fileId}'),
      rawValue: n.fileId,
    );
    return 0;
  }
}

class _FileMove extends _FileLookup {
  _FileMove() {
    argParser.addOption(
      'folder',
      help: 'Target folder id or name (none: the vault root).',
    );
  }
  @override
  String get name => 'move';
  @override
  String get description => 'Move a file to another folder of its vault.';
  @override
  String get invocation => 'liso file move <id|name> --folder <folder|none>';

  @override
  Future<int> run() async {
    final (l, vid, m) = await lookup(one('file id or name'));
    final f = opt('folder') ?? usageException('--folder is required');
    final folderId = f == 'none'
        ? null
        : (resolveFolder(l, vid, f) ??
                  (throw CliException(ExitCodes.notFound, 'no folder "$f"')))
              .id;
    final n = await l.files.move(vid, m.fileId, folderId);
    await pushChanges(ctx, l);
    out.result(
      fileSummary(l, vid, n),
      () => out.say('Moved ${n.fileId}'),
      rawValue: n.fileId,
    );
    return 0;
  }
}

class _FileDelete extends _FileLookup {
  _FileDelete() {
    argParser.addFlag(
      'yes',
      abbr: 'y',
      negatable: false,
      help: 'Do not ask for confirmation.',
    );
  }
  @override
  String get name => 'delete';
  @override
  String get description => 'Delete a file for good.';
  @override
  String get invocation => 'liso file delete <id|name> [--yes]';

  @override
  Future<int> run() async {
    final (l, vid, m) = await lookup(one('file id or name'));
    if (!flag('yes')) {
      final ok =
          ctx.io.stdinIsTerminal &&
          await ctx.confirm('Delete "${sanitizeText(m.nameValue)}" for good?');
      if (!ok) {
        throw const CliException(
          ExitCodes.denied,
          'not confirmed (pass --yes)',
        );
      }
    }
    await l.files.delete(vid, m.fileId);
    await pushChanges(ctx, l);
    out.result(
      {'id': m.fileId, 'deleted': true},
      () => out.say('Deleted ${m.fileId}'),
      rawValue: m.fileId,
    );
    return 0;
  }
}
