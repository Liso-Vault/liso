// SPDX-License-Identifier: AGPL-3.0-only
import 'dart:convert';
import 'dart:io' show Platform;
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:liso_sdk/liso_sdk.dart';
import 'package:material_ui/material_ui.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../app/config.dart' show appVersionLabel;
import '../../core/file_io.dart';
import '../../l10n/l10n.dart';
import '../../state/providers.dart';
import '../../ui/snack.dart';
import '../../ui/widgets.dart';
import 'settings_tiles.dart';
import '../../ui/insets.dart';

/// Official Liso support email (README.md, SUPPORT.md).
const String supportEmail = 'hello@lisovault.com';

/// Official Liso help website.
final Uri supportWebsiteUrl = Uri.parse('https://lisovault.com/support');

/// Builds a `mailto:` URI for emailing support, optionally with a strictly redacted diagnostics
/// JSON payload. Uses RFC 6068 percent-encoding (`%20`, not `+`) so mail clients on every OS
/// display spaces cleanly.
Uri buildSupportEmailUri({
  String? diagnosticsJson,
  String appVersion = appVersionLabel,
  String? bodyPrompt,
}) {
  final subject = 'Liso Support ($appVersion)';
  final buffer = StringBuffer();
  if (bodyPrompt != null && bodyPrompt.isNotEmpty) {
    buffer.writeln(bodyPrompt);
    buffer.writeln();
  }
  if (diagnosticsJson != null && diagnosticsJson.isNotEmpty) {
    buffer.writeln('--- Redacted Diagnostics ---');
    buffer.write(diagnosticsJson);
  }
  final params = <String, String>{
    'subject': subject,
    if (buffer.isNotEmpty) 'body': buffer.toString(),
  };
  final query = params.entries
      .map(
        (e) => '${Uri.encodeComponent(e.key)}=${Uri.encodeComponent(e.value)}',
      )
      .join('&');
  return Uri(scheme: 'mailto', path: supportEmail, query: query);
}

/// Builds a strictly redacted JSON diagnostic report for zero-telemetry support (PLAN §2 D2).
/// Never includes secrets, item titles, URLs, account IDs, Liso IDs or custom server hostnames.
Future<Map<String, Object?>> buildRedactedDiagnostics({
  required Liso liso,
  required String serverMode,
  required String socketState,
  required List<(String, String)> packs,
  String appVersion = appVersionLabel,
}) async {
  var itemCount = 0;
  var fileCount = 0;
  var folderCount = 0;
  var conflictCount = 0;
  final visibleVaults = [
    for (final v in liso.engine.vaults)
      if (!liso.travelMode.isEnabled || liso.travelMode.isVaultSafe(v.vaultId))
        v,
  ];
  for (final v in visibleVaults) {
    final items = liso.items.list(vaultId: v.vaultId);
    itemCount += items.length;
    conflictCount += items
        .where((vi) => vi.item.conflicts?.isNotEmpty ?? false)
        .length;
    fileCount += liso.files.list(v.vaultId).length;
    folderCount += liso.folders.list(v.vaultId).length;
  }

  int? clockSkewSeconds;
  String? serverVersion;
  if (!liso.isLocalOnly && liso.api != null) {
    try {
      final before = DateTime.now().millisecondsSinceEpoch;
      final meta = await liso.serverMeta();
      final after = DateTime.now().millisecondsSinceEpoch;
      final localMid = (before + after) ~/ 2;
      clockSkewSeconds = ((localMid - meta.time) / 1000).round();
      serverVersion = meta.serverVersion;
    } on Object {
      // Offline or unreachable; leave null.
    }
  }

  return {
    'format': 'liso.diagnostics.v1',
    'generated_at': DateTime.now().toUtc().toIso8601String(),
    'app_version': appVersion,
    'platform': kIsWeb ? 'web' : Platform.operatingSystem,
    'server_mode': serverMode,
    'server_version': ?serverVersion,
    'socket': socketState,
    'clock_skew_seconds': ?clockSkewSeconds,
    'counts': {
      'vaults': visibleVaults.length,
      'items': itemCount,
      'folders': folderCount,
      'files': fileCount,
      'conflicts': conflictCount,
    },
    'quick_unlock': {
      'biometric': liso.biometricEnabled,
      'pin': liso.pinEnabled,
      'passkeys': liso.passkeys.length,
    },
    'packs': [
      for (final (id, version) in packs) {'id': id, 'version': version},
    ],
  };
}

/// `/settings/diagnostics`: preview, email, copy or save a strictly redacted status bundle for
/// support.
class DiagnosticsScreen extends ConsumerStatefulWidget {
  const DiagnosticsScreen({super.key, this.onLaunchUrl});

  /// Optional override for launching external URLs (used in tests).
  final Future<bool> Function(Uri uri)? onLaunchUrl;

  @override
  ConsumerState<DiagnosticsScreen> createState() => _DiagnosticsScreenState();
}

class _DiagnosticsScreenState extends ConsumerState<DiagnosticsScreen> {
  String? _json;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    final liso = ref.read(lisoOrNullProvider);
    if (liso == null || !liso.isUnlocked) {
      if (mounted) setState(() => _loading = false);
      return;
    }
    final prefs = ref.read(prefsProvider);
    final sync = ref.read(syncStatusProvider);
    final packs = [
      for (final p in ref.read(packsProvider).packs) (p.id, p.version),
    ];
    final map = await buildRedactedDiagnostics(
      liso: liso,
      serverMode: prefs.serverMode.name,
      socketState: sync.socket.name,
      packs: packs,
    );
    if (!mounted) return;
    setState(() {
      _json = const JsonEncoder.withIndent('  ').convert(map);
      _loading = false;
    });
  }

  Future<void> _emailSupport() async {
    final text = _json;
    if (text == null) return;
    final uri = buildSupportEmailUri(
      diagnosticsJson: text,
      bodyPrompt: t('support_email_prompt'),
    );
    var opened = false;
    try {
      final launcher = widget.onLaunchUrl;
      opened = launcher != null
          ? await launcher(uri)
          : await launchUrl(uri, mode: LaunchMode.externalApplication);
    } on Object {
      opened = false;
    }
    if (!opened && mounted) {
      await ref.read(clipboardProvider).copy(text, sensitive: false);
      if (mounted) {
        showSnack(
          context,
          t('support_email_fallback', args: {'email': supportEmail}),
        );
      }
    }
  }

  Future<void> _save() async {
    final text = _json;
    if (text == null) return;
    final bytes = Uint8List.fromList(utf8.encode(text));
    final stamp = DateTime.now().toIso8601String().substring(0, 10);
    if (await saveBytes(
          'liso-diagnostics-$stamp.json',
          bytes,
          mime: 'application/json',
        ) &&
        mounted) {
      showSnack(context, t('save_successful'), kind: SnackKind.success);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: SettingsAppBar(
        title: t('diagnostics'),
        actions: [
          IconButton(
            tooltip: t('retry'),
            icon: const Icon(Symbols.refresh_rounded),
            onPressed: _load,
          ),
        ],
      ),
      body: PageBody(
        child: ListView(
          padding: EdgeInsets.only(bottom: bottomInset(context, extra: 40)),
          children: [
            SettingsNote(t('diagnostics_desc'), top: 12),
            if (_loading)
              const Padding(
                padding: EdgeInsets.all(32),
                child: Center(child: CircularProgressIndicator()),
              )
            else if (_json != null) ...[
              SettingsBlock(
                top: 12,
                child: Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    FilledButton.icon(
                      key: const Key('diagnostics.email'),
                      onPressed: _emailSupport,
                      icon: const Icon(Symbols.mail_rounded),
                      label: Text(t('email_support')),
                    ),
                    OutlinedButton.icon(
                      key: const Key('diagnostics.copy'),
                      onPressed: () =>
                          copyValue(context, ref, _json!, sensitive: false),
                      icon: const Icon(Symbols.content_copy_rounded),
                      label: Text(t('copy_diagnostics')),
                    ),
                    OutlinedButton.icon(
                      key: const Key('diagnostics.save'),
                      onPressed: _save,
                      icon: const Icon(Symbols.download_rounded),
                      label: Text(t('save_diagnostics')),
                    ),
                  ],
                ),
              ),
              SettingsBlock(
                top: 12,
                child: Container(
                  padding: const EdgeInsets.all(16),
                  decoration: BoxDecoration(
                    color: theme.colorScheme.surfaceContainerHighest.withValues(
                      alpha: 0.5,
                    ),
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(
                      color: theme.colorScheme.outlineVariant.withValues(
                        alpha: 0.5,
                      ),
                    ),
                  ),
                  child: SelectableText(
                    _json!,
                    key: const Key('diagnostics.preview'),
                    style: const TextStyle(
                      fontFamily: 'monospace',
                      fontSize: 12,
                    ),
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
