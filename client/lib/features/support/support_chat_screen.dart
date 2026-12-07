// SPDX-License-Identifier: AGPL-3.0-only
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;
import 'package:material_ui/material_ui.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../app/config.dart';
import '../../core/prefs.dart';
import '../../l10n/l10n.dart';
import '../../state/providers.dart';
import '../../ui/adaptive_sheet.dart';
import '../files/preview/markdown_view.dart';
import '../settings/diagnostics_screen.dart' show buildRedactedDiagnostics;
import 'secret_guard.dart';
import 'support.dart';
import 'support_chat_client.dart';

final supportHttpClientProvider = Provider<http.Client Function()>(
  (_) => http.Client.new,
);

Future<void> showSupportChat(
  BuildContext context, {
  required SupportContext supportContext,
  VoidCallback? onDiagnostics,
}) => Navigator.of(context, rootNavigator: true).push<void>(
  MaterialPageRoute(
    builder: (_) => SupportChatScreen(
      supportContext: supportContext,
      onDiagnostics: onDiagnostics,
    ),
  ),
);

class SupportChatScreen extends ConsumerStatefulWidget {
  const SupportChatScreen({
    super.key,
    required this.supportContext,
    this.onDiagnostics,
  });

  final SupportContext supportContext;
  final VoidCallback? onDiagnostics;

  @override
  ConsumerState<SupportChatScreen> createState() => _SupportChatScreenState();
}

class _SupportChatScreenState extends ConsumerState<SupportChatScreen> {
  final _question = TextEditingController();
  final _scroll = ScrollController();
  late final http.Client _client;
  final _turns = <(String, SupportReply)>[];
  String? _pending;
  String? _error;
  bool _includeQuestion = false;
  bool _attachDiagnostics = false;
  bool _preparingEmail = false;

  @override
  void initState() {
    super.initState();
    _client = ref.read(supportHttpClientProvider)();
  }

  @override
  void dispose() {
    _client.close();
    _question.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _scrollToEnd() => WidgetsBinding.instance.addPostFrameCallback((_) {
    if (mounted && _scroll.hasClients) {
      _scroll.jumpTo(_scroll.position.maxScrollExtent);
    }
  });

  Future<void> _send() async {
    final question = _question.text.trim();
    if (_pending != null || question.isEmpty || question.length > 1000) return;
    final known = knownVaultSecrets(ref.read(lisoOrNullProvider)).toSet();
    if (containsSecret(question, known: known)) {
      setState(() => _error = 'support_chat_secret');
      return;
    }
    final prefs = ref.read(prefsProvider);
    final sc = widget.supportContext;
    final mode = sc.showServer ? prefs.serverMode : null;
    final platform = kIsWeb
        ? 'Web'
        : switch (defaultTargetPlatform) {
            TargetPlatform.iOS => 'iOS',
            TargetPlatform.android => 'Android',
            TargetPlatform.macOS => 'macOS',
            TargetPlatform.linux => 'Linux',
            TargetPlatform.windows => 'Windows',
            TargetPlatform.fuchsia => '',
          };
    final contextData = {
      'source': 'app',
      'screen': sc.screen.startsWith('Create vault:')
          ? 'Create vault'
          : sc.screen,
      'topic': sc.topic,
      'appVersion': appBuildNumber.isEmpty
          ? appBuildName
          : '$appBuildName+$appBuildNumber',
      'language': Localizations.localeOf(context).toLanguageTag(),
      if (mode != null)
        'serverMode': switch (mode) {
          ServerMode.cloud => 'cloud',
          ServerMode.selfHosted => 'self_hosted',
          ServerMode.localOnly => 'local_only',
        },
      if (platform.isNotEmpty) 'platform': platform,
    };
    setState(() {
      _pending = question;
      _error = null;
    });
    _scrollToEnd();
    try {
      final reply = await fetchSupportReply(_client, [
        for (final (previous, answer) in _turns.skip(
          _turns.length > 3 ? _turns.length - 3 : 0,
        ))
          if (!containsSecret(previous, known: known) &&
              !containsSecret(answer.text, known: known)) ...[
            {'role': 'user', 'content': previous},
            {'role': 'assistant', 'content': answer.text},
          ],
        {'role': 'user', 'content': question},
      ], contextData).timeout(const Duration(seconds: 30));
      if (!mounted) return;
      _question.clear();
      setState(() => _turns.add((question, reply)));
    } on SupportChatException catch (e) {
      if (mounted) {
        setState(
          () => _error = e.code == 'secret_blocked'
              ? 'support_chat_secret'
              : 'support_chat_error',
        );
      }
    } on Object {
      if (mounted) setState(() => _error = 'support_chat_error');
    } finally {
      if (mounted) {
        setState(() => _pending = null);
        _scrollToEnd();
      }
    }
  }

  Future<void> _email() async {
    if (_preparingEmail) return;
    setState(() => _preparingEmail = true);
    try {
      final liso = ref.read(lisoOrNullProvider);
      final question = _turns.lastOrNull?.$1 ?? _question.text.trim();
      final include =
          _includeQuestion &&
          !containsSecret(question, known: knownVaultSecrets(liso));
      String? diagnostics;
      if (_attachDiagnostics && liso != null && liso.isUnlocked) {
        final data = await buildRedactedDiagnostics(
          liso: liso,
          serverMode: ref.read(serverModeProvider).name,
          socketState: ref.read(syncStatusProvider).socket.name,
          packs: [
            for (final p in ref.read(packsProvider).packs) (p.id, p.version),
          ],
        ).timeout(const Duration(seconds: 10));
        if (!mounted || !liso.isUnlocked) return;
        diagnostics = const JsonEncoder.withIndent('  ').convert(data);
        final approved = await showResponsiveDialog<bool>(
          context,
          builder: (context, isSheet) => AdaptiveDialogSurface(
            isSheet: isSheet,
            title: Text(t('diagnostics')),
            content: SingleChildScrollView(child: SelectableText(diagnostics!)),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: Text(t('cancel')),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(context, true),
                child: Text(t('email_support')),
              ),
            ],
          ),
        );
        if (approved != true || !mounted || !liso.isUnlocked) return;
      }
      await emailSupport(
        context,
        ref,
        supportContext: widget.supportContext,
        questionSummary: include ? question : null,
        diagnosticsJson: diagnostics,
      );
    } on SupportChatException catch (e) {
      if (mounted) {
        setState(
          () => _error = e.code == 'secret_blocked'
              ? 'support_chat_secret'
              : 'support_chat_error',
        );
      }
    } on Object {
      if (mounted) setState(() => _error = 'support_chat_error');
    } finally {
      if (mounted) setState(() => _preparingEmail = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final showEscalation = _turns.isNotEmpty || _error != null;
    final unlocked = ref.watch(lisoOrNullProvider)?.isUnlocked ?? false;
    ref.watch(lisoStateProvider);
    return Scaffold(
      appBar: AppBar(
        title: Text(t('ask_liso_help')),
        actions: [
          IconButton(
            tooltip: t('email_support'),
            icon: const Icon(Symbols.mail_rounded),
            onPressed: _preparingEmail ? null : _email,
          ),
          if (widget.onDiagnostics != null)
            IconButton(
              tooltip: t('diagnostics'),
              icon: const Icon(Symbols.troubleshoot_rounded),
              onPressed: () {
                Navigator.of(context).pop();
                widget.onDiagnostics!();
              },
            ),
        ],
      ),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 680),
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (_turns.isEmpty)
                    Text(
                      t(
                        'support_chat_privacy',
                        args: {
                          'host': Uri.tryParse(supportChatUrl)?.host ?? '',
                        },
                      ),
                    ),
                  Expanded(
                    child: ListView(
                      controller: _scroll,
                      children: [
                        if (_turns.isEmpty && _pending == null)
                          Wrap(
                            spacing: 8,
                            children: [
                              for (final key in [
                                'sync',
                                'restore_vault',
                                'import_items',
                              ])
                                ActionChip(
                                  label: Text(t(key)),
                                  onPressed: () => _question.text = t(key),
                                ),
                            ],
                          ),
                        for (final (question, answer) in _turns) ...[
                          ListTile(title: Text(question)),
                          MarkdownBody(text: answer.text, externalLinks: false),
                          for (final (title, link) in answer.sources)
                            TextButton(
                              onPressed: () => launchUrl(
                                link,
                                mode: LaunchMode.externalApplication,
                              ),
                              child: Text(title),
                            ),
                          const Divider(),
                        ],
                        if (_pending case final pending?) ...[
                          ListTile(title: Text(pending)),
                          const LinearProgressIndicator(),
                        ],
                        if (_error case final error?) Text(t(error)),
                        if (showEscalation) ...[
                          CheckboxListTile(
                            title: Text(t('support_include_question')),
                            value: _includeQuestion,
                            onChanged: (v) =>
                                setState(() => _includeQuestion = v ?? false),
                          ),
                          if (unlocked)
                            CheckboxListTile(
                              title: Text(t('support_send_diagnostics_desc')),
                              value: _attachDiagnostics,
                              onChanged: (v) => setState(
                                () => _attachDiagnostics = v ?? false,
                              ),
                            ),
                          TextButton(
                            onPressed: _preparingEmail ? null : _email,
                            child: Text(t('email_support')),
                          ),
                        ],
                      ],
                    ),
                  ),
                  TextField(
                    key: const Key('support.question'),
                    controller: _question,
                    enabled: _pending == null,
                    maxLength: 1000,
                    onSubmitted: (_) => _send(),
                    decoration: InputDecoration(
                      labelText: t('ask_liso_help'),
                      suffixIcon: IconButton(
                        tooltip: t('support_send'),
                        onPressed: _pending == null ? _send : null,
                        icon: const Icon(Symbols.send_rounded),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
