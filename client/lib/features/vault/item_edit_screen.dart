// SPDX-License-Identifier: AGPL-3.0-only
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:liso_contracts/liso_contracts.dart';
import 'package:liso_packs/liso_packs.dart';
import 'package:liso_sdk/liso_sdk.dart';
import 'package:material_ui/material_ui.dart';
import 'package:material_symbols_icons/symbols.dart';

import '../../core/file_io.dart';
import '../../l10n/l10n.dart';
import '../../state/providers.dart';
import '../../state/vault_repository.dart';
import '../../ui/adaptive_sheet.dart';
import '../../ui/dialogs.dart';
import '../../ui/field_input.dart';
import '../../ui/humane_time.dart';
import '../../ui/icon_picker.dart';
import '../../ui/icons.dart';
import '../../ui/snack.dart';
import '../../ui/theme.dart';
import '../../ui/widgets.dart';
import '../generator/generator_screen.dart';
import '../otp/otp_setup.dart';
import 'field_views.dart';
import 'template_picker.dart';
import 'vault_state.dart';
import '../../ui/insets.dart';

/// Field types offered first when adding a field; the rest sit under "More Field Types".
const List<String> commonFieldTypes = [
  'textField',
  'password',
  'email',
  'url',
  'phone',
  'date',
  'totp',
];

/// Field types the editor can add as custom fields.
const List<String> addableFieldTypes = [
  ...commonFieldTypes,
  'textArea',
  'pin',
  'secretText',
  'number',
  'hotp',
  'toggle',
  'tags',
  'address',
  'cardNumber',
  'monthYear',
  'section',
  'divider',
];

IconData fieldTypeIcon(String type) => switch (type) {
  'textField' => Symbols.text_fields_rounded,
  'textArea' => Symbols.notes_rounded,
  'password' => Symbols.password_rounded,
  'pin' => Symbols.pin_rounded,
  'secretText' => Symbols.key_rounded,
  'email' => Symbols.alternate_email_rounded,
  'url' => Symbols.link_rounded,
  'phone' => Symbols.call_rounded,
  'number' => Symbols.numbers_rounded,
  'date' => Symbols.calendar_today_rounded,
  'totp' || 'hotp' => Symbols.shield_lock_rounded,
  'toggle' => Symbols.toggle_on_rounded,
  'tags' => Symbols.sell_rounded,
  'address' => Symbols.home_rounded,
  'cardNumber' => Symbols.credit_card_rounded,
  'monthYear' => Symbols.event_rounded,
  'section' => Symbols.title_rounded,
  'divider' => Symbols.horizontal_rule_rounded,
  _ => Symbols.text_fields_rounded,
};

const Set<String> _readOnlyTypes = {'passkey', 'file'};

/// Types whose value is plain text in a controller (null values start as empty text).
const Set<String> _textTypes = {
  'textField',
  'textArea',
  'richText',
  'password',
  'pin',
  'secretText',
  'mnemonicSeed',
  'email',
  'url',
  'phone',
  'cardNumber',
  'date',
  'time',
  'datetime',
  'monthYear',
  'choices',
  'passport',
};

/// Parses a TOTP secret or `otpauth://totp/...` URI into the stored value.
Map<String, Object?>? parseTotpInput(String input) {
  final s = input.replaceAll(RegExp(r'[\uFEFF\u200B-\u200D\u2060]'), '').trim();
  if (s.isEmpty) return null;
  if (s.toLowerCase().startsWith('otpauth:')) {
    final a = Otp.parseUri(s);
    if (a.totp == null) throw const FormatException('not a TOTP URI');
    return a.totp!.toJson();
  }
  final secret = Otp.normalizeSecret(s);
  base32Decode(secret); // validates
  return TotpValue(
    secret: secret,
    algorithm: OtpAlgorithm.sha1,
    digits: 6,
    period: 30,
  ).toJson();
}

Map<String, Object?>? parseHotpInput(String input, {int counter = 0}) {
  final s = input.replaceAll(RegExp(r'[\uFEFF\u200B-\u200D\u2060]'), '').trim();
  if (s.isEmpty) return null;
  if (s.toLowerCase().startsWith('otpauth:')) {
    final a = Otp.parseUri(s);
    if (a.hotp == null) throw const FormatException('not a HOTP URI');
    return a.hotp!.toJson();
  }
  final secret = Otp.normalizeSecret(s);
  base32Decode(secret);
  return HotpValue(
    secret: secret,
    algorithm: OtpAlgorithm.sha1,
    digits: 6,
    counter: counter,
  ).toJson();
}

String _withScheme(String url) {
  final u = url.trim();
  if (u.isEmpty || u.contains('://')) return u;
  return 'https://$u';
}

/// The item editor. It shows what most people fill in (a login's username, password, website
/// and 2FA) and folds the template's other fields under "Show N More Fields"; folder, tags,
/// favorite, protection and extra websites live under "More Options".
class ItemEditScreen extends ConsumerStatefulWidget {
  const ItemEditScreen({super.key, this.vaultId, this.itemId, this.templateId});
  final String? vaultId;
  final String? itemId;
  final String? templateId;

  @override
  ConsumerState<ItemEditScreen> createState() => _ItemEditScreenState();
}

class _ItemEditScreenState extends ConsumerState<ItemEditScreen> {
  final _form = GlobalKey<FormState>();
  ItemRecord? _item;
  late String _vaultId;
  Template? _tmpl;
  final List<Map<String, Object?>> _fields = [];
  final Map<String, TextEditingController> _ctl = {};
  final Map<String, Map<String, TextEditingController>> _sub = {};
  final _title = TextEditingController();
  final _notes = TextEditingController();
  final _tags = TextEditingController();

  /// Websites beyond the one in the template's website field, with per-URL match rule.
  final List<({TextEditingController ctl, UrlMatch match})> _urls = [];
  final List<String> _attachments = [];
  String? _icon;
  String? _folderId;
  bool _favorite = false;
  bool _protected = false;
  bool _loaded = false;
  bool _dirty = false;
  bool _moreFields = false;
  bool _moreOptions = false;
  bool _generatingAlias = false;

  /// The template's website field (a login's "Website"): it is the item's first website, the
  /// one the browser extension matches, so the editor keeps the two in step.
  String? _urlFieldId;

  /// The template's notes field, shown as the one Notes box instead of a second one.
  String? _notesFieldId;

  bool get _isNew => widget.itemId == null;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_loaded) return;
    _loaded = true;
    final repo = ref.read(vaultRepositoryProvider)!;
    _vaultId = widget.vaultId ?? repo.defaultVaultId();
    if (_isNew) {
      final tid = widget.templateId;
      if (tid == null) {
        WidgetsBinding.instance.addPostFrameCallback((_) async {
          final picked = await pickTemplate(context, ref);
          if (!mounted) return;
          if (picked == null) {
            context.pop();
          } else {
            setState(() => _load(repo.newItem(picked), repo));
          }
        });
        return;
      }
      _load(repo.newItem(tid), repo);
    } else {
      final vi = repo.find(_vaultId, widget.itemId!);
      if (vi != null) _load(vi.item, repo);
    }
  }

  void _load(ItemRecord i, VaultRepository repo) {
    _item = i;
    _tmpl = repo.templateFor(i);
    _title.text = i.title;
    _notes.text = i.notes;
    _tags.text = i.tags.join(', ');
    _icon = i.icon;
    _folderId = i.folderId;
    _favorite = i.favorite;
    _protected = i.protected;
    _attachments
      ..clear()
      ..addAll(i.attachments);
    for (final f in i.fields) {
      _addFieldState(f.toJson());
    }
    bool has(String? key) => key != null && i.fields.any((f) => f.id == key);
    final urlKey = _tmpl?.fields
        .where((f) => f.type == 'url' && f.autofill == 'url' && f.key != null)
        .firstOrNull
        ?.key;
    _urlFieldId = has(urlKey) && _ctl.containsKey(urlKey) ? urlKey : null;
    final notesKey = _tmpl?.fields
        .where(
          (f) => f.type == 'textArea' && (f.key == 'note' || f.key == 'notes'),
        )
        .firstOrNull
        ?.key;
    _notesFieldId = has(notesKey) && _ctl.containsKey(notesKey)
        ? notesKey
        : null;
    final urls = i.urls.toList();
    if (_urlFieldId case final id?) {
      final c = _ctl[id]!;
      if (c.text.trim().isEmpty && urls.isNotEmpty) {
        c.text = urls.removeAt(0).url;
      } else {
        urls.removeWhere(
          (u) => u.url == c.text.trim() || u.url == _withScheme(c.text),
        );
      }
    }
    _urls.addAll(
      urls.map(
        (u) => (ctl: TextEditingController(text: u.url), match: u.match),
      ),
    );
    // Editing an item that already uses the folded fields: show them.
    _moreFields = _partition().more.any((j) => !_isEmptyField(j));
  }

  void _addFieldState(Map<String, Object?> j) {
    _fields.add(j);
    final id = j['id']! as String;
    final v = j['value'];
    final type = j['type']! as String;
    switch (type) {
      case 'address':
        final m = (v as Map<String, Object?>?) ?? const {};
        _sub[id] = {
          for (final k in [
            'street1',
            'street2',
            'city',
            'state',
            'zip',
            'country',
          ])
            k: TextEditingController(text: (m[k] as String?) ?? ''),
        };
      case 'coordinates':
        final m = (v as Map<String, Object?>?) ?? const {};
        _sub[id] = {
          'lat': TextEditingController(text: m['lat']?.toString() ?? ''),
          'lng': TextEditingController(text: m['lng']?.toString() ?? ''),
        };
      case 'totp' || 'hotp' || 'sshKey':
        break; // the parsed value lives in the field map
      case 'tags':
        _ctl[id] = TextEditingController(
          text: ((v as List<Object?>?) ?? const []).join(', '),
        );
      default:
        if (v is String) {
          _ctl[id] = TextEditingController(text: v);
        } else if (v == null && _textTypes.contains(type)) {
          _ctl[id] = TextEditingController();
        }
    }
  }

  @override
  void dispose() {
    for (final c in [
      _title,
      _notes,
      _tags,
      ..._urls.map((u) => u.ctl),
      ..._ctl.values,
    ]) {
      c.dispose();
    }
    for (final m in _sub.values) {
      for (final c in m.values) {
        c.dispose();
      }
    }
    super.dispose();
  }

  void _touch(VoidCallback change) => setState(() {
    change();
    _dirty = true;
  });

  List<String> _splitTags(String s) => s
      .split(',')
      .map((x) => x.trim())
      .where((x) => x.isNotEmpty)
      .toSet()
      .toList();

  bool _isEmptyField(Map<String, Object?> j) {
    final id = j['id']! as String;
    final type = j['type']! as String;
    if (layoutFieldTypes.contains(type)) return true;
    if (_ctl[id] case final c?) return c.text.trim().isEmpty;
    if (_sub[id] case final m?) {
      return m.values.every((c) => c.text.trim().isEmpty);
    }
    final v = j['value'];
    return v == null || v == false || (v is List && v.isEmpty);
  }

  /// Splits the fields into what the editor shows up front, what it folds away (the template's
  /// fields after its first section, and empty counter-based codes) and the fields the user
  /// added. The notes field is drawn as the Notes box.
  ({
    List<Map<String, Object?>> essentials,
    List<Map<String, Object?>> more,
    List<Map<String, Object?>> custom,
  })
  _partition() {
    final essentials = <Map<String, Object?>>[];
    final more = <Map<String, Object?>>[];
    final custom = <Map<String, Object?>>[];
    var lastTemplate = -1;
    for (final (i, j) in _fields.indexed) {
      if (_tmpl?.field(j['id']! as String) != null) lastTemplate = i;
    }
    var afterSection = false;
    for (final (i, j) in _fields.indexed) {
      final id = j['id']! as String;
      final type = j['type']! as String;
      if (id == _notesFieldId) continue;
      final fromTemplate =
          _tmpl?.field(id) != null ||
          (layoutFieldTypes.contains(type) && i < lastTemplate);
      if (!fromTemplate) {
        custom.add(j);
        continue;
      }
      if (type == 'section') afterSection = true;
      final fold = afterSection || (type == 'hotp' && _isEmptyField(j));
      (fold ? more : essentials).add(j);
    }
    return (essentials: essentials, more: more, custom: custom);
  }

  Map<String, Object?> _fieldJson(Map<String, Object?> j) {
    final id = j['id']! as String;
    final out = Map<String, Object?>.of(j);
    switch (j['type']) {
      case 'section' || 'divider' || 'spacer' || 'totp' || 'hotp' || 'sshKey':
        return out;
      case 'address':
        final m = _sub[id]!;
        final vals = {
          for (final e in m.entries)
            if (e.value.text.trim().isNotEmpty) e.key: e.value.text.trim(),
        };
        out['value'] = vals.isEmpty ? null : vals;
      case 'coordinates':
        final lat = double.tryParse(_sub[id]!['lat']!.text.trim());
        final lng = double.tryParse(_sub[id]!['lng']!.text.trim());
        out['value'] = lat == null || lng == null
            ? null
            : {'lat': lat, 'lng': lng};
      case 'tags':
        out['value'] = _splitTags(_ctl[id]!.text);
      default:
        final c = _ctl[id];
        if (c != null) {
          out['value'] = id == _urlFieldId ? _withScheme(c.text) : c.text;
        }
    }
    return out;
  }

  Future<void> _save() async {
    if (!_form.currentState!.validate()) return;
    final repo = ref.read(vaultRepositoryProvider)!;
    final fields = [for (final j in _fields) _fieldJson(j)];
    final primary = _urlFieldId == null
        ? ''
        : _withScheme(_ctl[_urlFieldId]!.text);
    final old = {for (final u in _item!.urls) u.url: u};
    final urlByKey = <String, ItemUrl>{};
    if (primary.isNotEmpty) {
      urlByKey[primary] =
          old[primary] ?? ItemUrl(url: primary, match: UrlMatch.domain);
    }
    for (final entry in _urls) {
      final raw = entry.ctl.text.trim();
      if (raw.isEmpty) continue;
      final norm = _withScheme(raw);
      urlByKey[norm] = ItemUrl(url: norm, match: entry.match);
    }
    final item = patchItem(_item!, {
      'title': _title.text.trim(),
      'notes': _notes.text,
      'tags': _splitTags(_tags.text),
      'urls': [for (final u in urlByKey.values) u.toJson()],
      'attachments': _attachments.toSet().toList(),
      'icon': _icon,
      'folder_id': _folderId,
      'favorite': _favorite,
      'protected': _protected,
      'fields': fields,
    });
    final saved = await repo.save(_vaultId, item);
    if (!mounted) return;
    _dirty = false;
    showSnack(context, t('save_successful'), kind: SnackKind.success);
    if (_isNew) {
      context.go('/vault/item/$_vaultId/${saved.id}');
    } else {
      context.pop();
    }
  }

  Future<void> _confirmLeave() async {
    final discard = await confirmDialog(
      context,
      title: t('discard_changes'),
      message: t('discard_changes_desc'),
      confirmLabel: t('discard'),
      destructive: true,
    );
    if (discard && mounted) {
      setState(() => _dirty = false);
      context.pop();
    }
  }

  Future<void> _addField() async {
    final type = await showAdaptiveSheet<String>(
      context,
      title: t('add_field'),
      builder: (c) => _FieldTypePicker(onPick: (ty) => Navigator.pop(c, ty)),
    );
    if (type == null || !mounted) return;
    var label = t('field_$type');
    if (type != 'divider') {
      final l = await textInputDialog(
        context,
        title: t('name'),
        initial: label,
        textCapitalization: TextCapitalization.words,
      );
      if (l == null || !mounted) return;
      label = l.trim().isEmpty ? label : l.trim();
    }
    final liso = ref.read(lisoProvider).requireValue;
    _touch(() {
      _addFieldState(
        makeField(
          type: type,
          id: newUuidV7(clock: liso.clock),
          label: label,
          sensitive: kSensitiveFieldTypes.contains(type),
        ).toJson(),
      );
    });
  }

  Future<void> _generate(String fieldId) async {
    final v = await showGeneratorSheet(context, usedFor: _title.text);
    if (v != null) _touch(() => _ctl[fieldId]!.text = v);
  }

  /// The username-like field a 2FA QR code's account name can fill in.
  TextEditingController? get _usernameCtl {
    for (final k in ['username', 'account', 'email']) {
      if (_ctl[k] case final c?) return c;
    }
    return null;
  }

  Future<void> _setUpOtp(Map<String, Object?> j) async {
    final type = j['type']! as String;
    final user = _usernameCtl;
    final auth = await showOtpSetup(
      context,
      askNames: false,
      kinds: type == 'hotp' ? OtpKinds.counterOnly : OtpKinds.timeOnly,
      issuer: _title.text.trim().isEmpty ? null : _title.text.trim(),
      account: user?.text.trim().isEmpty ?? true ? null : user!.text.trim(),
    );
    if (auth == null || !mounted) return;
    _touch(() {
      j['value'] = type == 'hotp' ? auth.hotp?.toJson() : auth.totp?.toJson();
      if (_title.text.trim().isEmpty) _title.text = auth.issuer ?? '';
      if (user != null && user.text.trim().isEmpty && auth.label != null) {
        user.text = auth.label!;
      }
    });
  }

  Future<void> _generateAlias(String id) async {
    if (_generatingAlias) return;
    final liso = ref.read(lisoProvider).requireValue;
    final c = _ctl[id];
    if (c == null) return;
    final candidates = [
      _ctl['website']?.text.trim() ?? '',
      _ctl['url']?.text.trim() ?? '',
      for (final u in _urls) u.ctl.text.trim(),
    ];
    final rawSite = candidates.firstWhere(
      (s) => s.isNotEmpty,
      orElse: () => '',
    );
    String? host;
    if (rawSite.isNotEmpty) {
      final u = Uri.tryParse(
        rawSite.contains('://') ? rawSite : 'https://$rawSite',
      );
      if (u != null && u.host.isNotEmpty) host = u.host;
    }
    setState(() => _generatingAlias = true);
    try {
      final email = await liso.aliases.generate(
        forSite: host,
        note: _title.text.trim().isEmpty ? null : _title.text.trim(),
      );
      if (!mounted) return;
      _touch(() => c.text = email);
      showSnack(context, email, kind: SnackKind.success);
    } on Object catch (e) {
      if (mounted) showError(context, e);
    } finally {
      if (mounted) setState(() => _generatingAlias = false);
    }
  }

  Future<void> _pickDate(String id, String label) async {
    final c = _ctl[id]!;
    final now = DateTime.now();
    FocusManager.instance.primaryFocus?.unfocus();
    final picked = await showDatePicker(
      context: context,
      initialDate: parseIsoDate(c.text) ?? now,
      firstDate: DateTime(1900),
      lastDate: DateTime(now.year + 50),
      helpText: label,
    );
    if (picked != null) _touch(() => c.text = isoDate(picked));
  }

  Future<void> _pickMonthYear(String id, String label) async {
    final c = _ctl[id]!;
    final now = DateTime.now();
    final cur = parseMonthYear(c.text);
    var month = cur?.month ?? now.month;
    var year = cur?.year ?? now.year;
    final years = [for (var y = now.year - 15; y <= now.year + 20; y++) y];
    if (!years.contains(year)) years.insert(0, year);
    final ok = await showResponsiveDialog<bool>(
      context,
      builder: (c, isSheet) => StatefulBuilder(
        builder: (c, set) => AdaptiveDialogSurface(
          isSheet: isSheet,
          title: Text(label),
          content: Row(
            children: [
              Expanded(
                child: DropdownButtonFormField<int>(
                  initialValue: month,
                  decoration: InputDecoration(labelText: t('month')),
                  items: [
                    for (var m = 1; m <= 12; m++)
                      DropdownMenuItem(
                        value: m,
                        child: Text(
                          '${m.toString().padLeft(2, '0')} · '
                          '${shortMonthName(m)}',
                        ),
                      ),
                  ],
                  onChanged: (v) => set(() => month = v ?? month),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: DropdownButtonFormField<int>(
                  initialValue: year,
                  decoration: InputDecoration(labelText: t('year')),
                  items: [
                    for (final y in years)
                      DropdownMenuItem(value: y, child: Text('$y')),
                  ],
                  onChanged: (v) => set(() => year = v ?? year),
                ),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(c, false),
              child: Text(t('cancel')),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(c, true),
              child: Text(t('done')),
            ),
          ],
        ),
      ),
    );
    if (ok ?? false) _touch(() => c.text = isoMonthYear(year, month));
  }

  /// A tappable box that looks like the other fields (dates and card expiry).
  Widget _pickerField({
    required Key key,
    required String label,
    required String text,
    required IconData icon,
    required VoidCallback onTap,
    VoidCallback? onClear,
  }) => InkWell(
    key: key,
    onTap: onTap,
    borderRadius: BorderRadius.circular(16),
    child: InputDecorator(
      isEmpty: text.isEmpty,
      decoration: InputDecoration(
        labelText: label,
        suffixIcon: onClear != null && text.isNotEmpty
            ? IconButton(
                tooltip: t('clear'),
                icon: const Icon(Symbols.close_rounded),
                onPressed: onClear,
              )
            : Icon(icon),
      ),
      child: Text(text),
    ),
  );

  Widget _otpEditor(Map<String, Object?> j, String label) {
    final id = j['id']! as String;
    final type = j['type']! as String;
    final v = j['value'] as Map<String, Object?>?;
    final scheme = Theme.of(context).colorScheme;
    if (v == null || ((v['secret'] as String?) ?? '').isEmpty) {
      return Material(
        key: Key('field.$id'),
        color: scheme.primary.withValues(alpha: 0.07),
        borderRadius: BorderRadius.circular(18),
        clipBehavior: Clip.antiAlias,
        child: ListTile(
          contentPadding: const EdgeInsets.symmetric(
            horizontal: 16,
            vertical: 6,
          ),
          leading: Icon(Symbols.shield_lock_rounded, color: scheme.primary),
          title: Text(t('set_up_2fa')),
          subtitle: Text(t('set_up_2fa_desc')),
          trailing: const Icon(Symbols.chevron_right_rounded),
          onTap: () => _setUpOtp(j),
        ),
      );
    }
    final totp = type == 'totp' ? TotpValue.fromJson(v) : null;
    final hotp = type == 'hotp' ? HotpValue.fromJson(v) : null;
    return Container(
      key: Key('field.$id'),
      decoration: BoxDecoration(
        color: softFill(scheme),
        borderRadius: BorderRadius.circular(18),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (totp != null)
            TotpTile(label: label, value: totp)
          else
            FieldRow(
              label: label,
              value: Text(
                t('hotp_counter', args: {'n': '${hotp?.counter ?? 0}'}),
              ),
            ),
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 0, 8, 6),
            child: Wrap(
              children: [
                TextButton.icon(
                  onPressed: () => _setUpOtp(j),
                  icon: const Icon(Symbols.sync_rounded),
                  label: Text(t('change')),
                ),
                TextButton.icon(
                  key: Key('field.$id.remove'),
                  onPressed: () => _touch(() => j['value'] = null),
                  icon: const Icon(Symbols.delete_rounded),
                  label: Text(t('remove')),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _sshKeyEditor(Map<String, Object?> j, String label) {
    final id = j['id']! as String;
    final raw = j['value'];
    final existing = raw is Map<String, Object?>
        ? SshKeyValue.fromJson(raw)
        : null;
    final scheme = Theme.of(context).colorScheme;
    final dark = Theme.of(context).brightness == Brightness.dark;

    void applySshKey(SshKeyValue key) {
      _touch(() {
        j['value'] = key.toJson();
        _ctl['public_key']?.text = key.publicKey;
        _ctl['fingerprint']?.text = key.fingerprint;
      });
    }

    Future<void> importPem() async {
      final pem = await textInputDialog(
        context,
        title: t('import_ssh_key'),
        label: t('field_sshKey'),
        confirmLabel: t('import'),
        maxLines: 8,
        monospace: true,
        autocorrect: false,
        enableSuggestions: false,
      );
      if (pem == null || pem.trim().isEmpty || !mounted) return;
      try {
        final parsed = SshKeys.parseOpenSshEd25519(
          pem,
          comment: _title.text.trim().isEmpty ? null : _title.text.trim(),
        );
        applySshKey(parsed);
      } on FormatException {
        showSnack(context, t('ssh_key_invalid'), kind: SnackKind.error);
      }
    }

    void generateKey() {
      final key = SshKeys.generateEd25519(comment: _title.text.trim());
      applySshKey(key);
      showSnack(context, t('ssh_key_generated'), kind: SnackKind.success);
    }

    if (existing == null) {
      return Container(
        decoration: BoxDecoration(
          color: dark
              ? scheme.surfaceContainerHigh
              : scheme.surfaceContainerLow,
          borderRadius: BorderRadius.circular(18),
        ),
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(label, style: Theme.of(context).textTheme.titleSmall),
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                FilledButton.tonalIcon(
                  key: Key('field.$id.generate_ssh'),
                  onPressed: generateKey,
                  icon: const Icon(Symbols.key_rounded),
                  label: Text(t('generate_ssh_key')),
                ),
                OutlinedButton.icon(
                  key: Key('field.$id.import_ssh'),
                  onPressed: importPem,
                  icon: const Icon(Symbols.upload_file_rounded),
                  label: Text(t('import_ssh_key')),
                ),
              ],
            ),
          ],
        ),
      );
    }

    return Container(
      decoration: BoxDecoration(
        color: dark ? scheme.surfaceContainerHigh : scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(18),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          FieldRow(
            label: '$label (${existing.keyType})',
            value: Text(
              '${t('ssh_fingerprint')}: ${existing.fingerprint}',
              style: const TextStyle(fontFamily: 'monospace', fontSize: 13),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
            child: Wrap(
              spacing: 4,
              children: [
                TextButton.icon(
                  onPressed: () => copyValue(
                    context,
                    ref,
                    existing.publicKey,
                    sensitive: false,
                  ),
                  icon: const Icon(Symbols.content_copy_rounded),
                  label: Text(t('copy_public_key')),
                ),
                TextButton.icon(
                  onPressed: generateKey,
                  icon: const Icon(Symbols.autorenew_rounded),
                  label: Text(t('generate_ssh_key')),
                ),
                TextButton.icon(
                  key: Key('field.$id.remove_ssh'),
                  onPressed: () => _touch(() => j['value'] = null),
                  icon: const Icon(Symbols.delete_rounded),
                  label: Text(t('remove')),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// True while an attachment uploads: Save waits for it, or the item would be saved
  /// without the file and the upload would end up unlinked.
  bool _uploading = false;

  Future<void> _attachFile() async {
    if (_uploading) return;
    final liso = ref.read(lisoProvider).requireValue;
    final existingFiles = liso.files
        .list(_vaultId)
        .where((f) => !_attachments.contains(f.fileId))
        .toList();
    final choice = await showAdaptiveSheet<String>(
      context,
      title: t('attach_file'),
      builder: (c) => ListView(
        shrinkWrap: true,
        padding: const EdgeInsets.only(bottom: 16),
        children: [
          ListTile(
            key: const Key('edit.attach.upload'),
            leading: const Icon(Symbols.upload_rounded),
            title: Text(t('upload_new_file')),
            onTap: () => Navigator.pop(c, 'upload'),
          ),
          if (existingFiles.isNotEmpty) ...[
            const Divider(height: 1),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
              child: Text(
                t('choose_existing_file'),
                style: Theme.of(c).textTheme.labelMedium,
              ),
            ),
            for (final f in existingFiles)
              ListTile(
                leading: const Icon(Symbols.attach_file_rounded),
                title: Text(f.nameValue),
                onTap: () => Navigator.pop(c, 'pick:${f.fileId}'),
              ),
          ],
        ],
      ),
    );
    if (choice == null || !mounted) return;
    if (choice.startsWith('pick:')) {
      final fid = choice.substring(5);
      _touch(() {
        if (!_attachments.contains(fid)) _attachments.add(fid);
      });
      return;
    }
    setState(() => _uploading = true);
    try {
      final ent = await liso.entitlements();
      if (!ent.files) {
        if (mounted) {
          showSnack(context, t('files_unavailable'), kind: SnackKind.error);
        }
        return;
      }
      final picked = await pickFileBytes();
      if (picked == null || !mounted) return;
      final manifest = await liso.files.upload(
        _vaultId,
        picked.bytes,
        name: picked.name,
        mime: guessMime(picked.name),
      );
      if (!mounted) return;
      _touch(() => _attachments.add(manifest.fileId));
      showSnack(context, t('successfully_uploaded'), kind: SnackKind.success);
    } on Object catch (e) {
      if (mounted) showError(context, e);
    } finally {
      if (mounted) setState(() => _uploading = false);
    }
  }

  String _matchLabel(UrlMatch m) => switch (m) {
    UrlMatch.domain => t('url_match_domain'),
    UrlMatch.host => t('url_match_host'),
    UrlMatch.exact => t('url_match_exact'),
    UrlMatch.never => t('url_match_never'),
  };

  Widget _editor(Map<String, Object?> j, {bool custom = false}) {
    final id = j['id']! as String;
    final type = j['type']! as String;
    final f = ItemField.fromJson(j);
    final tf = _tmpl?.field(id);
    final label = fieldLabel(f, _tmpl);
    Widget withRemove(Widget w) => custom
        ? Row(
            children: [
              Expanded(child: w),
              IconButton(
                tooltip: t('remove'),
                icon: const Icon(Symbols.remove_circle_rounded),
                onPressed: () =>
                    _touch(() => _fields.removeWhere((x) => x['id'] == id)),
              ),
            ],
          )
        : w;
    Widget pad(Widget w) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: withRemove(w),
    );
    switch (type) {
      case 'section':
        return withRemove(SectionTitle(label));
      case 'divider':
        return withRemove(const Divider());
      case 'spacer':
        return const SizedBox(height: 12);
      case 'toggle':
        return pad(
          SwitchListTile(
            title: Text(label),
            value: j['value'] == true,
            onChanged: (v) => _touch(() => j['value'] = v),
          ),
        );
      case 'slider':
        final min = (tf?.min ?? 0).toDouble();
        final max = (tf?.max ?? 100).toDouble();
        final v = ((j['value'] as num?)?.toDouble() ?? min).clamp(min, max);
        return pad(
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('$label: ${v.toStringAsFixed(0)}'),
              Slider(
                value: v,
                min: min,
                max: max,
                divisions: tf?.step == null
                    ? null
                    : ((max - min) / tf!.step!).round(),
                onChanged: (x) => _touch(() => j['value'] = x),
              ),
            ],
          ),
        );
      case 'choices' when tf != null && tf.choices.isNotEmpty:
        final cur = _ctl[id]!.text;
        return pad(
          DropdownButtonFormField<String>(
            initialValue: tf.choices.any((c) => c.value == cur) ? cur : null,
            decoration: InputDecoration(labelText: label),
            items: [
              for (final c in tf.choices)
                DropdownMenuItem(value: c.value, child: Text(c.label)),
            ],
            onChanged: (v) => _touch(() => _ctl[id]!.text = v ?? ''),
          ),
        );
      case 'date' when _ctl[id] != null:
        final c = _ctl[id]!;
        return pad(
          _pickerField(
            key: Key('field.$id'),
            label: label,
            text: c.text.isEmpty ? '' : displayDateValue(c.text),
            icon: Symbols.calendar_today_rounded,
            onTap: () => _pickDate(id, label),
            onClear: () => _touch(c.clear),
          ),
        );
      case 'monthYear' when _ctl[id] != null:
        final c = _ctl[id]!;
        return pad(
          _pickerField(
            key: Key('field.$id'),
            label: label,
            text: c.text.isEmpty ? '' : displayMonthYear(c.text),
            icon: Symbols.event_rounded,
            onTap: () => _pickMonthYear(id, label),
            onClear: () => _touch(c.clear),
          ),
        );
      case 'address':
        final m = _sub[id]!;
        return pad(
          Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(label, style: Theme.of(context).textTheme.labelLarge),
              for (final (k, key) in [
                ('street1', 'street_1'),
                ('street2', 'street_2'),
                ('city', 'city'),
                ('state', 'state_province'),
                ('zip', 'zip_code'),
                ('country', 'country'),
              ])
                Builder(
                  builder: (_) {
                    final cfg = FieldInputConfig.forAddressPart(k);
                    return Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: TextFormField(
                        controller: m[k],
                        keyboardType: cfg.keyboardType,
                        textCapitalization: cfg.textCapitalization,
                        autocorrect: cfg.autocorrect,
                        enableSuggestions: cfg.enableSuggestions,
                        textInputAction: cfg.textInputAction,
                        decoration: InputDecoration(labelText: t(key)),
                      ),
                    );
                  },
                ),
            ],
          ),
        );
      case 'coordinates':
        final m = _sub[id]!;
        const coordKeyboard = TextInputType.numberWithOptions(
          signed: true,
          decimal: true,
        );
        return pad(
          Row(
            children: [
              Expanded(
                child: TextFormField(
                  controller: m['lat'],
                  keyboardType: coordKeyboard,
                  autocorrect: false,
                  enableSuggestions: false,
                  textInputAction: TextInputAction.next,
                  decoration: InputDecoration(labelText: t('latitude')),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: TextFormField(
                  controller: m['lng'],
                  keyboardType: coordKeyboard,
                  autocorrect: false,
                  enableSuggestions: false,
                  textInputAction: TextInputAction.next,
                  decoration: InputDecoration(labelText: t('longitude')),
                ),
              ),
            ],
          ),
        );
      case 'totp' || 'hotp':
        return pad(_otpEditor(j, label));
      case 'sshKey':
        return pad(_sshKeyEditor(j, label));
      default:
        if (_readOnlyTypes.contains(type)) {
          return ListTile(
            title: Text(label),
            subtitle: Text(t('field_not_editable')),
          );
        }
        final c = _ctl[id];
        if (c == null) return const SizedBox();
        final multi =
            type == 'textArea' || type == 'richText' || type == 'mnemonicSeed';
        final cfg = FieldInputConfig.forItemField(
          type: type,
          key: id,
          label: tf?.label ?? label,
          sensitive: f.sensitive,
        );
        if (f.sensitive && !multi) {
          return pad(
            Row(
              children: [
                Expanded(
                  child: PasswordField(
                    fieldKey: Key('field.$id'),
                    controller: c,
                    label: label,
                    showStrength: type == 'password',
                    keyboardType: cfg.keyboardType,
                    textCapitalization: cfg.textCapitalization,
                    textInputAction: cfg.textInputAction,
                    inputFormatters: cfg.inputFormatters,
                    monospace: cfg.monospace,
                    validator: (v) => _validate(tf, v),
                  ),
                ),
                if (type == 'password' || type == 'pin')
                  Padding(
                    padding: const EdgeInsetsDirectional.only(start: 6),
                    child: IconButton.filledTonal(
                      tooltip: t('generate'),
                      icon: const Icon(Symbols.casino_rounded),
                      onPressed: () => _generate(id),
                    ),
                  ),
              ],
            ),
          );
        }
        ref.watch(vaultRevisionProvider);
        final canGenerateAlias =
            (type == 'email' || id == 'email' || id == 'username') &&
            (ref.watch(lisoOrNullProvider)?.aliases.isConfigured ?? false);
        final textField = TextFormField(
          key: Key('field.$id'),
          controller: c,
          minLines: multi ? 2 : 1,
          maxLines: multi ? 8 : 1,
          keyboardType: cfg.keyboardType,
          textCapitalization: cfg.textCapitalization,
          autocorrect: cfg.autocorrect,
          enableSuggestions: cfg.enableSuggestions,
          enableIMEPersonalizedLearning: cfg.enableIMEPersonalizedLearning,
          textInputAction: cfg.textInputAction,
          inputFormatters: cfg.inputFormatters,
          onTapOutside: keyboardHasNoReturnKey(cfg.keyboardType)
              ? dismissKeyboard
              : null,
          style: cfg.monospace
              ? const TextStyle(fontFamily: 'monospace')
              : null,
          decoration: InputDecoration(labelText: label, hintText: tf?.hint),
          validator: (v) => _validate(tf, v),
        );
        if (canGenerateAlias) {
          return pad(
            Row(
              children: [
                Expanded(child: textField),
                Padding(
                  padding: const EdgeInsetsDirectional.only(start: 6),
                  child: IconButton.filledTonal(
                    key: Key('field.$id.alias'),
                    tooltip: t('generate_masked_email'),
                    icon: _generatingAlias
                        ? const SizedBox.square(
                            dimension: 18,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Symbols.alternate_email_rounded),
                    onPressed: _generatingAlias
                        ? null
                        : () => _generateAlias(id),
                  ),
                ),
              ],
            ),
          );
        }
        return pad(textField);
    }
  }

  String? _validate(TemplateField? tf, String? v) {
    if (tf == null) return null;
    if (tf.required && (v == null || v.isEmpty)) return t('required');
    if (v != null && v.isNotEmpty && !tf.validate(v)) {
      return tf.validationMessage ?? t('invalid_value');
    }
    return null;
  }

  /// "Personal · Work · #travel · Favorite": what "More Options" holds, at a glance.
  String _optionsSummary(
    List<(StoredVault, String)> vaults,
    List<FolderRecord> folders,
  ) {
    final repo = ref.read(vaultRepositoryProvider);
    final parts = <String>[
      if (vaults.length > 1) repo?.vaultName(_vaultId) ?? '',
      if (folders.where((f) => f.id == _folderId).firstOrNull case final f?)
        f.nameValue,
      for (final tag in _splitTags(_tags.text)) '#$tag',
      if (_favorite) t('favorite'),
      if (_protected) t('protected'),
    ].where((s) => s.isNotEmpty).toList();
    return parts.isEmpty ? t('more_options_hint') : parts.join(' · ');
  }

  Widget _disclosure({
    required Key key,
    required bool open,
    required String label,
    String? subtitle,
    required VoidCallback onTap,
  }) {
    final theme = Theme.of(context);
    return Material(
      key: key,
      color: Colors.transparent,
      child: ListTile(
        contentPadding: const EdgeInsets.symmetric(horizontal: 4),
        onTap: onTap,
        title: Text(
          label,
          style: theme.textTheme.titleSmall?.copyWith(
            color: theme.colorScheme.primary,
          ),
        ),
        subtitle: subtitle == null
            ? null
            : Text(subtitle, maxLines: 1, overflow: TextOverflow.ellipsis),
        trailing: AnimatedRotation(
          turns: open ? 0.5 : 0,
          duration: const Duration(milliseconds: 200),
          child: Icon(
            Symbols.expand_more_rounded,
            color: theme.colorScheme.primary,
          ),
        ),
      ),
    );
  }

  Widget _reveal(bool open, List<Widget> children) => AnimatedSize(
    duration: const Duration(milliseconds: 220),
    curve: Curves.easeOutCubic,
    alignment: Alignment.topCenter,
    child: open
        ? Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: children,
          )
        : const SizedBox(width: double.infinity),
  );

  @override
  Widget build(BuildContext context) {
    final item = _item;
    if (item == null) return Scaffold(appBar: AppBar());
    // A protected item opened here directly (a link, not from its unlocked item screen).
    if (!_isNew &&
        item.protected &&
        !ref.watch(revealedProtectedProvider).contains(item.id)) {
      return Scaffold(
        appBar: AppBar(leading: const CloseButton()),
        body: EmptyState(
          icon: Symbols.shield_rounded,
          title: t('protected_item'),
          message: t('protected_item_desc'),
          action: FilledButton(
            key: const Key('item.reveal'),
            onPressed: () async {
              if (await reauthenticate(
                context,
                ref,
                reason: t('authenticate_to_view'),
              )) {
                _revealedHere = true;
                ref.read(revealedProtectedProvider.notifier).reveal(item.id);
              }
            },
            child: Text(t('authenticate')),
          ),
        ),
      );
    }
    return ForgetRevealOnClose(
      itemId: item.id,
      onlyIf: () => _revealedHere,
      child: _buildEditor(context, item),
    );
  }

  List<String> _currentUrls() {
    final out = <String>[];
    if (_urlFieldId case final id?) {
      final raw = _ctl[id]?.text.trim() ?? '';
      if (raw.isNotEmpty) out.add(_withScheme(raw));
    }
    for (final entry in _urls) {
      final raw = entry.ctl.text.trim();
      if (raw.isNotEmpty) out.add(_withScheme(raw));
    }
    return out;
  }

  String? _currentFolderName(List<FolderRecord> folders) {
    if (_folderId == null) return null;
    for (final f in folders) {
      if (f.id == _folderId) return f.nameValue;
    }
    return null;
  }

  Future<void> _pickIcon(
    ItemRecord item,
    List<FolderRecord> folders,
  ) async {
    final res = await pickItemIcon(
      context,
      currentIcon: _icon,
      title: _title.text,
      template: _tmpl,
      urls: _currentUrls(),
      appIds: item.appIds,
      folderName: _currentFolderName(folders),
      issuer: itemOtpIssuer(item),
      packs: ref.read(packsProvider),
    );
    if (res != null && mounted) {
      _touch(() => _icon = res.icon);
    }
  }

  /// Whether this screen revealed the protected item itself (then it forgets it on close).
  bool _revealedHere = false;

  Widget _buildEditor(BuildContext context, ItemRecord item) {
    final theme = Theme.of(context);
    final vaults = ref
        .watch(vaultsProvider)
        .where((v) => v.$1.role != VaultRole.viewer.wire)
        .toList();
    final folders = ref.watch(foldersProvider(_vaultId));
    final parts = _partition();
    final moreCount = parts.more
        .where((j) => !layoutFieldTypes.contains(j['type']))
        .length;
    final onlyNotes =
        parts.essentials.isEmpty && parts.more.isEmpty && parts.custom.isEmpty;
    final notesCtl = _notesFieldId == null ? null : _ctl[_notesFieldId];
    return PopScope(
      canPop: !_dirty,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _confirmLeave();
      },
      child: Scaffold(
        appBar: AppBar(
          leading: const CloseButton(),
          title: Text(
            _isNew
                ? t('new_item', args: {'type': _tmpl?.title ?? t('item')})
                : t('edit'),
          ),
          actions: [
            Padding(
              padding: const EdgeInsetsDirectional.only(end: 16),
              child: BusyButton(
                key: const Key('edit.save'),
                label: t('save'),
                compact: true,
                busy: _uploading,
                onPressed: _save,
              ),
            ),
          ],
        ),
        body: Form(
          key: _form,
          onChanged: () {
            if (!_dirty) setState(() => _dirty = true);
          },
          child: PageBody(
            child: ListView(
              padding: EdgeInsets.fromLTRB(
                16,
                4,
                16,
                bottomInset(context, extra: 48),
              ),
              children: [
                // Header: the item's icon (tap to customize) and a large borderless title.
                Padding(
                  padding: const EdgeInsets.only(bottom: 12),
                  child: Row(
                    children: [
                      Tooltip(
                        message: t('choose_icon'),
                        child: InkWell(
                          key: const Key('edit.icon'),
                          borderRadius: BorderRadius.circular(16),
                          onTap: () => _pickIcon(item, folders),
                          child: Stack(
                            clipBehavior: Clip.none,
                            children: [
                              ItemAvatar(
                                template: _tmpl,
                                title: _title.text,
                                overrideIcon: _icon ?? '',
                                urls: _currentUrls(),
                                appIds: item.appIds,
                                folderName: _currentFolderName(folders),
                                issuer: itemOtpIssuer(item),
                                size: 52,
                              ),
                              Positioned(
                                right: -4,
                                bottom: -4,
                                child: Container(
                                  width: 20,
                                  height: 20,
                                  decoration: BoxDecoration(
                                    color: theme.colorScheme.secondaryContainer,
                                    shape: BoxShape.circle,
                                    border: Border.all(
                                      color: theme.colorScheme.surface,
                                      width: 1.5,
                                    ),
                                  ),
                                  child: Icon(
                                    Symbols.edit_rounded,
                                    size: 12,
                                    color: theme
                                        .colorScheme
                                        .onSecondaryContainer,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                      const SizedBox(width: 14),
                      Expanded(
                        child: TextFormField(
                          key: const Key('edit.title'),
                          controller: _title,
                          autofocus: _isNew,
                          textCapitalization: TextCapitalization.words,
                          textInputAction: TextInputAction.next,
                          onChanged: (_) => setState(() {}),
                          style: theme.textTheme.headlineSmall?.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                          decoration: InputDecoration(
                            hintText: t('title'),
                            filled: false,
                            border: InputBorder.none,
                            enabledBorder: InputBorder.none,
                            focusedBorder: InputBorder.none,
                            contentPadding: const EdgeInsets.symmetric(
                              vertical: 8,
                            ),
                          ),
                          validator: (v) => (v == null || v.trim().isEmpty)
                              ? t('required')
                              : null,
                        ),
                      ),
                    ],
                  ),
                ),
                for (final j in parts.essentials) _editor(j),
                if (moreCount > 0) ...[
                  _disclosure(
                    key: const Key('edit.more_fields'),
                    open: _moreFields,
                    label: _moreFields
                        ? t('show_fewer_fields')
                        : tp('show_more_fields', moreCount),
                    onTap: () => setState(() => _moreFields = !_moreFields),
                  ),
                  _reveal(_moreFields, [
                    for (final j in parts.more) _editor(j),
                  ]),
                ],
                for (final j in parts.custom) _editor(j, custom: true),
                Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: TextButton.icon(
                    key: const Key('edit.add_field'),
                    onPressed: _addField,
                    icon: const Icon(Symbols.add_rounded),
                    label: Text(t('add_field')),
                  ),
                ),
                const SizedBox(height: 8),
                if (notesCtl != null)
                  TextFormField(
                    key: Key('field.$_notesFieldId'),
                    controller: notesCtl,
                    minLines: onlyNotes ? 8 : 3,
                    maxLines: onlyNotes ? 24 : 10,
                    keyboardType: TextInputType.multiline,
                    textCapitalization: TextCapitalization.sentences,
                    textInputAction: TextInputAction.newline,
                    decoration: InputDecoration(
                      labelText: t('notes'),
                      alignLabelWithHint: true,
                    ),
                  ),
                if (notesCtl == null || _notes.text.isNotEmpty) ...[
                  if (notesCtl != null) const SizedBox(height: 12),
                  TextFormField(
                    key: const Key('edit.notes'),
                    controller: _notes,
                    minLines: onlyNotes && notesCtl == null ? 8 : 3,
                    maxLines: 10,
                    keyboardType: TextInputType.multiline,
                    textCapitalization: TextCapitalization.sentences,
                    textInputAction: TextInputAction.newline,
                    decoration: InputDecoration(
                      labelText: t('notes'),
                      alignLabelWithHint: true,
                    ),
                  ),
                ],
                const SizedBox(height: 12),
                _disclosure(
                  key: const Key('edit.more_options'),
                  open: _moreOptions,
                  label: t('more_options'),
                  subtitle: _moreOptions
                      ? null
                      : _optionsSummary(vaults, folders),
                  onTap: () => setState(() => _moreOptions = !_moreOptions),
                ),
                _reveal(_moreOptions, [
                  if (_isNew && vaults.length > 1)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 12),
                      child: DropdownButtonFormField<String>(
                        initialValue:
                            vaults.any((v) => v.$1.vaultId == _vaultId)
                            ? _vaultId
                            : vaults.first.$1.vaultId,
                        decoration: InputDecoration(labelText: t('vault')),
                        items: [
                          for (final (v, name) in vaults)
                            DropdownMenuItem(
                              value: v.vaultId,
                              child: Text(name),
                            ),
                        ],
                        onChanged: (v) => _touch(() {
                          _vaultId = v ?? _vaultId;
                          _folderId = null;
                        }),
                      ),
                    ),
                  DropdownButtonFormField<String?>(
                    initialValue: folders.any((f) => f.id == _folderId)
                        ? _folderId
                        : null,
                    decoration: InputDecoration(labelText: t('folder')),
                    items: [
                      DropdownMenuItem(value: null, child: Text(t('none'))),
                      for (final f in folders)
                        DropdownMenuItem(value: f.id, child: Text(f.nameValue)),
                    ],
                    onChanged: (v) => _touch(() => _folderId = v),
                  ),
                  const SizedBox(height: 12),
                  TextFormField(
                    controller: _tags,
                    autocorrect: false,
                    textCapitalization: TextCapitalization.none,
                    textInputAction: TextInputAction.done,
                    decoration: InputDecoration(
                      labelText: t('tags'),
                      helperText: t('tags_help'),
                    ),
                    onChanged: (_) => setState(() {}),
                  ),
                  const SizedBox(height: 4),
                  SwitchListTile(
                    contentPadding: const EdgeInsets.symmetric(horizontal: 4),
                    title: Text(t('favorite')),
                    value: _favorite,
                    onChanged: (v) => _touch(() => _favorite = v),
                  ),
                  SwitchListTile(
                    key: const Key('edit.protected'),
                    contentPadding: const EdgeInsets.symmetric(horizontal: 4),
                    title: Text(t('protected')),
                    subtitle: Text(t('protected_toggle_desc')),
                    value: _protected,
                    onChanged: (v) => _touch(() => _protected = v),
                  ),
                  SectionTitle(t('attachments')),
                  for (final fid in _attachments)
                    Builder(
                      builder: (context) {
                        final m = ref
                            .read(lisoOrNullProvider)
                            ?.files
                            .manifest(_vaultId, fid);
                        return ListTile(
                          contentPadding: EdgeInsets.zero,
                          leading: const Icon(Symbols.attach_file_rounded),
                          title: Text(m?.nameValue ?? fid),
                          trailing: IconButton(
                            tooltip: t('detach'),
                            icon: const Icon(Symbols.remove_circle_rounded),
                            onPressed: () =>
                                _touch(() => _attachments.remove(fid)),
                          ),
                        );
                      },
                    ),
                  Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: TextButton.icon(
                      key: const Key('edit.attach_file'),
                      onPressed: _uploading ? null : _attachFile,
                      icon: _uploading
                          ? const SizedBox.square(
                              dimension: 18,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Symbols.attach_file_add_rounded),
                      label: Text(t('attach_file')),
                    ),
                  ),
                  SectionTitle(
                    _urlFieldId == null ? t('websites') : t('other_websites'),
                  ),
                  for (final (i, entry) in _urls.indexed)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: Row(
                        children: [
                          Expanded(
                            child: TextFormField(
                              controller: entry.ctl,
                              keyboardType: TextInputType.url,
                              autocorrect: false,
                              enableSuggestions: false,
                              textCapitalization: TextCapitalization.none,
                              textInputAction: i == _urls.length - 1
                                  ? TextInputAction.done
                                  : TextInputAction.next,
                              decoration: InputDecoration(
                                hintText: 'https://',
                                suffixIcon: IconButton(
                                  tooltip: t('remove'),
                                  icon: const Icon(
                                    Symbols.remove_circle_rounded,
                                  ),
                                  onPressed: () => _touch(
                                    () => _urls.removeAt(i).ctl.dispose(),
                                  ),
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          SizedBox(
                            width: 124,
                            child: DropdownButtonFormField<UrlMatch>(
                              initialValue: entry.match,
                              isExpanded: true,
                              items: [
                                for (final m in UrlMatch.values)
                                  DropdownMenuItem(
                                    value: m,
                                    child: Text(
                                      _matchLabel(m),
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                  ),
                              ],
                              onChanged: (m) {
                                if (m == null) return;
                                _touch(
                                  () => _urls[i] = (ctl: entry.ctl, match: m),
                                );
                              },
                            ),
                          ),
                        ],
                      ),
                    ),
                  Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: TextButton.icon(
                      onPressed: () => _touch(
                        () => _urls.add((
                          ctl: TextEditingController(),
                          match: UrlMatch.domain,
                        )),
                      ),
                      icon: const Icon(Symbols.add_link_rounded),
                      label: Text(t('add_website')),
                    ),
                  ),
                ]),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// The field types for "Add Field": the common ones, then the rest on request.
class _FieldTypePicker extends StatefulWidget {
  const _FieldTypePicker({required this.onPick});
  final ValueChanged<String> onPick;

  @override
  State<_FieldTypePicker> createState() => _FieldTypePickerState();
}

class _FieldTypePickerState extends State<_FieldTypePicker> {
  bool _all = false;

  @override
  Widget build(BuildContext context) {
    final types = _all ? addableFieldTypes : commonFieldTypes;
    return ListView(
      shrinkWrap: true,
      padding: const EdgeInsets.only(bottom: 16),
      children: [
        for (final ty in types)
          ListTile(
            key: Key('field_type.$ty'),
            leading: Icon(fieldTypeIcon(ty)),
            title: Text(t('field_$ty')),
            onTap: () => widget.onPick(ty),
          ),
        if (!_all)
          ListTile(
            leading: const Icon(Symbols.more_horiz_rounded),
            title: Text(t('more_field_types')),
            onTap: () => setState(() => _all = true),
          ),
      ],
    );
  }
}
