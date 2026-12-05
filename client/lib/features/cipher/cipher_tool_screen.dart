// SPDX-License-Identifier: AGPL-3.0-only
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:liso_sdk/liso_sdk.dart';
import 'package:material_ui/material_ui.dart';
import 'package:material_symbols_icons/symbols.dart';

import '../shell/adaptive_shell.dart';
import '../../core/file_io.dart';
import '../../l10n/l10n.dart';
import '../../state/providers.dart';
import '../../ui/snack.dart';
import '../../ui/theme.dart' show softFill;
import '../../ui/widgets.dart';
import '../settings/settings_tiles.dart';
import '../../ui/insets.dart';

/// Cipher Tool v2 (LISO2T text / LISO2C files) with the account key or a passphrase; falls back
/// to Liso 1.x output when a v1 recovery phrase is given.
class CipherToolScreen extends ConsumerStatefulWidget {
  const CipherToolScreen({super.key});

  @override
  ConsumerState<CipherToolScreen> createState() => _CipherToolScreenState();
}

class _CipherToolScreenState extends ConsumerState<CipherToolScreen> {
  final _input = TextEditingController();
  final _passphrase = TextEditingController();
  final _v1 = TextEditingController();
  String _output = '';
  bool _usePassphrase = false;

  @override
  void dispose() {
    _input.dispose();
    _passphrase.dispose();
    _v1.dispose();
    super.dispose();
  }

  CipherToolService get _tool => ref.read(lisoProvider).requireValue.cipherTool;
  String? get _pp =>
      _usePassphrase && _passphrase.text.isNotEmpty ? _passphrase.text : null;
  String? get _v1Phrase => _v1.text.trim().isEmpty ? null : _v1.text.trim();

  Future<void> _encryptText() async {
    final out = await _tool.encryptTextAsync(_input.text, passphrase: _pp);
    if (mounted) setState(() => _output = out);
  }

  Future<void> _decryptText() async {
    final r = await _tool.decryptTextAsync(
      _input.text.trim(),
      passphrase: _pp,
      v1Mnemonic: _v1Phrase,
    );
    if (!mounted) return;
    setState(() => _output = r.value);
    if (r.wasV1 && mounted) showSnack(context, t('decrypted_v1'));
  }

  Future<void> _signText() async {
    final liso = ref.read(lisoProvider).requireValue;
    final signed = liso.signing.signText(_input.text);
    if (mounted) setState(() => _output = signed);
  }

  Future<void> _verifyText() async {
    final verified = SigningService.verifyText(_input.text);
    if (mounted) {
      setState(() => _output = verified.message);
      showSnack(
        context,
        t('signature_verified', args: {'signer': verified.signer}),
        kind: SnackKind.success,
      );
    }
  }

  Future<void> _file(bool encrypt) async {
    final f = await pickFileBytes();
    if (f == null) return;
    if (encrypt) {
      final out = await _tool.encryptFileAsync(f.bytes, passphrase: _pp);
      if (await saveBytes('${f.name}.liso2c', out) && mounted) {
        showSnack(context, t('save_successful'), kind: SnackKind.success);
      }
    } else {
      final r = await _tool.decryptFileAsync(
        f.bytes,
        passphrase: _pp,
        v1Mnemonic: _v1Phrase,
      );
      final name = f.name.replaceAll(RegExp(r'\.(liso2c|liso\.enc|enc)$'), '');
      if (await saveBytes(name == f.name ? '$name.decrypted' : name, r.value) &&
          mounted) {
        showSnack(context, t('save_successful'), kind: SnackKind.success);
      }
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: SettingsAppBar(
      title: t('encryption_tool'),
      actions: [if (!isPhoneLayout(context)) const ShellActions()],
    ),
    body: PageBody(
      child: ListView(
        padding: EdgeInsets.only(bottom: bottomInset(context, extra: 40)),
        children: [
          SettingsNote(t('cipher_tool_desc'), top: 12),
          SettingsSwitchRow(
            icon: Symbols.password_rounded,
            title: t('use_passphrase'),
            subtitle: t('use_passphrase_desc'),
            value: _usePassphrase,
            onChanged: (v) => setState(() => _usePassphrase = v),
          ),
          if (_usePassphrase)
            SettingsBlock(
              top: 4,
              child: PasswordField(
                controller: _passphrase,
                label: t('passphrase'),
                textInputAction: TextInputAction.next,
              ),
            ),
          SettingsBlock(
            top: 12,
            child: TextField(
              key: const Key('cipher.input'),
              controller: _input,
              minLines: 4,
              maxLines: 10,
              keyboardType: TextInputType.multiline,
              textCapitalization: TextCapitalization.sentences,
              enableIMEPersonalizedLearning: false,
              decoration: InputDecoration(labelText: t('text')),
            ),
          ),
          SettingsBlock(
            top: 4,
            child: Column(
              children: [
                Row(
                  children: [
                    Expanded(
                      child: BusyButton(
                        label: t('encrypt'),
                        onPressed: _encryptText,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: BusyButton(
                        label: t('decrypt'),
                        onPressed: _decryptText,
                        outlined: true,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    Expanded(
                      child: BusyButton(
                        label: t('sign_message'),
                        icon: Symbols.draw_rounded,
                        onPressed: _signText,
                        outlined: true,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: BusyButton(
                        label: t('verify_signature'),
                        icon: Symbols.verified_rounded,
                        onPressed: _verifyText,
                        outlined: true,
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
          if (_output.isNotEmpty)
            SettingsBlock(
              top: 8,
              child: Material(
                color: softFill(Theme.of(context).colorScheme),
                borderRadius: BorderRadius.circular(16),
                clipBehavior: Clip.antiAlias,
                child: ListTile(
                  contentPadding: const EdgeInsets.fromLTRB(16, 6, 8, 6),
                  title: SelectableText(
                    _output,
                    key: const Key('cipher.output'),
                  ),
                  trailing: CopyButton(value: _output),
                ),
              ),
            ),
          SettingsSectionHeader(t('files')),
          SettingsBlock(
            top: 4,
            child: Row(
              children: [
                Expanded(
                  child: BusyButton(
                    label: t('encrypt_file'),
                    icon: Symbols.lock_rounded,
                    onPressed: () => _file(true),
                    outlined: true,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: BusyButton(
                    label: t('decrypt_file'),
                    icon: Symbols.lock_open_rounded,
                    onPressed: () => _file(false),
                    outlined: true,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          ExpansionTile(
            tilePadding: const EdgeInsets.symmetric(
              horizontal: 20,
              vertical: 4,
            ),
            childrenPadding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
            leading: SettingsIconBadge(
              icon: Symbols.history_rounded,
              color: SettingsAccent.slate(context),
            ),
            title: Text(
              t('liso_v1_output'),
              style: Theme.of(context).textTheme.titleMedium?.copyWith(
                fontSize: 15.5,
                fontWeight: FontWeight.w600,
                letterSpacing: -0.15,
              ),
            ),
            children: [
              TextField(
                controller: _v1,
                minLines: 2,
                maxLines: 3,
                keyboardType: TextInputType.multiline,
                textCapitalization: TextCapitalization.none,
                autocorrect: false,
                enableSuggestions: false,
                enableIMEPersonalizedLearning: false,
                style: const TextStyle(fontFamily: 'monospace'),
                decoration: InputDecoration(
                  labelText: t('v1_recovery_phrase'),
                  helperText: t('v1_recovery_phrase_help'),
                ),
              ),
            ],
          ),
        ],
      ),
    ),
  );
}
