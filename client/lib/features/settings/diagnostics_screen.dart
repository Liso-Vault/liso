// SPDX-License-Identifier: AGPL-3.0-only
import 'dart:convert';
import 'dart:io' show Platform;
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:liso_sdk/liso_sdk.dart';
import 'package:material_ui/material_ui.dart';
import 'package:material_symbols_icons/symbols.dart';

import '../../core/file_io.dart';
import '../../l10n/l10n.dart';
import '../../state/providers.dart';
import '../../ui/snack.dart';
import '../../ui/widgets.dart';

/// Builds a strictly redacted JSON diagnostic report for zero-telemetry support (PLAN §2 D2).
/// Never includes secrets, item titles, URLs, account IDs, Liso IDs or custom server hostnames.
Future<Map<String, Object?>> buildRedactedDiagnostics({
  required Liso liso,
  required String serverMode,
  required String socketState,
  required List<(String, String)> packs,
  String appVersion = '2.1.0 (74)',
}) async {
  var itemCount = 0;
  var fileCount = 0;
  var folderCount = 0;
  var conflictCount = 0;
  final visibleVaults = [
    for (final v in liso.engine.vaults)
      if (!liso.travelMode.isEnabled || liso.travelMode.isVaultSafe(v.vaultId)) v,
  ];
  for (final v in visibleVaults) {
    final items = liso.items.list(vaultId: v.vaultId);
    itemCount += items.length;
    conflictCount += items.where((vi) => vi.item.conflicts?.isNotEmpty ?? false).length;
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

/// `/settings/diagnostics`: preview, copy or save a strictly redacted status bundle for support.
class DiagnosticsScreen extends ConsumerStatefulWidget {
  const DiagnosticsScreen({super.key});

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
      appBar: AppBar(
        title: Text(t('diagnostics')),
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
          padding: const EdgeInsets.all(16),
          children: [
            Text(
              t('diagnostics_desc'),
              style: theme.textTheme.bodyMedium?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 16),
            if (_loading)
              const Padding(
                padding: EdgeInsets.all(32),
                child: Center(child: CircularProgressIndicator()),
              )
            else if (_json != null) ...[
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  FilledButton.icon(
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
              const SizedBox(height: 16),
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(16),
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
