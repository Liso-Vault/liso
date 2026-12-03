// SPDX-License-Identifier: AGPL-3.0-only
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:material_symbols_icons/symbols.dart';

import '../../core/file_io.dart';
import '../../l10n/l10n.dart';
import '../../state/providers.dart';
import '../../ui/dialogs.dart';
import '../../ui/snack.dart';
import '../../ui/widgets.dart';

/// `.liso` encrypted backup, plaintext JSON and CSV (after a warning and re-authentication).
class ExportScreen extends ConsumerWidget {
  const ExportScreen({super.key});

  String _stamp() => DateTime.now().toIso8601String().substring(0, 10);

  Future<void> _encrypted(BuildContext context, WidgetRef ref) async {
    final liso = ref.read(lisoProvider).requireValue;
    final pass = await textInputDialog(
      context,
      title: t('backup_passphrase'),
      obscure: true,
      confirmLabel: t('export'),
    );
    if (pass == null || pass.length < 8) {
      if (pass != null && context.mounted) {
        showSnack(
          context,
          t('password_too_short', args: {'min': '8'}),
          kind: SnackKind.error,
        );
      }
      return;
    }
    final travelVaultIds = liso.travelMode.isEnabled
        ? liso.travelMode.visibleVaultIds()
        : null;
    final bytes = await liso.exports.exportEncryptedAsync(
      pass,
      vaultIds: travelVaultIds,
    );
    if (await saveBytes('liso-backup-${_stamp()}.liso', bytes) &&
        context.mounted) {
      showSnack(context, t('export_successful'), kind: SnackKind.success);
    }
  }

  Future<void> _plain(
    BuildContext context,
    WidgetRef ref, {
    required bool csv,
  }) async {
    final ok = await confirmDialog(
      context,
      title: t('unencrypted_export'),
      message: t('unencrypted_export_warning'),
      confirmLabel: t('export'),
      destructive: true,
    );
    if (!ok || !context.mounted) return;
    if (!await reauthenticate(
      context,
      ref,
      reason: t('authenticate_to_export'),
    )) {
      return;
    }
    final liso = ref.read(lisoProvider).requireValue;
    final travelVaultIds = liso.travelMode.isEnabled
        ? liso.travelMode.visibleVaultIds()
        : null;
    final text = csv
        ? liso.exports.exportCsv(
            acknowledgePlaintext: true,
            vaultIds: travelVaultIds,
          )
        : liso.exports.exportPlainJson(
            acknowledgePlaintext: true,
            vaultIds: travelVaultIds,
          );
    final bytes = Uint8List.fromList(utf8.encode(text));
    if (await saveBytes(
          'liso-export-${_stamp()}.${csv ? 'csv' : 'json'}',
          bytes,
          mime: csv ? 'text/csv' : 'application/json',
        ) &&
        context.mounted) {
      showSnack(context, t('export_successful'), kind: SnackKind.success);
    }
  }

  Future<void> _cxf(BuildContext context, WidgetRef ref) async {
    final ok = await confirmDialog(
      context,
      title: t('unencrypted_export'),
      message: t('unencrypted_export_warning'),
      confirmLabel: t('export'),
      destructive: true,
    );
    if (!ok || !context.mounted) return;
    if (!await reauthenticate(
      context,
      ref,
      reason: t('authenticate_to_export'),
    )) {
      return;
    }
    final liso = ref.read(lisoProvider).requireValue;
    final visibleIds = liso.travelMode.visibleVaultIds().toSet();
    final text = const JsonEncoder.withIndent(
      '  ',
    ).convert(liso.exchange.exportCxf(vaultIds: visibleIds));
    final bytes = Uint8List.fromList(utf8.encode(text));
    if (await saveBytes(
          'liso-cxf-${_stamp()}.json',
          bytes,
          mime: 'application/json',
        ) &&
        context.mounted) {
      showSnack(context, t('export_successful'), kind: SnackKind.success);
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    Future<void> guard(Future<void> Function() f) async {
      try {
        await f();
      } on Object catch (e) {
        if (context.mounted) showError(context, e);
      }
    }

    return Scaffold(
      appBar: AppBar(title: Text(t('export_vault'))),
      body: PageBody(
        child: ListView(
          children: [
            ListTile(
              leading: const Icon(Symbols.enhanced_encryption_rounded),
              title: Text(t('encrypted_backup')),
              subtitle: Text(t('encrypted_backup_desc')),
              onTap: () => guard(() => _encrypted(context, ref)),
            ),
            SectionTitle(t('unencrypted')),
            ListTile(
              leading: const Icon(Symbols.data_object_rounded),
              title: Text(t('export_json')),
              onTap: () => guard(() => _plain(context, ref, csv: false)),
            ),
            ListTile(
              leading: const Icon(Symbols.table_chart_rounded),
              title: Text(t('export_csv')),
              onTap: () => guard(() => _plain(context, ref, csv: true)),
            ),
            ListTile(
              key: const Key('export.cxf'),
              leading: const Icon(Symbols.swap_horiz_rounded),
              title: Text(t('export_cxf')),
              subtitle: Text(t('export_cxf_desc')),
              onTap: () => guard(() => _cxf(context, ref)),
            ),
          ],
        ),
      ),
    );
  }
}
