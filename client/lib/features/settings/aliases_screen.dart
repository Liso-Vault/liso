// SPDX-License-Identifier: AGPL-3.0-only
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:liso_sdk/liso_sdk.dart';
import 'package:material_ui/material_ui.dart';
import 'package:material_symbols_icons/symbols.dart';

import '../../l10n/l10n.dart';
import '../../state/providers.dart';
import '../../ui/snack.dart';
import '../../ui/widgets.dart';
import 'settings_tiles.dart';
import '../../ui/insets.dart';

/// Encrypted configuration for masked-email alias providers (SimpleLogin, addy.io, Fastmail).
class AliasesScreen extends ConsumerStatefulWidget {
  const AliasesScreen({super.key});

  @override
  ConsumerState<AliasesScreen> createState() => _AliasesScreenState();
}

class _AliasesScreenState extends ConsumerState<AliasesScreen> {
  EmailAliasProvider _provider = EmailAliasProvider.simpleLogin;
  final _apiKeyCtl = TextEditingController();
  final _baseUrlCtl = TextEditingController();
  final _domainCtl = TextEditingController();
  bool _saving = false;
  bool _testing = false;
  bool _obscure = true;

  @override
  void initState() {
    super.initState();
    final cfg = ref.read(lisoOrNullProvider)?.aliases.getConfig();
    if (cfg != null) {
      _provider = cfg.provider;
      _apiKeyCtl.text = cfg.apiKey;
      _baseUrlCtl.text = cfg.baseUrl ?? '';
      _domainCtl.text = cfg.domain ?? '';
    }
  }

  @override
  void dispose() {
    _apiKeyCtl.dispose();
    _baseUrlCtl.dispose();
    _domainCtl.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final liso = ref.read(lisoProvider).requireValue;
    final key = _apiKeyCtl.text.trim();
    setState(() => _saving = true);
    try {
      if (key.isEmpty) {
        await liso.aliases.saveConfig(null);
      } else {
        await liso.aliases.saveConfig(
          EmailAliasConfig(
            provider: _provider,
            apiKey: key,
            baseUrl: _baseUrlCtl.text.trim().isEmpty
                ? null
                : _baseUrlCtl.text.trim(),
            domain: _domainCtl.text.trim().isEmpty
                ? null
                : _domainCtl.text.trim(),
          ),
        );
      }
      if (mounted) {
        showSnack(context, t('save_successful'), kind: SnackKind.success);
      }
    } on Object catch (e) {
      if (mounted) showError(context, e);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _generateNow() async {
    final liso = ref.read(lisoProvider).requireValue;
    final key = _apiKeyCtl.text.trim();
    if (key.isEmpty) return;
    setState(() => _testing = true);
    try {
      final email = await liso.aliases.generate(
        overrideConfig: EmailAliasConfig(
          provider: _provider,
          apiKey: key,
          baseUrl: _baseUrlCtl.text.trim().isEmpty
              ? null
              : _baseUrlCtl.text.trim(),
          domain: _domainCtl.text.trim().isEmpty
              ? null
              : _domainCtl.text.trim(),
        ),
      );
      if (!mounted) return;
      await copyValue(context, ref, email, sensitive: false);
      if (!mounted) return;
      showSnack(context, email, kind: SnackKind.success);
    } on Object catch (e) {
      if (mounted) showError(context, e);
    } finally {
      if (mounted) setState(() => _testing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final liso = ref.watch(lisoOrNullProvider);
    if (liso == null || !liso.isUnlocked) return const Scaffold();
    return Scaffold(
      appBar: SettingsAppBar(title: t('email_aliases')),
      body: PageBody(
        child: ListView(
          padding: EdgeInsets.only(bottom: bottomInset(context, extra: 40)),
          children: [
            SettingsNote(t('email_aliases_desc'), top: 12),
            SettingsBlock(
              top: 12,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  DropdownButtonFormField<EmailAliasProvider>(
                    key: const Key('aliases.provider'),
                    initialValue: _provider,
                    decoration: InputDecoration(labelText: t('alias_provider')),
                    items: [
                      for (final p in EmailAliasProvider.values)
                        DropdownMenuItem(value: p, child: Text(p.label)),
                    ],
                    onChanged: (v) {
                      if (v != null) setState(() => _provider = v);
                    },
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    key: const Key('aliases.api_key'),
                    controller: _apiKeyCtl,
                    obscureText: _obscure,
                    onChanged: (_) => setState(() {}),
                    decoration: InputDecoration(
                      labelText: t('api_key'),
                      suffixIcon: IconButton(
                        icon: Icon(
                          _obscure
                              ? Symbols.visibility_rounded
                              : Symbols.visibility_off_rounded,
                        ),
                        onPressed: () => setState(() => _obscure = !_obscure),
                      ),
                    ),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    key: const Key('aliases.base_url'),
                    controller: _baseUrlCtl,
                    decoration: InputDecoration(
                      labelText: t('alias_custom_url'),
                      hintText: _provider.defaultBaseUrl,
                    ),
                  ),
                  if (_provider == EmailAliasProvider.addyIo) ...[
                    const SizedBox(height: 12),
                    TextField(
                      key: const Key('aliases.domain'),
                      controller: _domainCtl,
                      decoration: InputDecoration(
                        labelText: t('url_match_domain'),
                        hintText: 'anonaddy.me',
                      ),
                    ),
                  ],
                ],
              ),
            ),
            SettingsBlock(
              top: 12,
              child: Wrap(
                spacing: 12,
                runSpacing: 8,
                children: [
                  FilledButton(
                    key: const Key('aliases.save'),
                    onPressed: _saving ? null : _save,
                    child: Text(t('save')),
                  ),
                  OutlinedButton.icon(
                    key: const Key('aliases.generate'),
                    onPressed: (_testing || _apiKeyCtl.text.trim().isEmpty)
                        ? null
                        : _generateNow,
                    icon: const Icon(Symbols.alternate_email_rounded),
                    label: Text(t('generate_masked_email')),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
