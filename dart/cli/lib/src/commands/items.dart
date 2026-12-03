// SPDX-License-Identifier: Apache-2.0
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:liso_contracts/liso_contracts.dart';
import 'package:liso_sdk/liso_sdk.dart';

import '../command.dart';
import '../item_input.dart';
import '../items_view.dart';
import '../output.dart';
import '../plan.dart';

/// Items visible to the CLI, optionally limited to one vault.
List<VaultItem> _candidates(Liso l, {String? vault, bool trashed = false}) =>
    l.items.list(vaultId: vault == null ? null : resolveVault(l, vault), trashed: trashed);

// ---------------------------------------------------------------- list

class ListCommand extends LisoGroup {
  ListCommand() {
    addSubcommand(_ListItems());
    addSubcommand(_ListFolders());
    addSubcommand(_ListVaults());
    addSubcommand(_ListTemplates());
    addSubcommand(_ListItems(trashAlias: true));
  }
  @override
  String get name => 'list';
  @override
  String get description => 'List items, folders, vaults or templates.';
}

class _ListItems extends LisoCommand {
  _ListItems({this.trashAlias = false}) {
    argParser
      ..addOption('search', abbr: 's', help: 'Search titles, tags, URLs, notes and non-secret fields.')
      ..addOption('folder', help: 'Folder id or name.')
      ..addOption('vault', help: 'Vault id or name.')
      ..addOption('tag', help: 'Only items with this tag.')
      ..addOption('template', help: 'Only items made from this template id.')
      ..addOption('url', help: 'Only items for this site (domain and sub-domains).')
      ..addFlag('favorite', defaultsTo: null, help: 'Only favorites (--no-favorite: only the others).');
    if (!trashAlias) argParser.addFlag('trash', negatable: false, help: 'List trashed items instead.');
  }

  /// `liso list trash` = `liso list items --trash`.
  final bool trashAlias;
  @override
  String get name => trashAlias ? 'trash' : 'items';
  @override
  String get description => trashAlias ? 'List trashed items (same as `list items --trash`).' : 'List items (no secret values).';

  @override
  Future<int> run() async {
    final l = await ctx.unlocked();
    var items = _candidates(l, vault: opt('vault'), trashed: trashAlias || flag('trash'));
    final folder = opt('folder');
    if (folder != null) {
      items = [
        for (final vi in items)
          if (resolveFolder(l, vi.vaultId, folder)?.id case final id? when vi.item.folderId == id) vi,
      ];
    }
    final tag = opt('tag');
    if (tag != null) items = [for (final vi in items) if (vi.item.tags.contains(tag)) vi];
    final tpl = opt('template');
    if (tpl != null) items = [for (final vi in items) if (vi.item.template.templateId == tpl) vi];
    if (argResults!['favorite'] case final bool fav) items = [for (final vi in items) if (vi.item.favorite == fav) vi];
    if (opt('url') case final u?) {
      String? host(String x) {
        final h = Uri.tryParse(x.contains('://') ? x : 'https://$x')?.host.toLowerCase();
        return h == null || h.isEmpty ? null : (h.startsWith('www.') ? h.substring(4) : h);
      }

      final want = host(u) ?? usageException('--url is not a URL or host');
      items = [
        for (final vi in items)
          if ([...vi.item.urls.map((x) => x.url), ?itemUri(vi.item)].map(host).any(
            (h) => h != null && (h == want || h.endsWith('.$want') || want.endsWith('.$h')),
          ))
            vi,
      ];
    }
    final q = opt('search');
    if (q != null) items = searchItems(l, q, items);
    final rows = [for (final vi in items) itemSummary(l, vi)];
    out.result(rows, () => out.table(
      ['ID', 'TITLE', 'FOLDER', 'TAGS', 'TEMPLATE'],
      [
        for (final r in rows)
          [
            r['id']! as String,
            r['title']! as String,
            (r['folder'] as String?) ?? '',
            (r['tags']! as List).join(','),
            r['template']! as String,
          ],
      ],
    ));
    return 0;
  }
}

class _ListFolders extends LisoCommand {
  _ListFolders() {
    argParser.addOption('vault', help: 'Vault id or name (default: all vaults).');
  }
  @override
  String get name => 'folders';
  @override
  String get description => 'List folders.';

  @override
  Future<int> run() async {
    final l = await ctx.unlocked();
    final v = opt('vault');
    final vaults = v == null ? [for (final x in l.engine.vaults) x.vaultId] : [resolveVault(l, v)];
    final rows = [
      for (final vid in vaults)
        for (final f in l.folders.list(vid))
          {'id': f.id, 'name': f.nameValue, 'parent_id': f.parentId, 'vault_id': vid},
    ];
    out.result(rows, () => out.table(
      ['ID', 'NAME', 'VAULT'],
      [for (final r in rows) ['${r['id']}', '${r['name']}', vaultLabel(l, '${r['vault_id']}')]],
    ));
    return 0;
  }
}

class _ListVaults extends LisoCommand {
  @override
  String get name => 'vaults';
  @override
  String get description => 'List vaults.';

  @override
  Future<int> run() async {
    final l = await ctx.unlocked();
    final rows = [
      for (final v in l.engine.vaults)
        {
          'id': v.vaultId,
          'name': l.sharing.vaultName(v.vaultId),
          'kind': v.kind,
          'role': v.role,
          'personal': v.vaultId == l.personalVaultId,
          'items': l.items.list(vaultId: v.vaultId).length,
        },
    ];
    out.result(rows, () => out.table(
      ['ID', 'NAME', 'KIND', 'ROLE', 'ITEMS'],
      [
        for (final r in rows)
          [r['id']! as String, (r['name'] as String?) ?? '', r['kind']! as String, r['role']! as String, '${r['items']}'],
      ],
    ));
    return 0;
  }
}

class _ListTemplates extends LisoCommand {
  @override
  String get name => 'templates';
  @override
  String get description => 'List item templates from installed packs.';

  @override
  Future<int> run() async {
    final rows = [
      for (final t in ctx.packs.templates)
        if (!t.schemaOnly)
          {'id': t.id, 'title': t.title, 'pack': t.packId, 'category': t.category},
    ];
    out.result(rows, () => out.table(
      ['ID', 'TITLE', 'PACK'],
      [for (final r in rows) ['${r['id']}', '${r['title']}', '${r['pack']}']],
    ));
    return 0;
  }
}

// ---------------------------------------------------------------- get

class GetCommand extends LisoGroup {
  GetCommand() {
    addSubcommand(_GetItem());
    for (final k in _GetValue.kinds.keys) {
      addSubcommand(_GetValue(k));
    }
    addSubcommand(_GetField());
    addSubcommand(_GetTemplate());
    addSubcommand(_GetExposed());
  }
  @override
  String get name => 'get';
  @override
  String get description => 'Get an item or one of its values by id or search text.';
}

abstract class _ItemLookup extends LisoCommand {
  _ItemLookup() {
    argParser.addOption('vault', help: 'Only look in this vault (id or name).');
  }

  Future<(Liso, VaultItem)> lookup(String query) async {
    final l = await ctx.unlocked();
    return (l, resolveItem(l, query, _candidates(l, vault: opt('vault'))));
  }
}

class _GetItem extends _ItemLookup {
  _GetItem() {
    argParser.addFlag('reveal', negatable: false, help: 'Show secret values in the human output.');
  }
  @override
  String get name => 'item';
  @override
  String get description => 'Show an item with its fields (JSON includes secret values).';
  @override
  String get invocation => 'liso get item <id|search>';

  @override
  Future<int> run() async {
    final (l, vi) = await lookup(one('item id or search text'));
    final full = itemFull(l, vi);
    out.result(full, () {
      out.say('${sanitizeText('${full['title']}', max: 500)}  (${full['id']})');
      out.say('template: ${full['template']}   vault: ${sanitizeText('${full['vault']}')}'
          '${full['folder'] == null ? '' : '   folder: ${sanitizeText('${full['folder']}')}'}');
      if ((full['tags']! as List).isNotEmpty) out.say('tags: ${sanitizeText((full['tags']! as List).join(', '), max: 1000)}');
      for (final f in (full['fields']! as List).cast<Map<String, Object?>>()) {
        final v = f['value'];
        if (v == null || v == '' || (v is List && v.isEmpty)) continue;
        final shown = f['sensitive'] == true && !flag('reveal')
            ? '********'
            : (v is String ? v : jsonEncode(v));
        out.say('${sanitizeText('${f['label']}', max: 80)}: ${sanitizeText(shown, max: 4000, multiline: true)}');
      }
      for (final u in (full['urls']! as List)) {
        out.say('url: ${sanitizeText('$u', max: 2000)}');
      }
      if ((full['notes']! as String).isNotEmpty) {
        out.say('notes:\n${sanitizeText(full['notes']! as String, max: 100000, multiline: true)}');
      }
    });
    return 0;
  }
}

class _GetValue extends _ItemLookup {
  _GetValue(this.kind);

  static final Map<String, String> kinds = {
    'password': 'the password (or secret, PIN, seed)',
    'username': 'the username or email',
    'totp': 'the current TOTP code',
    'notes': 'the notes',
    'uri': 'the first URL',
  };

  final String kind;
  @override
  String get name => kind;
  @override
  String get description => 'Print ${kinds[kind]} of an item.';
  @override
  String get invocation => 'liso get $kind <id|search>';

  @override
  Future<int> run() async {
    final (l, vi) = await lookup(one('item id or search text'));
    final i = vi.item;
    String? value;
    int? remaining;
    switch (kind) {
      case 'password':
        value = itemPassword(i);
      case 'username':
        value = itemUsername(l, i);
      case 'notes':
        value = itemNotes(i);
      case 'uri':
        value = itemUri(i);
      case 'totp':
        final t = itemTotp(i);
        if (t != null) {
          await ctx.plan.requireTotp();
          final now = totpNow(t);
          value = now.code;
          remaining = now.remaining;
        }
    }
    if (value == null) {
      throw CliException(ExitCodes.notFound, 'item "${sanitizeText(i.title)}" has no $kind');
    }
    out.result(
      {'id': i.id, kind: value, 'seconds_remaining': ?remaining},
      () => ctx.io.out.writeln(value),
      rawValue: value,
    );
    return 0;
  }
}

class _GetField extends _ItemLookup {
  @override
  String get name => 'field';
  @override
  String get description => 'Print one field value by key or label.';
  @override
  String get invocation => 'liso get field <id|search> <field>';

  @override
  Future<int> run() async {
    if (rest.length != 2) usageException('expected <item> <field>');
    final (l, vi) = await lookup(rest[0]);
    final name = rest[1];
    final dot = name.lastIndexOf('.');
    if (findField(l, vi.item, name) == null && dot > 0) {
      // `address.city`: one part of an address field
      final base = findField(l, vi.item, name.substring(0, dot));
      final part = name.substring(dot + 1).trim().toLowerCase();
      if (base != null && base.type == 'address' && addressParts.contains(part)) {
        final value = fieldValue(base);
        final v = value is Map && value[part] is String ? value[part]! as String : '';
        out.result({'id': vi.item.id, 'field': '${base.id}.$part', 'value': v},
            () => ctx.io.out.writeln(v), rawValue: v);
        return 0;
      }
    }
    final f = findField(l, vi.item, name) ??
        (throw CliException(ExitCodes.notFound, 'no field "$name"'));
    var v = fieldValue(f);
    if (f.type == 'totp' && v is Map<String, Object?>) {
      // Free plan: the stored seed, not a code (store yes, generate no)
      if (await ctx.plan.totpAllowed()) {
        v = totpNow(TotpValue.fromJson(v)).code;
      } else {
        v = Otp.formatTotpUri(TotpValue.fromJson(v));
        ctx.printer.note('note: $totpPremiumMessage; showing the stored TOTP secret');
      }
    }
    out.result({'id': vi.item.id, 'field': f.id, 'value': v},
        () => ctx.io.out.writeln(v is String ? v : jsonEncode(v)), rawValue: v is String ? v : jsonEncode(v));
    return 0;
  }
}

/// `liso get exposed`: how often the item's password appears in known breaches (HIBP range API,
/// k-anonymity: only the first 5 hex characters of its SHA-1 leave this machine).
class _GetExposed extends _ItemLookup {
  @override
  String get name => 'exposed';
  @override
  String get description => 'How often the password appears in breaches (Have I Been Pwned, k-anonymity).';
  @override
  String get invocation => 'liso get exposed <id|search>';

  @override
  Future<int> run() async {
    final (l, vi) = await lookup(one('item id or search text'));
    await ctx.plan.requireHealth();
    final pw = itemPassword(vi.item) ??
        (throw CliException(ExitCodes.notFound, 'item "${sanitizeText(vi.item.title)}" has no password'));
    final client = HibpClient(httpClient: ctx.overrides.httpClient, userAgent: 'liso-cli');
    final int n;
    try {
      n = await client.pwnedCount(pw);
    } finally {
      if (ctx.overrides.httpClient == null) client.close();
    }
    out.result({'id': vi.item.id, 'exposed': n > 0, 'breach_count': n},
        () => out.say(n == 0 ? 'Not found in known breaches.' : 'Found $n time(s) in known breaches: change this password.'),
        rawValue: '$n');
    return 0;
  }
}

class _GetTemplate extends LisoCommand {
  @override
  String get name => 'template';
  @override
  String get description => 'Print a JSON skeleton for `liso create item --json`.';
  @override
  String get invocation => 'liso get template <template-id>';

  @override
  Future<int> run() async {
    final id = one('template id');
    final t = ctx.packs.template(id) ?? (throw CliException(ExitCodes.notFound, 'no template $id'));
    out.printJson({
      'template': t.id,
      'title': '',
      'folder': null,
      'tags': <String>[],
      'urls': <String>[],
      'notes': '',
      'fields': {
        for (final f in t.fields)
          if (f.key != null && !f.isLayout)
            f.key!: f.type == 'address' ? {for (final p in addressParts) p: ''} : '',
      },
    });
    return 0;
  }
}

// ---------------------------------------------------------------- create / edit

void _addItemFlags(LisoCommand c, {required bool create}) {
  c.argParser
    ..addOption('json', help: 'Item JSON from a file, or - for stdin (see `liso get template`).', valueHelp: 'FILE|-')
    ..addOption('title')
    // Values may contain commas (addresses, notes, JSON): never split them.
    ..addMultiOption('field',
        help: 'key=value, key=@file or key=@- (stdin). Template key or label; '
            'address parts as address.city=... (street1, street2, city, state, zip, country).',
        valueHelp: 'K=V',
        splitCommas: false)
    ..addMultiOption('secret',
        help: 'Like --field; an unknown key becomes a hidden custom field.', valueHelp: 'K=V', splitCommas: false)
    ..addMultiOption('generate', help: 'Generate a password for this field.', valueHelp: 'FIELD')
    ..addOption('folder', help: 'Folder id or name${create ? '' : ' (none to remove)'}.')
    ..addMultiOption('url')
    ..addOption('notes')
    ..addFlag('favorite', defaultsTo: null, help: 'Mark as a favorite (--no-favorite: unmark).');
  if (create) {
    c.argParser
      ..addOption('template', abbr: 't', help: 'Template id (default liso.login).')
      ..addOption('vault', help: 'Vault id or name (default: personal vault).')
      ..addMultiOption('tag');
  } else {
    c.argParser
      ..addOption('vault', help: 'Only look in this vault (id or name).')
      ..addMultiOption('add-tag')
      ..addMultiOption('remove-tag');
  }
}

Future<ItemInput> _readInput(LisoCommand c, {required bool create}) async {
  final input = ItemInput();
  final j = c.opt('json');
  if (j != null) {
    final text = j == '-' ? utf8.decode(await c.ctx.io.readAllStdin()) : File(j).readAsStringSync();
    final decoded = jsonDecode(text);
    if (decoded is! Map<String, Object?>) throw const FormatException('item JSON must be an object');
    input.applyJson(decoded);
  }
  if (c.opt('title') case final t?) input.title = t;
  for (final f in c.multi('field')) {
    input.fields.add(await parseAssignment(c.ctx, f));
  }
  for (final f in c.multi('secret')) {
    input.fields.add(await parseAssignment(c.ctx, f, secret: true));
  }
  input.generate.addAll(c.multi('generate'));
  if (c.opt('folder') case final f?) {
    if (!create && f == 'none') {
      input.clearFolder = true;
    } else {
      input.folder = f;
    }
  }
  if (c.multi('url').isNotEmpty) input.urls = c.multi('url');
  if (c.opt('notes') case final n?) input.notes = n;
  if (c.argResults!['favorite'] case final bool f) input.favorite = f;
  if (create) {
    if (c.opt('template') case final t?) input.template = t;
    if (c.opt('vault') case final v?) input.vault = v;
    if (c.multi('tag').isNotEmpty) input.tags = c.multi('tag');
  } else {
    input.addTags.addAll(c.multi('add-tag'));
    input.removeTags.addAll(c.multi('remove-tag'));
  }
  return input;
}

class CreateCommand extends LisoGroup {
  CreateCommand() {
    addSubcommand(_CreateItem());
    addSubcommand(_CreateFolder());
  }
  @override
  String get name => 'create';
  @override
  String get description => 'Create an item or folder.';
}

class _CreateItem extends LisoCommand {
  _CreateItem() {
    _addItemFlags(this, create: true);
  }
  @override
  String get name => 'item';
  @override
  String get description => 'Create an item from flags or template JSON.';

  @override
  Future<int> run() async {
    final input = await _readInput(this, create: true);
    final l = await ctx.unlocked();
    final title = input.title;
    if (title == null || title.trim().isEmpty) usageException('--title (or "title" in the JSON) is required');
    final vaultId = input.vault == null ? l.personalVaultId : resolveVault(l, input.vault!);
    final templateId = input.template ?? 'liso.login';
    var item = l.items.newItem(templateId: templateId, title: title);
    item = applyItemInput(l, item, input, vaultId: vaultId);
    final saved = await l.items.save(vaultId, item);
    await pushChanges(ctx, l);
    final summary = itemSummary(l, VaultItem(vaultId, saved));
    out.result(summary, () => out.say('Created ${saved.id}'), rawValue: saved.id);
    return 0;
  }
}

class _CreateFolder extends LisoCommand {
  _CreateFolder() {
    argParser
      ..addOption('vault', help: 'Vault id or name (default: personal vault).')
      ..addOption('parent', help: 'Parent folder id or name.');
  }
  @override
  String get name => 'folder';
  @override
  String get description => 'Create a folder.';
  @override
  String get invocation => 'liso create folder <name>';

  @override
  Future<int> run() async {
    final name = one('folder name');
    final l = await ctx.unlocked();
    final vaultId = opt('vault') == null ? l.personalVaultId : resolveVault(l, opt('vault')!);
    String? parent;
    if (opt('parent') case final p?) {
      parent = (resolveFolder(l, vaultId, p) ?? (throw CliException(ExitCodes.notFound, 'no folder "$p"'))).id;
    }
    final f = await l.folders.create(vaultId, name, parentId: parent);
    await pushChanges(ctx, l);
    out.result({'id': f.id, 'name': f.nameValue, 'vault_id': vaultId}, () => out.say('Created folder ${f.id}'), rawValue: f.id);
    return 0;
  }
}

class EditCommand extends LisoGroup {
  EditCommand() {
    addSubcommand(_EditItem());
    addSubcommand(_EditFolder());
  }
  @override
  String get name => 'edit';
  @override
  String get description => 'Edit an item or a folder.';
}

class _EditFolder extends LisoCommand {
  _EditFolder() {
    argParser
      ..addOption('name', help: 'New name.')
      ..addOption('parent', help: 'New parent folder id or name (none: top level).')
      ..addOption('vault', help: 'Vault id or name (default: personal vault).');
  }
  @override
  String get name => 'folder';
  @override
  String get description => 'Rename a folder or move it under another folder.';
  @override
  String get invocation => 'liso edit folder <id|name> [--name <new>] [--parent <folder|none>]';

  @override
  Future<int> run() async {
    final q = one('folder id or name');
    if (opt('name') == null && opt('parent') == null) usageException('pass --name and/or --parent');
    final l = await ctx.unlocked();
    final vaultId = opt('vault') == null ? l.personalVaultId : resolveVault(l, opt('vault')!);
    final f = resolveFolder(l, vaultId, q) ?? (throw CliException(ExitCodes.notFound, 'no folder "$q"'));
    String? parent;
    var clear = false;
    if (opt('parent') case final pa?) {
      if (pa == 'none') {
        clear = true;
      } else {
        parent = (resolveFolder(l, vaultId, pa) ?? (throw CliException(ExitCodes.notFound, 'no folder "$pa"'))).id;
        // refuse cycles: the new parent may not be inside this folder
        for (String? x = parent; x != null; x = l.folders.get(vaultId, x)?.parentId) {
          if (x == f.id) throw const CliException(ExitCodes.usage, 'a folder cannot move inside itself');
        }
      }
    }
    final n = await l.folders.update(vaultId, f.id, name: opt('name'), parentId: parent, clearParent: clear);
    await pushChanges(ctx, l);
    out.result({'id': n.id, 'name': n.nameValue, 'parent_id': n.parentId, 'vault_id': vaultId},
        () => out.say('Updated folder ${n.id}'), rawValue: n.id);
    return 0;
  }
}

// ---------------------------------------------------------------- move

class MoveCommand extends LisoGroup {
  MoveCommand() {
    addSubcommand(_MoveItem());
  }
  @override
  String get name => 'move';
  @override
  String get description => 'Move an item to another folder or vault.';
}

class _MoveItem extends LisoCommand {
  _MoveItem() {
    argParser
      ..addOption('folder', help: 'Target folder id or name (none: no folder).')
      ..addOption('to-vault', help: 'Target vault id or name (the item gets a new id there).')
      ..addOption('vault', help: 'Only look for the item in this vault.')
      ..addFlag('yes', abbr: 'y', negatable: false, help: 'Do not ask before moving into a shared vault.');
  }
  @override
  String get name => 'item';
  @override
  String get description => 'Move an item to a folder and/or another vault.';
  @override
  String get invocation => 'liso move item <id|search> [--folder <folder|none>] [--to-vault <vault>]';

  @override
  Future<int> run() async {
    final query = one('item id or search text');
    if (opt('folder') == null && opt('to-vault') == null) usageException('pass --folder and/or --to-vault');
    final l = await ctx.unlocked();
    final vi = resolveItem(l, query, _candidates(l, vault: opt('vault')));
    final target = opt('to-vault') == null ? vi.vaultId : resolveVault(l, opt('to-vault')!);
    String? folderId = target == vi.vaultId ? vi.item.folderId : null;
    if (opt('folder') case final f?) {
      folderId = f == 'none'
          ? null
          : (resolveFolder(l, target, f) ?? (throw CliException(ExitCodes.notFound, 'no folder "$f" in the target vault'))).id;
    }
    var id = vi.item.id;
    if (target != vi.vaultId) {
      if (l.engine.vault(target).kind == VaultKind.shared.wire && !flag('yes')) {
        final ok = ctx.io.stdinIsTerminal &&
            await ctx.confirm('Move "${sanitizeText(vi.item.title)}" into the shared vault "${sanitizeText(vaultLabel(l, target))}"? Its members will see it.');
        if (!ok) throw const CliException(ExitCodes.denied, 'not confirmed (pass --yes)');
      }
      id = (await l.items.moveToVault(vi.vaultId, vi.item.id, target)).id;
      if (folderId != null) await l.items.moveToFolder(target, id, folderId);
    } else {
      await l.items.moveToFolder(target, id, folderId);
    }
    await pushChanges(ctx, l);
    out.result({'id': id, 'vault_id': target, 'folder_id': folderId, if (id != vi.item.id) 'previous_id': vi.item.id},
        () => out.say('Moved ${vi.item.id}${id == vi.item.id ? '' : ' (new id $id)'}'), rawValue: id);
    return 0;
  }
}

class _EditItem extends LisoCommand {
  _EditItem() {
    _addItemFlags(this, create: false);
  }
  @override
  String get name => 'item';
  @override
  String get description => 'Change fields, title, tags, folder, URLs or notes of an item.';
  @override
  String get invocation => 'liso edit item <id|search> [options]';

  @override
  Future<int> run() async {
    final query = one('item id or search text');
    final input = await _readInput(this, create: false);
    final l = await ctx.unlocked();
    final vi = resolveItem(l, query, _candidates(l, vault: opt('vault')));
    final next = applyItemInput(l, vi.item, input, vaultId: vi.vaultId);
    final saved = await l.items.save(vi.vaultId, next);
    await pushChanges(ctx, l);
    out.result(itemSummary(l, VaultItem(vi.vaultId, saved)), () => out.say('Updated ${saved.id}'));
    return 0;
  }
}

// ---------------------------------------------------------------- delete / restore

class DeleteCommand extends LisoGroup {
  DeleteCommand() {
    addSubcommand(_DeleteItem());
    addSubcommand(_DeleteFolder());
  }
  @override
  String get name => 'delete';
  @override
  String get description => 'Move an item to the trash, delete it for good, or delete a folder.';
}

class _DeleteItem extends LisoCommand {
  _DeleteItem() {
    argParser
      ..addFlag('permanent', negatable: false, help: 'Delete for good instead of moving to the trash.')
      ..addFlag('yes', abbr: 'y', negatable: false, help: 'Do not ask for confirmation.')
      ..addOption('vault', help: 'Only look in this vault (id or name).');
  }
  @override
  String get name => 'item';
  @override
  String get description => 'Trash an item (or --permanent).';
  @override
  String get invocation => 'liso delete item <id|search> [--permanent]';

  @override
  Future<int> run() async {
    final query = one('item id or search text');
    final l = await ctx.unlocked();
    final all = [..._candidates(l, vault: opt('vault')), if (flag('permanent')) ..._candidates(l, vault: opt('vault'), trashed: true)];
    final vi = resolveItem(l, query, all);
    if (flag('permanent')) {
      if (!flag('yes')) {
        final ok = ctx.io.stdinIsTerminal &&
            await ctx.confirm('Delete "${sanitizeText(vi.item.title)}" permanently?');
        if (!ok) throw const CliException(ExitCodes.denied, 'not confirmed (pass --yes)');
      }
      await l.items.deletePermanently(vi.vaultId, vi.item.id);
    } else {
      await l.items.trash(vi.vaultId, vi.item.id);
    }
    await pushChanges(ctx, l);
    out.result({'id': vi.item.id, 'deleted': true, 'permanent': flag('permanent')},
        () => out.say(flag('permanent') ? 'Deleted ${vi.item.id}' : 'Moved ${vi.item.id} to the trash'));
    return 0;
  }
}

class _DeleteFolder extends LisoCommand {
  _DeleteFolder() {
    argParser.addOption('vault', help: 'Vault id or name (default: personal vault).');
  }
  @override
  String get name => 'folder';
  @override
  String get description => 'Delete a folder (its items move to the parent folder).';
  @override
  String get invocation => 'liso delete folder <id|name>';

  @override
  Future<int> run() async {
    final q = one('folder id or name');
    final l = await ctx.unlocked();
    final vaultId = opt('vault') == null ? l.personalVaultId : resolveVault(l, opt('vault')!);
    final f = resolveFolder(l, vaultId, q) ?? (throw CliException(ExitCodes.notFound, 'no folder "$q"'));
    await l.folders.delete(vaultId, f.id);
    await pushChanges(ctx, l);
    out.result({'id': f.id, 'deleted': true}, () => out.say('Deleted folder ${f.id}'));
    return 0;
  }
}

class RestoreCommand extends LisoCommand {
  RestoreCommand() {
    argParser.addOption('vault', help: 'Only look in this vault (id or name).');
  }
  @override
  String get name => 'restore';
  @override
  String get description => 'Restore an item from the trash.';
  @override
  String get invocation => 'liso restore [item] <id|search>';

  @override
  Future<int> run() async {
    final args = rest.isNotEmpty && rest.first == 'item' ? rest.sublist(1) : rest;
    if (args.length != 1) usageException('expected one item id or search text');
    final l = await ctx.unlocked();
    final vi = resolveItem(l, args.single, _candidates(l, vault: opt('vault'), trashed: true));
    await l.items.restore(vi.vaultId, vi.item.id);
    await pushChanges(ctx, l);
    out.result({'id': vi.item.id, 'restored': true}, () => out.say('Restored ${vi.item.id}'));
    return 0;
  }
}
