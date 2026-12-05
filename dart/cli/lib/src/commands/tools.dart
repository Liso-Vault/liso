// SPDX-License-Identifier: Apache-2.0
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:liso_contracts/liso_contracts.dart';
import 'package:liso_crypto/liso_crypto.dart' as cr;
import 'package:liso_packs/liso_packs.dart';
import 'package:liso_sdk/liso_sdk.dart';
import 'package:path/path.dart' as p;

import '../command.dart';
import '../config.dart';
import '../context.dart';
import '../io.dart';
import '../item_input.dart';
import '../items_view.dart';
import '../output.dart';
import '../refs.dart';

// ---------------------------------------------------------------- generate

/// Builds generator options from `liso generate` style flags (shared with MCP).
GeneratorOptions generatorOptions({
  bool passphrase = false,
  bool pin = false,
  int? length,
  int? words,
  String? separator,
  bool? lower,
  bool? upper,
  bool? digits,
  bool? symbols,
  bool capitalize = false,
  bool includeNumber = false,
}) {
  if (passphrase && pin) throw const FormatException('choose passphrase or pin, not both');
  if (passphrase) {
    final w = words ?? 6;
    if (w < 3 || w > 20) throw const FormatException('words must be 3-20');
    return GeneratorOptions(
      mode: GeneratorMode.passphrase,
      words: w,
      separator: separator ?? '-',
      capitalize: capitalize,
      includeNumber: includeNumber,
      wordlist: 'eff-large',
    );
  }
  if (pin) return GeneratorOptions(mode: GeneratorMode.pin, length: length ?? 6);
  final len = length ?? 20;
  if (len < 5 || len > 128) throw const FormatException('length must be 5-128');
  final anyClass = lower == true || upper == true || digits == true || symbols == true;
  return GeneratorOptions(
    length: len,
    lower: anyClass ? lower == true : true,
    upper: anyClass ? upper == true : true,
    digits: anyClass ? digits == true : true,
    symbols: anyClass ? symbols == true : true,
  );
}

GeneratedSecret generateSecret(PackRegistry packs, GeneratorOptions o) => SecretGenerator.generate(
  o,
  wordlist: o.wordlist == null ? null : packs.wordlist(o.wordlist!),
);

class GenerateCommand extends LisoCommand {
  GenerateCommand() {
    argParser
      ..addFlag('uppercase', abbr: 'u', negatable: false, help: 'Include A-Z.')
      ..addFlag('lowercase', abbr: 'l', negatable: false, help: 'Include a-z.')
      ..addFlag('number', abbr: 'n', negatable: false, help: 'Include 0-9.')
      ..addFlag('special', abbr: 's', negatable: false, help: 'Include symbols.')
      ..addOption('length', help: 'Password length (default 20) or PIN length (default 6).')
      ..addFlag('passphrase', abbr: 'p', negatable: false, help: 'Words from the EFF large wordlist.')
      ..addOption('words', help: 'Passphrase word count (default 6).')
      ..addOption('separator', help: 'Passphrase separator (default -).')
      ..addFlag('capitalize', negatable: false, help: 'Capitalize passphrase words.')
      ..addFlag('include-number', negatable: false, help: 'Add a number to the passphrase.')
      ..addFlag('pin', negatable: false, help: 'Digits only.')
      ..addOption('policy', help: 'Use a pack generator policy (for example liso.policy.passphrase).');
  }
  @override
  String get name => 'generate';
  @override
  String get description => 'Generate a password, passphrase or PIN (no login needed).';

  @override
  Future<int> run() async {
    await cr.ready();
    GeneratedSecret s;
    final policy = opt('policy');
    if (policy != null) {
      final pol = ctx.packs.policy(policy) ?? (throw CliException(ExitCodes.notFound, 'no policy $policy'));
      s = generateSecret(ctx.packs, GeneratorOptions.fromPolicy(pol));
    } else {
      int? n(String k) => opt(k) == null ? null : int.tryParse(opt(k)!) ?? usageException('--$k must be a number');
      s = generateSecret(ctx.packs, generatorOptions(
        passphrase: flag('passphrase'),
        pin: flag('pin'),
        length: n('length'),
        words: n('words'),
        separator: opt('separator'),
        lower: flag('lowercase'),
        upper: flag('uppercase'),
        digits: flag('number'),
        symbols: flag('special'),
        capitalize: flag('capitalize'),
        includeNumber: flag('include-number'),
      ));
    }
    out.result(
      {'value': s.value, 'mode': s.mode.wire, 'entropy_bits': double.parse(s.entropyBits.toStringAsFixed(1))},
      () => ctx.io.out.writeln(s.value),
      rawValue: s.value,
    );
    return 0;
  }
}

// ---------------------------------------------------------------- export / import

void _writeSecretFile(String path, List<int> bytes, {required bool force}) {
  final f = File(path);
  if (f.existsSync() && !force) {
    throw CliException(ExitCodes.error, '$path exists (pass --force to overwrite)');
  }
  f.parent.createSync(recursive: true);
  f.writeAsBytesSync(const <int>[], flush: true);
  restrictPermissions(path);
  f.writeAsBytesSync(bytes, flush: true);
}

class ExportCommand extends LisoCommand {
  ExportCommand() {
    argParser
      ..addOption('format', allowed: ['liso', 'liso2', 'json', 'csv'], defaultsTo: 'liso')
      ..addOption('output', abbr: 'o', help: 'File to write (mode 0600).')
      ..addMultiOption('vault', help: 'Only these vaults (id or name).')
      ..addFlag('yes', abbr: 'y', negatable: false, help: 'Confirm an unencrypted (json/csv) export.')
      ..addFlag('force', negatable: false, help: 'Overwrite the output file.');
    addPasswordOptions(this, prefix: 'passphrase', what: 'export passphrase');
  }
  @override
  String get name => 'export';
  @override
  String get description => 'Export the vault: encrypted .liso (default) or plaintext JSON/CSV.';

  @override
  Future<int> run() async {
    final l = await ctx.unlocked();
    final vaults = multi('vault').isEmpty ? null : [for (final v in multi('vault')) resolveVault(l, v)];
    final format = opt('format')!;
    final output = opt('output');
    List<int> bytes;
    final encrypted = format == 'liso' || format == 'liso2'; // liso2: pre-rename alias
    if (encrypted) {
      if (output == null && ctx.io.stdoutIsTerminal) usageException('--output is required for .liso');
      final pass = await ctx.secret(
        prompt: 'Export passphrase',
        envVar: opt('passphraseenv'),
        file: opt('passphrasefile'),
        confirm: true,
        what: 'passphrase',
      );
      bytes = await l.exports.exportEncryptedAsync(pass, vaultIds: vaults);
    } else {
      if (!flag('yes')) {
        final ok = ctx.io.stdinIsTerminal &&
            await ctx.confirm('This $format export is NOT encrypted and contains every secret. Continue?');
        if (!ok) throw const CliException(ExitCodes.denied, 'unencrypted export not confirmed (pass --yes)');
      }
      final text = format == 'json'
          ? l.exports.exportPlainJson(acknowledgePlaintext: true, vaultIds: vaults)
          : l.exports.exportCsv(acknowledgePlaintext: true, vaultIds: vaults);
      bytes = utf8.encode(text);
    }
    if (output == null) {
      if (encrypted) {
        final o = ctx.io.out;
        if (o is IOSink) {
          o.add(bytes);
        } else {
          o.write(base64.encode(bytes));
        }
      } else {
        ctx.io.out.write(utf8.decode(bytes));
      }
      return 0;
    }
    _writeSecretFile(output, bytes, force: flag('force'));
    out.result({'output': output, 'format': format, 'bytes': bytes.length},
        () => out.say('Wrote $format export to $output'));
    return 0;
  }
}

class ImportCommand extends LisoCommand {
  ImportCommand() {
    argParser
      ..addOption('vault', help: 'Target vault (default: personal vault).')
      ..addFlag('dry-run', negatable: false, help: 'Show what would be imported.')
      ..addFlag('list-formats', negatable: false, help: 'List importer formats and exit.');
    addPasswordOptions(this, prefix: 'passphrase', what: '.liso passphrase');
  }
  @override
  String get name => 'import';
  @override
  String get description =>
      'Import from another password manager (pack importers; zip exports such as .1pux are read directly) or a .liso export.';
  @override
  String get invocation => 'liso import <format|auto|liso> <file|->';

  @override
  Future<int> run() async {
    if (flag('list-formats')) {
      final rows = [
        for (final i in ctx.packs.importers)
          {'id': i['id'], 'format': _short(i['id']! as String), 'title': i['title']},
        {'id': 'liso', 'format': 'liso', 'title': 'Liso encrypted export (.liso)'},
      ];
      out.result(rows, () => out.table(['FORMAT', 'TITLE'], [for (final r in rows) ['${r['format']}', '${r['title']}']]));
      return 0;
    }
    if (rest.length != 2) usageException('expected <format> <file>');
    final format = rest[0];
    final path = rest[1];
    final bytes = path == '-' ? await ctx.io.readAllStdin() : File(path).readAsBytesSync();
    final l = await ctx.unlocked();
    final vaultId = opt('vault') == null ? l.personalVaultId : resolveVault(l, opt('vault')!);
    if (format == 'liso' || format == 'liso2') {
      final pass = await ctx.secret(
        prompt: 'Export passphrase',
        envVar: opt('passphraseenv'),
        file: opt('passphrasefile'),
        what: 'passphrase',
      );
      final b = await ExportService.readEncryptedAsync(Uint8List.fromList(bytes), pass);
      if (flag('dry-run')) {
        out.result({'records': b.recordCount, 'dry_run': true}, () => out.say('${b.recordCount} record(s) would be restored'));
        return 0;
      }
      final n = await l.exports.restore(b, vaultId: vaultId);
      await pushChanges(ctx, l);
      out.result({'imported': n}, () => out.say('Restored $n record(s)'));
      return 0;
    }
    // Zip exports (1Password .1pux, Proton Pass, Dashlane) are opened here, like in the app.
    final chosen = format == 'auto' ? null : _resolveImporter(format);
    final ImportPlan plan;
    try {
      plan = l.importers.planFile(Uint8List.fromList(bytes), importerId: chosen, vaultId: vaultId);
    } on ImportFileException catch (e) {
      final hint = e.error == ImportFileError.notDetected ? '; name the format (see `liso import --list-formats`)' : '';
      throw CliException(ExitCodes.usage, 'cannot import: ${e.message}$hint');
    }
    final id = plan.importerIds.join(', ');
    for (final w in plan.warnings) {
      out.note('warning: ${sanitizeText(w)}');
    }
    if (flag('dry-run')) {
      out.result(
        {'importer': id, 'items': plan.items.length, 'folders': plan.folders.length, 'skipped': plan.skipped, 'dry_run': true},
        () => out.say('${plan.items.length} item(s), ${plan.folders.length} new folder(s), ${plan.skipped} skipped'),
      );
      return 0;
    }
    final n = await l.importers.commit(plan, vaultId: vaultId);
    await pushChanges(ctx, l);
    out.result({'importer': id, 'imported': n, 'folders': plan.folders.length, 'skipped': plan.skipped},
        () => out.say('Imported $n item(s) with $id (${plan.skipped} skipped)'));
    return 0;
  }

  static String _short(String id) => id.startsWith('liso.import.') ? id.substring(12) : id;

  String _resolveImporter(String format) {
    for (final i in ctx.packs.importers) {
      final id = i['id']! as String;
      if (id == format || _short(id) == format) return id;
    }
    throw CliException(ExitCodes.usage, 'unknown format "$format" (see `liso import --list-formats`)');
  }
}

// ---------------------------------------------------------------- packs

class PackCommand extends LisoGroup {
  PackCommand() {
    addSubcommand(_PackList());
    addSubcommand(_PackCheck());
    addSubcommand(_PackInstall());
    addSubcommand(_PackRemove());
  }
  @override
  String get name => 'pack';
  @override
  String get description => 'List, check, install or remove content packs.';
}

Map<String, Object?> packSummary(LoadedPack p) => {
  'id': p.id,
  'title': p.title,
  'summary': p.summary,
  'version': p.version,
  'trust': p.trust.label,
  'templates': p.templates.length,
  'importers': p.importers.length,
  'audits': p.audits.length,
  'policies': p.policies.length,
  'cli_recipes': [for (final c in p.cliPlugins) c.id],
};

Map<String, Object?> packCheckJson(PackCheckResult r) => {
  'ok': r.ok,
  'pack_id': r.packId,
  'title': r.packTitle,
  'trust': r.trust.label,
  'strict': r.strict,
  'files': r.fileCount,
  'errors': [for (final e in r.errors) {'code': e.code, 'file': e.file, 'message': e.message}],
  'warnings': [for (final e in r.warnings) {'code': e.code, 'file': e.file, 'message': e.message}],
};

class _PackList extends LisoCommand {
  @override
  String get name => 'list';
  @override
  String get description => 'List loaded packs (embedded first-party and installed).';

  @override
  Future<int> run() async {
    final rows = [for (final pk in ctx.packs.packs) packSummary(pk)];
    out.result(rows, () => out.table(
      ['ID', 'TITLE', 'VERSION', 'TRUST'],
      [for (final r in rows) ['${r['id']}', sanitizeText('${r['title']}'), '${r['version']}', '${r['trust']}']],
    ));
    return 0;
  }
}

class _PackCheck extends LisoCommand {
  _PackCheck() {
    argParser
      ..addFlag('strict', negatable: false, help: 'Treat warnings as errors.')
      ..addOption('trust', allowed: ['third-party', 'reviewed', 'first-party'], defaultsTo: 'third-party');
  }
  @override
  String get name => 'check';
  @override
  String get description => 'Validate a pack folder (same rules as pack-check).';
  @override
  String get invocation => 'liso pack check <dir>';

  @override
  Future<int> run() async {
    final dir = one('pack directory');
    if (!Directory(dir).existsSync()) throw CliException(ExitCodes.notFound, 'no directory $dir');
    final r = PackValidator.checkDirectory(
      dir,
      strict: flag('strict'),
      trust: PackTrust.parse(opt('trust')!),
      context: [for (final pk in ctx.packs.packs) pk.result.refs],
    );
    final j = packCheckJson(r);
    out.result(j, () {
      out.say('${r.ok ? 'OK' : 'FAILED'}: ${r.packId ?? dir} (${r.fileCount} files)');
      for (final e in r.errors) {
        out.say('  error ${e.code} ${e.file ?? ''}: ${sanitizeText(e.message)}');
      }
      for (final e in r.warnings) {
        out.say('  warning ${e.code} ${e.file ?? ''}: ${sanitizeText(e.message)}');
      }
    });
    return r.ok ? 0 : ExitCodes.error;
  }
}

class _PackInstall extends LisoCommand {
  _PackInstall() {
    argParser.addFlag('force', negatable: false, help: 'Replace an installed pack with the same id.');
  }
  @override
  String get name => 'install';
  @override
  String get description => 'Validate a pack folder and install it for this CLI (as third-party).';
  @override
  String get invocation => 'liso pack install <dir>';

  @override
  Future<int> run() async {
    final dir = one('pack directory');
    if (!Directory(dir).existsSync()) throw CliException(ExitCodes.notFound, 'no directory $dir');
    final loaded = ctx.packs;
    final (files, symlinks) = PackValidator.readDirectory(dir);
    final r = PackValidator.check(files, symlinks: symlinks, context: [for (final pk in loaded.packs) pk.result.refs]);
    if (!r.ok || r.packId == null) {
      out.result(packCheckJson(r), () {
        for (final e in r.errors) {
          out.say('  error ${e.code} ${e.file ?? ''}: ${sanitizeText(e.message)}');
        }
      });
      throw const CliException(ExitCodes.error, 'pack rejected');
    }
    final existing = loaded.packs.where((pk) => pk.id == r.packId).firstOrNull;
    if (existing != null && existing.trust == PackTrust.firstParty) {
      throw CliException(ExitCodes.error, '${r.packId} is a first-party pack and is already built in');
    }
    final target = Directory(p.join(ctx.paths.packsDir, r.packId!.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_')));
    if (target.existsSync()) {
      if (!flag('force')) throw CliException(ExitCodes.error, '${r.packId} is installed (pass --force to replace)');
      target.deleteSync(recursive: true);
    }
    for (final f in files) {
      final out = File(p.join(target.path, f.path));
      out.parent.createSync(recursive: true);
      out.writeAsBytesSync(f.bytes);
    }
    CliContext.invalidatePacks();
    out.result({'installed': r.packId, 'path': target.path},
        () => out.say('Installed ${r.packId} (${files.length} files)'));
    return 0;
  }
}

class _PackRemove extends LisoCommand {
  @override
  String get name => 'remove';
  @override
  String get description => 'Remove an installed pack.';
  @override
  String get invocation => 'liso pack remove <pack-id>';

  @override
  Future<int> run() async {
    final id = one('pack id');
    final target = Directory(p.join(ctx.paths.packsDir, id.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_')));
    if (!target.existsSync()) throw CliException(ExitCodes.notFound, '$id is not installed');
    target.deleteSync(recursive: true);
    CliContext.invalidatePacks();
    out.result({'removed': id}, () => out.say('Removed $id'));
    return 0;
  }
}

// ---------------------------------------------------------------- run

/// String values of an item's fields by template key (and id), for recipes.
Map<String, String> itemFieldStrings(Liso l, ItemRecord item, {bool totp = true}) {
  final m = <String, String>{};
  for (final f in item.fields) {
    var v = fieldValue(f);
    if (v == null) continue;
    if (f.type == 'totp' && v is Map<String, Object?>) {
      if (!totp) continue; // Free plan: no codes
      v = totpNow(TotpValue.fromJson(v)).code;
    }
    final s = v is String ? v : jsonEncode(v);
    m[f.id] = s;
    final k = fieldKey(l, item, f);
    if (k != null) m[k] = s;
  }
  return m;
}

const _sensitiveFlagParts = ['token', 'passw', 'secret', 'credential', 'bearer', 'cookie', 'apikey', 'auth'];
const _sensitiveFlagWords = {'key', 'pass', 'pwd', 'pin', 'otp', 'session', 'cert'};

/// Whether a flag name (`--token`, `--api-key`, `--pin`...) suggests a credential. A heuristic for
/// the `liso run` warning; the bound field's sensitivity counts too.
bool isSensitiveFlagName(String flag) {
  final n = flag.replaceFirst(RegExp('^-+'), '').toLowerCase();
  if (_sensitiveFlagParts.any(n.contains)) return true;
  return n.split(RegExp('[-_.]')).any(_sensitiveFlagWords.contains);
}

/// Trust of the pack that ships [recipe] (third-party when it cannot be found).
PackTrust recipeTrust(PackRegistry packs, CliPlugin recipe) {
  for (final pk in packs.packs) {
    if (pk.cliPlugins.any((c) => identical(c, recipe))) return pk.trust;
  }
  return PackTrust.thirdParty;
}

/// Flag bindings put values in the child's argv, which other local users can read in the process
/// list. Only first-party and reviewed packs may bind flags without the user's confirmation.
bool recipeMayBindFlags(PackTrust trust) => trust == PackTrust.firstParty || trust == PackTrust.reviewed;

class RunCommand extends LisoCommand {
  RunCommand() {
    argParser
      ..addOption('recipe', abbr: 'r', help: 'cli-plugins recipe id (default: matched by command name).')
      ..addOption('item', abbr: 'i', help: 'Item id or search text (default: the only item of the recipe template).')
      ..addMultiOption('env', abbr: 'e', help: 'NAME=field from the item, or NAME=liso://<vault>/<item>/<field>.', valueHelp: 'NAME=FIELD|REF')
      ..addOption('vault', help: 'Only look in this vault (id or name).')
      ..addFlag('allow-flags',
          negatable: false,
          help: 'Confirm that a third-party recipe may pass item fields as command-line flags '
              '(visible to other local users in the process list).')
      ..addFlag('list', negatable: false, help: 'List the available recipes.');
  }
  @override
  String get name => 'run';
  @override
  String get description => 'Run a command with secrets injected as environment variables (never written to disk).';
  @override
  String get invocation => 'liso run [--recipe <id>] [--item <id>] [--env NAME=field|NAME=liso://...] -- <command> [args...]\n'
      'Environment variables whose value is a liso:// reference are resolved too.';

  @override
  Future<int> run() async {
    final packs = ctx.packs;
    final recipes = packs.cliPlugins;
    if (flag('list')) {
      final rows = [
        for (final r in recipes)
          {
            'id': r.id,
            'command': r.command,
            'template': r.templateId,
            'title': r.title,
            'trust': recipeTrust(packs, r).label,
            'env': [for (final b in r.bindings) if (!b.isFlag) b.name],
            'flags': [for (final b in r.bindings) if (b.isFlag) b.name],
          },
      ];
      out.result(rows, () => out.table(['ID', 'COMMAND', 'TEMPLATE'], [for (final r in rows) ['${r['id']}', '${r['command']}', '${r['template']}']]));
      return 0;
    }
    if (rest.isEmpty) usageException('missing command after --');
    final command = rest.first;
    final userArgs = rest.sublist(1);
    final base = ctx.overrides.childEnvironment ?? Platform.environment;
    final fieldEnv = <String, String>{};
    final refEnv = <String, SecretRef>{};
    for (final e in multi('env')) {
      final i = e.indexOf('=');
      if (i <= 0) usageException('--env expects NAME=field or NAME=liso://...');
      final name = e.substring(0, i);
      if (!RegExp(r'^[A-Za-z_][A-Za-z0-9_]*$').hasMatch(name)) usageException('invalid variable name $name');
      final v = e.substring(i + 1);
      if (SecretRef.looksLike(v)) {
        refEnv[name] = SecretRef.parse(v);
      } else {
        fieldEnv[name] = v;
      }
    }
    for (final e in base.entries) {
      if (SecretRef.looksLike(e.value) && !refEnv.containsKey(e.key) && !fieldEnv.containsKey(e.key)) {
        refEnv[e.key] = SecretRef.parse(e.value);
      }
    }
    CliPlugin? recipe;
    final rid = opt('recipe');
    if (rid != null) {
      recipe = recipes.where((r) => r.id == rid || r.id == 'liso.cli.$rid').firstOrNull ??
          (throw CliException(ExitCodes.notFound, 'no recipe $rid (see `liso run --list`)'));
    } else if (fieldEnv.isEmpty && refEnv.isEmpty && opt('item') == null) {
      final base = p.basenameWithoutExtension(command);
      final matches = recipes.where((r) => r.command == base).toList();
      if (matches.isEmpty) {
        throw CliException(ExitCodes.notFound, 'no recipe for "$base": pass --recipe, --item with --env NAME=field, or --env NAME=liso://...');
      }
      if (matches.length > 1) {
        throw CliException(ExitCodes.ambiguous, 'several recipes run "$base": pass --recipe',
            details: [for (final m in matches) m.id]);
      }
      recipe = matches.single;
    }
    if (recipe != null && recipe.bindings.any((b) => b.isFlag)) {
      final trust = recipeTrust(packs, recipe);
      if (!recipeMayBindFlags(trust) && !flag('allow-flags')) {
        throw CliException(
          ExitCodes.denied,
          'recipe ${recipe.id} comes from a ${trust.label} pack and passes item fields as command-line flags '
          '(${[for (final b in recipe.bindings) if (b.isFlag) b.name].join(', ')}), which other local users can '
          'see in the process list. Pass --allow-flags to confirm, or use --env NAME=field instead.',
        );
      }
    }
    final l = await ctx.unlocked();
    final env = <String, String>{};
    final extraArgs = <String>[];
    if (recipe != null || fieldEnv.isNotEmpty || opt('item') != null) {
      var candidates = cliItems(l, vaultId: opt('vault') == null ? null : resolveVault(l, opt('vault')!));
      if (recipe != null) {
        candidates = [for (final c in candidates) if (c.item.template.templateId == recipe.templateId) c];
      }
      final VaultItem vi;
      final itemQ = opt('item');
      if (itemQ != null) {
        vi = resolveItem(l, itemQ, candidates);
      } else if (candidates.length == 1 && recipe != null) {
        vi = candidates.single;
      } else if (candidates.isEmpty) {
        throw CliException(ExitCodes.notFound, recipe == null
            ? 'pass --item'
            : 'no item uses template ${recipe.templateId}; create one or pass --item');
      } else {
        throw CliException(ExitCodes.ambiguous, '${candidates.length} items fit; pass --item',
            details: [for (final c in candidates.take(20)) {'id': c.item.id, 'title': c.item.title}]);
      }
      final hasTotp = vi.item.fields.any((f) => f.type == 'totp');
      final fields = itemFieldStrings(l, vi.item, totp: !hasTotp || await ctx.plan.totpAllowed());
      if (recipe != null) {
        try {
          final r = recipe.resolve(fields);
          env.addAll(r.env);
          extraArgs.addAll(r.args);
          for (final b in recipe.bindings) {
            if (!b.isFlag || (fields[b.field]?.isEmpty ?? true)) continue;
            final f = findField(l, vi.item, b.field);
            final secret = f != null && (f.sensitive || secretFieldTypes.contains(f.type));
            if (secret || isSensitiveFlagName(b.name)) {
              out.note('warning: ${recipe.id} passes field "${sanitizeText(b.field)}" as ${sanitizeText(b.name)}: '
                  'other local users can read it in the process list while ${sanitizeText(p.basename(command))} runs.');
            }
          }
        } on StateError catch (e) {
          throw CliException(ExitCodes.usage, 'item "${sanitizeText(vi.item.title)}": ${e.message}');
        }
      }
      for (final e in fieldEnv.entries) {
        final f = findField(l, vi.item, e.value) ?? (throw CliException(ExitCodes.notFound, 'no field "${e.value}"'));
        var v = fieldValue(f);
        if (f.type == 'totp' && v is Map<String, Object?>) {
          await ctx.plan.requireTotp();
          v = totpNow(TotpValue.fromJson(v)).code;
        }
        if (v == null || v == '') throw CliException(ExitCodes.usage, 'field "${e.value}" is empty');
        env[e.key] = v is String ? v : jsonEncode(v);
      }
    }
    env.addAll(await resolveRefs(ctx, l, refEnv));
    final childEnv = {...(ctx.overrides.childEnvironment ?? Platform.environment)}
      ..remove('LISO_SESSION')
      ..remove('LISO_AGENT_TOKEN')
      ..addAll(env);
    // keys leave memory before the child runs; the values live only in the child's environment
    await ctx.close();
    final args = [...extraArgs, ...userArgs];
    try {
      if (ctx.io is StdIo) {
        final proc = await Process.start(command, args,
            environment: childEnv, includeParentEnvironment: false, mode: ProcessStartMode.inheritStdio);
        return await proc.exitCode;
      }
      final proc = await Process.start(command, args, environment: childEnv, includeParentEnvironment: false);
      final o = proc.stdout.transform(utf8.decoder).forEach(ctx.io.out.write);
      final e = proc.stderr.transform(utf8.decoder).forEach(ctx.io.err.write);
      await proc.stdin.close();
      final code = await proc.exitCode;
      await Future.wait([o, e]);
      return code;
    } on ProcessException {
      throw CliException(127, 'could not start "$command"');
    }
  }
}

/// Resolves `liso://` references against every (non-trashed) item; errors name the reference,
/// never a value.
Future<Map<String, String>> resolveRefs(CliContext ctx, Liso l, Map<String, SecretRef> refs) async {
  if (refs.isEmpty) return const {};
  final items = cliItems(l);
  final out = <String, String>{};
  bool? totpOk;
  for (final e in refs.entries) {
    try {
      final vi = findRefItem(l, e.value, items);
      if (refNeedsTotp(l, vi, e.value.field)) totpOk ??= await ctx.plan.totpAllowed();
      out[e.key] = refValue(l, vi, e.value.field, allowTotp: totpOk ?? true).value;
    } on RefException catch (x) {
      throw CliException(x.notFound ? ExitCodes.notFound : ExitCodes.ambiguous, x.message);
    }
  }
  return out;
}

// ---------------------------------------------------------------- encode / inject

/// `liso encode`: base64 of stdin (like `bw encode`), for `--json` arguments and scripts.
class EncodeCommand extends LisoCommand {
  EncodeCommand() {
    argParser
      ..addFlag('url', negatable: false, help: 'base64url without padding.')
      ..addFlag('decode', abbr: 'd', negatable: false, help: 'Decode base64 or base64url instead.');
  }
  @override
  String get name => 'encode';
  @override
  String get description => 'Base64-encode stdin (or --decode it). No login needed.';
  @override
  String get invocation => 'echo \'{"title":"x"}\' | liso encode';

  @override
  Future<int> run() async {
    final input = await ctx.io.readAllStdin();
    if (flag('decode')) {
      final t = utf8.decode(input).replaceAll(RegExp(r'\s'), '');
      try {
        final bytes = base64.decode(base64.normalize(t.replaceAll('-', '+').replaceAll('_', '/')));
        final o = ctx.io.out;
        if (o is IOSink) {
          o.add(bytes);
        } else {
          o.write(utf8.decode(bytes, allowMalformed: true));
        }
      } on FormatException {
        throw const CliException(ExitCodes.usage, 'stdin is not base64');
      }
      return 0;
    }
    final enc = flag('url') ? base64Url.encode(input).replaceAll('=', '') : base64.encode(input);
    out.result({'encoded': enc}, () => ctx.io.out.writeln(enc), rawValue: enc);
    return 0;
  }
}

/// `liso inject`: copies a template, replacing `{{ liso://vault/item/field }}` with values.
class InjectCommand extends LisoCommand {
  InjectCommand() {
    argParser
      ..addOption('in-file', abbr: 'i', help: 'Template file (default: stdin).', valueHelp: 'PATH')
      ..addOption('out-file', abbr: 'o', help: 'Output file, written with mode 0600 (default: stdout).', valueHelp: 'PATH')
      ..addFlag('force', abbr: 'f', negatable: false, help: 'Overwrite the output file.');
  }
  @override
  String get name => 'inject';
  @override
  String get description => 'Fill {{ liso://<vault>/<item>/<field> }} references in a template file.';
  @override
  String get invocation => 'liso inject -i config.tpl -o config.yml';

  @override
  Future<int> run() async {
    if (rest.isNotEmpty) usageException('unexpected arguments');
    final inFile = opt('in-file');
    final String text;
    if (inFile == null || inFile == '-') {
      text = utf8.decode(await ctx.io.readAllStdin());
    } else {
      final f = File(inFile);
      if (!f.existsSync()) throw CliException(ExitCodes.notFound, 'no file $inFile');
      text = f.readAsStringSync();
    }
    final outFile = opt('out-file');
    if (outFile != null && File(outFile).existsSync() && !flag('force')) {
      throw CliException(ExitCodes.error, '$outFile exists (pass --force to overwrite)');
    }
    final refs = <String, SecretRef>{
      for (final m in SecretRef.templatePattern.allMatches(text)) m.group(1)!: SecretRef.parse(m.group(1)!),
    };
    final l = await ctx.unlocked();
    final values = await resolveRefs(ctx, l, refs);
    final result = text.replaceAllMapped(SecretRef.templatePattern, (m) => values[m.group(1)!]!);
    if (outFile == null) {
      ctx.io.out.write(result);
      return 0;
    }
    final f = File(outFile);
    f.parent.createSync(recursive: true);
    f.writeAsStringSync('', flush: true);
    restrictPermissions(outFile);
    f.writeAsStringSync(result, flush: true);
    out.note('Wrote $outFile (${refs.length} reference(s) resolved)');
    return 0;
  }
}
