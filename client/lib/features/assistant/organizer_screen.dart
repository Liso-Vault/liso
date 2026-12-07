// SPDX-License-Identifier: AGPL-3.0-only
import 'dart:convert';

import 'package:liso_crypto/liso_crypto.dart' show sha256;
import 'package:flutter/foundation.dart' show Uint8List;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;
import 'package:material_ui/material_ui.dart';

import '../../core/prefs.dart';
import '../../l10n/l10n.dart';
import '../../state/providers.dart';
import '../../state/vault_repository.dart';
import '../../ui/adaptive_sheet.dart';
import '../cloud/cloud_plan.dart';
import '../health/health_screen.dart';
import '../vault/vault_plan.dart';
import 'ai_provider.dart';
import 'metadata_sanitizer.dart';
import 'organizer_plan.dart';

final organizerEnabledProvider = Provider<bool>(
  (ref) => ref.watch(prefsProvider).organizerEnabled,
);

class OrganizerScreen extends ConsumerStatefulWidget {
  const OrganizerScreen({super.key});

  @override
  ConsumerState<OrganizerScreen> createState() => _OrganizerScreenState();
}

class _OrganizerScreenState extends ConsumerState<OrganizerScreen> {
  final _endpoint = TextEditingController(text: 'http://127.0.0.1:11434/v1');
  final _model = TextEditingController();
  final _key = TextEditingController();
  final _prompt = TextEditingController();
  final _client = http.Client();
  OrganizerProvider _provider = OrganizerProvider.compatible;
  String? _vaultId;
  String? _error;
  String? _answer;
  VaultPlan? _plan;
  bool _busy = false;
  bool _includeUsernames = false;
  bool _rememberKey = false;
  int _page = 0;

  @override
  void dispose() {
    _client.close();
    for (final controller in [_endpoint, _model, _key, _prompt]) {
      controller.dispose();
    }
    super.dispose();
  }

  String _keyName(VaultRepository repo, Uri uri) =>
      'liso.organizer.${repo.liso.accountId}.${base64UrlEncode(sha256(Uint8List.fromList(utf8.encode('$_provider:$uri'))))}';

  Future<void> _forgetKey(VaultRepository repo) async {
    try {
      final uri = organizerEndpoint(_endpoint.text, _provider);
      await repo.liso.config.keyStore.delete(_keyName(repo, uri));
      if (mounted) {
        setState(() {
          _key.clear();
          _rememberKey = false;
          _error = null;
        });
      }
    } on Object {
      if (mounted) setState(() => _error = 'organizer_error');
    }
  }

  Future<void> _reviewAndSend(VaultRepository repo, String vault) async {
    if (_busy || !repo.ready || !ref.read(organizerEnabledProvider)) return;
    final provider = _provider;
    final endpoint = _endpoint.text;
    final enteredKey = _key.text.trim();
    final rememberKey = _rememberKey;
    final model = _model.text.trim();
    final prompt = _prompt.text.trim();
    if (model.isEmpty ||
        model.length > 160 ||
        prompt.isEmpty ||
        prompt.length > 1000) {
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
      _answer = null;
      _plan = null;
    });
    try {
      final uri = organizerEndpoint(endpoint, provider);
      final selection = OrganizerSelection.capture(
        repo,
        vaultId: vault,
        includeUsernames: _includeUsernames,
        health: ref.read(premiumProvider)
            ? ref.read(healthReportProvider)
            : null,
        page: _page,
      );
      if (unsafeText(prompt.replaceAll('\n', ' '), selection.secrets) ||
          unsafeText(model, selection.secrets)) {
        setState(() => _error = 'support_chat_secret');
        return;
      }
      final request = OrganizerRequest(
        endpoint: uri,
        provider: provider,
        model: model,
        prompt: prompt,
        items: selection.metadata,
      );
      final confirmed = await showResponsiveDialog<bool>(
        context,
        builder: (context, isSheet) => AdaptiveDialogSurface(
          isSheet: isSheet,
          dialogWidth: 580,
          title: Text(t('organizer_payload')),
          content: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(uri.toString()),
                if (!isLoopback(uri) &&
                    ref.read(serverModeProvider) == ServerMode.localOnly)
                  Text(t('organizer_local_only')),
                const SizedBox(height: 12),
                SelectableText(request.body),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: Text(t('cancel')),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: Text(t('support_send')),
            ),
          ],
        ),
      );
      if (confirmed != true ||
          !mounted ||
          !repo.ready ||
          !identical(ref.read(vaultRepositoryProvider)?.liso, repo.liso) ||
          !ref.read(organizerEnabledProvider) ||
          !repo.vaults().any((v) => v.$1.vaultId == vault) ||
          selection.records.values.any(
            (entry) =>
                !identical(repo.find(vault, entry.item.id)?.item, entry.item),
          )) {
        return;
      }
      final keyName = _keyName(repo, uri);
      final store = repo.liso.config.keyStore;
      final stored = enteredKey.isEmpty ? await store.read(keyName) : null;
      final key = enteredKey.isNotEmpty
          ? enteredKey
          : utf8.decode(stored ?? const []);
      if (!mounted ||
          !repo.ready ||
          !identical(ref.read(vaultRepositoryProvider)?.liso, repo.liso)) {
        return;
      }
      if (key.isNotEmpty && uri.scheme != 'https') {
        throw const FormatException('HTTPS required for API keys');
      }
      final raw = await request
          .complete(_client, key)
          .timeout(const Duration(seconds: 60));
      if (!mounted ||
          !repo.ready ||
          !identical(ref.read(vaultRepositoryProvider)?.liso, repo.liso)) {
        return;
      }
      final plan = organizerPlan(repo, selection, raw['operations']! as List);
      final reply = raw['answer'] as String?;
      if (rememberKey && enteredKey.isNotEmpty) {
        await store.write(keyName, Uint8List.fromList(utf8.encode(enteredKey)));
      }
      if (mounted && repo.ready) {
        setState(() {
          _plan = plan;
          _answer =
              reply == null ||
                  unsafeText(reply.replaceAll('\n', ' '), selection.secrets)
              ? null
              : reply;
        });
      }
    } on Object {
      if (mounted) setState(() => _error = 'organizer_error');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final enabled = ref.watch(organizerEnabledProvider);
    final repo = ref.watch(vaultRepositoryProvider);
    ref.watch(vaultRevisionProvider);
    if (repo == null || !repo.ready) return const Scaffold();
    final vaults = repo
        .vaults()
        .where((v) => repo.canWrite(v.$1.vaultId))
        .toList();
    final vault = vaults.any((v) => v.$1.vaultId == _vaultId)
        ? _vaultId
        : vaults.firstOrNull?.$1.vaultId;
    final count = vault == null
        ? 0
        : repo
              .items(ItemFilter(vaultId: vault))
              .where((v) => !v.item.protected)
              .length;
    final pageCount = (count + 49) ~/ 50;
    if (_page >= pageCount) _page = 0;
    return Scaffold(
      appBar: AppBar(title: Text(t('vault_organizer'))),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            SwitchListTile(
              title: Text(t('vault_organizer')),
              subtitle: Text(t('organizer_privacy')),
              value: enabled,
              onChanged: _busy
                  ? null
                  : (value) {
                      ref.read(prefsProvider).organizerEnabled = value;
                      ref.invalidate(organizerEnabledProvider);
                      if (!value) {
                        setState(() {
                          _key.clear();
                          _prompt.clear();
                          _answer = null;
                          _plan = null;
                        });
                      }
                    },
            ),
            if (enabled) ...[
              DropdownButton<OrganizerProvider>(
                value: _provider,
                items: [
                  for (final provider in OrganizerProvider.values)
                    DropdownMenuItem(
                      value: provider,
                      child: Text(provider.protocol),
                    ),
                ],
                onChanged: _busy
                    ? null
                    : (value) {
                        if (value == null || value == _provider) return;
                        setState(() {
                          _provider = value;
                          _endpoint.text = value == OrganizerProvider.anthropic
                              ? 'https://api.anthropic.com/v1'
                              : 'http://127.0.0.1:11434/v1';
                          _model.clear();
                          _key.clear();
                          _rememberKey = false;
                        });
                      },
              ),
              TextField(
                controller: _endpoint,
                enabled: !_busy,
                keyboardType: TextInputType.url,
                decoration: InputDecoration(labelText: t('organizer_endpoint')),
              ),
              TextField(
                controller: _model,
                enabled: !_busy,
                onChanged: (_) => setState(() {}),
                decoration: InputDecoration(labelText: t('organizer_model')),
              ),
              TextField(
                controller: _key,
                enabled: !_busy,
                obscureText: true,
                enableSuggestions: false,
                autocorrect: false,
                decoration: InputDecoration(labelText: t('api_key')),
              ),
              CheckboxListTile(
                title: Text(t('organizer_remember_key')),
                value: _rememberKey,
                onChanged: _busy
                    ? null
                    : (v) => setState(() => _rememberKey = v ?? false),
              ),
              TextButton(
                onPressed: _busy ? null : () => _forgetKey(repo),
                child: Text(t('organizer_forget_key')),
              ),
              DropdownButton<String>(
                value: vault,
                items: [
                  for (final (record, name) in vaults)
                    DropdownMenuItem(value: record.vaultId, child: Text(name)),
                ],
                onChanged: _busy
                    ? null
                    : (value) => setState(() {
                        _vaultId = value;
                        _page = 0;
                      }),
              ),
              if (pageCount > 1)
                DropdownButton<int>(
                  value: _page,
                  items: [
                    for (var i = 0; i < pageCount; i++)
                      DropdownMenuItem(
                        value: i,
                        child: Text(
                          '${i * 50 + 1}–${(i * 50 + 50).clamp(0, count)} / $count',
                        ),
                      ),
                  ],
                  onChanged: _busy
                      ? null
                      : (value) => setState(() => _page = value ?? 0),
                ),
              CheckboxListTile(
                title: Text(t('organizer_usernames')),
                value: _includeUsernames,
                onChanged: _busy
                    ? null
                    : (value) =>
                          setState(() => _includeUsernames = value ?? false),
              ),
              Wrap(
                spacing: 8,
                children: [
                  for (final preset in [
                    'organizer_preset_folders',
                    'organizer_preset_tags',
                    'organizer_preset_titles',
                    'organizer_preset_health',
                  ])
                    if (preset != 'organizer_preset_health' ||
                        ref.watch(premiumProvider))
                      ActionChip(
                        label: Text(t(preset)),
                        onPressed: _busy
                            ? null
                            : () => setState(() => _prompt.text = t(preset)),
                      ),
                ],
              ),
              TextField(
                controller: _prompt,
                enabled: !_busy,
                maxLength: 1000,
                maxLines: 3,
                onChanged: (_) => setState(() {}),
                decoration: InputDecoration(labelText: t('vault_organizer')),
              ),
              FilledButton(
                onPressed:
                    _busy ||
                        vault == null ||
                        count == 0 ||
                        _model.text.trim().isEmpty ||
                        _prompt.text.trim().isEmpty
                    ? null
                    : () => _reviewAndSend(repo, vault),
                child: Text(t('organizer_payload')),
              ),
              if (_busy) const LinearProgressIndicator(),
              if (_error case final error?) Text(t(error)),
              if (_answer case final answer?) SelectableText(answer),
              if (_plan case final plan? when plan.proposals.isNotEmpty)
                OutlinedButton(
                  onPressed: () => reviewVaultPlan(context, plan),
                  child: Text(
                    '${t('vault_review')} (${plan.proposals.length})',
                  ),
                ),
              if (_plan?.proposals.isEmpty == true && _answer == null)
                Text(t('organizer_no_changes')),
            ],
          ],
        ),
      ),
    );
  }
}
