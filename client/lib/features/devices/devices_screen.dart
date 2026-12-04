// SPDX-License-Identifier: AGPL-3.0-only
import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:liso_contracts/liso_contracts.dart';
import 'package:liso_sdk/liso_sdk.dart';
import 'package:material_ui/material_ui.dart';
import 'package:material_symbols_icons/symbols.dart';

import '../../l10n/l10n.dart';
import '../../state/providers.dart';
import '../../ui/dialogs.dart';
import '../../ui/snack.dart';
import '../../ui/widgets.dart';
import '../otp/qr_scan_screen.dart';

final devicesProvider = FutureProvider.autoDispose<List<AccountDevice>>((
  ref,
) async {
  final liso = ref.watch(lisoOrNullProvider);
  if (liso == null || !liso.isUnlocked || liso.isLocalOnly) return const [];
  return liso.devices.list();
});

/// Why a scanned or pasted pairing code was refused. Pairing is v2 only (X-Wing, SPEC §15.7): a
/// code from an older Liso (`"v":1`, or any other version) gets an "update the new device"
/// message instead of the generic one.
String pairingQrErrorText(String text) {
  try {
    final j = jsonDecode(text.trim());
    if (j is Map && j['v'] is int && j['v'] != 2) {
      return t('pairing_qr_outdated');
    }
  } on FormatException {
    // Not JSON at all: not a pairing code.
  }
  return t('invalid_pairing_qr');
}

/// Devices of this account: verified enrollments, revoke, and approving a new device by QR.
class DevicesScreen extends ConsumerWidget {
  const DevicesScreen({super.key});

  Future<void> _revoke(
    BuildContext context,
    WidgetRef ref,
    AccountDevice d,
  ) async {
    final ok = await confirmDialog(
      context,
      title: t('revoke_device'),
      message: d.isThisDevice
          ? t('revoke_this_device_desc')
          : t('revoke_device_desc'),
      destructive: true,
      confirmLabel: t('revoke'),
    );
    if (!ok) return;
    try {
      await ref.read(lisoProvider).requireValue.devices.revoke(d.info.deviceId);
      ref.invalidate(devicesProvider);
    } on Object catch (e) {
      if (context.mounted) showError(context, e);
    }
  }

  Future<void> _approve(BuildContext context, WidgetRef ref) async {
    final text = await scanQrCode(context);
    if (text == null || !context.mounted) return;
    final PairingQr qr;
    try {
      qr = decodePairingQr(text.trim());
    } on Object {
      showSnack(context, pairingQrErrorText(text), kind: SnackKind.error);
      return;
    }
    if (!await reauthenticate(
          context,
          ref,
          reason: t('approve_device_reason'),
          requirePassword: true,
        ) ||
        !context.mounted) {
      return;
    }
    try {
      final s = await ref.read(lisoProvider).requireValue.approvePairing(qr);
      if (!context.mounted) {
        await s.cancel();
        return;
      }
      await showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (_) => ApprovePairingDialog(session: s),
      );
      ref.invalidate(devicesProvider);
    } on Object catch (e) {
      if (context.mounted) showError(context, e);
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final liso = ref.watch(lisoOrNullProvider);
    if (liso == null || !liso.isUnlocked) return const Scaffold();
    if (liso.isLocalOnly) {
      return Scaffold(
        appBar: AppBar(title: Text(t('devices'))),
        body: EmptyState(
          icon: Symbols.devices_rounded,
          title: t('devices'),
          message: t('needs_sync_server'),
        ),
      );
    }
    final devices = ref.watch(devicesProvider);
    return Scaffold(
      appBar: AppBar(title: Text(t('devices'))),
      floatingActionButton: GradientFab(
        onPressed: () => _approve(context, ref),
        icon: const Icon(Symbols.qr_code_scanner_rounded),
        label: Text(t('approve_new_device')),
      ),
      body: devices.when(
        loading: () => const SkeletonList(count: 3),
        error: (e, _) => EmptyState(
          icon: Symbols.cloud_off_rounded,
          title: t('failed_to_load'),
          message: describeError(e),
          action: FilledButton(
            onPressed: () => ref.invalidate(devicesProvider),
            child: Text(t('retry')),
          ),
        ),
        data: (list) => RefreshIndicator(
          onRefresh: () => ref.refresh(devicesProvider.future),
          child: ListView(
            padding: const EdgeInsets.only(bottom: 88),
            children: [
              for (final d in list)
                ListTile(
                  leading: Icon(switch (d.info.platform) {
                    DevicePlatform.ios ||
                    DevicePlatform.android => Symbols.smartphone_rounded,
                    DevicePlatform.web ||
                    DevicePlatform.extensionValue => Symbols.public_rounded,
                    DevicePlatform.cli => Symbols.terminal_rounded,
                    _ => Symbols.computer_rounded,
                  }),
                  title: Text(
                    [
                      d.info.nameValue ?? d.info.platform.wire,
                      if (d.isThisDevice) t('this_device'),
                    ].join(' · '),
                  ),
                  subtitle: Text(
                    d.revoked
                        ? t('revoked')
                        : (d.verified
                              ? t('verified_enrollment')
                              : t('unverified_enrollment')),
                  ),
                  trailing: d.revoked
                      ? null
                      : TextButton(
                          onPressed: () => _revoke(context, ref, d),
                          child: Text(t('revoke')),
                        ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Approver side (PLAN §5.3): warning with the new device's platform and location, then the
/// 6-digit code to type there.
class ApprovePairingDialog extends StatefulWidget {
  const ApprovePairingDialog({super.key, required this.session});
  final PairingApproverSession session;

  @override
  State<ApprovePairingDialog> createState() => _ApprovePairingDialogState();
}

class _ApprovePairingDialogState extends State<ApprovePairingDialog> {
  PairingPeerInfo? _peer;
  PairingStatus _status = PairingStatus.connecting;
  StreamSubscription<PairingStatus>? _sub;
  bool _confirmed = false;
  bool _finished = false;

  @override
  void initState() {
    super.initState();
    _status = widget.session.status;
    _sub = widget.session.statusChanges.listen((s) {
      if (mounted) setState(() => _status = s);
    });
    unawaited(
      widget.session.peer.then((p) {
        if (mounted) setState(() => _peer = p);
      }, onError: (Object _) {}),
    );
    unawaited(
      widget.session.done.then((_) {
        if (mounted) setState(() => _finished = true);
      }, onError: (Object _) {}),
    );
  }

  @override
  void dispose() {
    unawaited(_sub?.cancel());
    super.dispose();
  }

  Future<void> _cancel() async {
    if (!_finished) await widget.session.cancel();
    if (mounted) Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    final p = _peer;
    final closed =
        _status == PairingStatus.closed || _status == PairingStatus.failed;
    return AlertDialog(
      title: Text(t('approve_new_device')),
      content: SizedBox(
        width: 400,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              t('pairing_warning'),
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
            const SizedBox(height: 12),
            if (p != null) ...[
              Text(
                t(
                  'pairing_peer',
                  args: {
                    'platform': p.platform.wire,
                    'name': p.deviceName ?? '-',
                    'location': [
                      p.city,
                      p.country,
                    ].whereType<String>().join(', ').ifEmpty('-'),
                  },
                ),
              ),
              const SizedBox(height: 16),
            ],
            if (_finished)
              ListTile(
                leading: const Icon(Symbols.check_circle_rounded),
                title: Text(t('pairing_completed')),
              )
            else if (closed)
              ListTile(
                leading: const Icon(Symbols.link_off_rounded),
                title: Text(t('pairing_closed')),
              )
            else if (!_confirmed)
              FilledButton(
                onPressed: p == null
                    ? null
                    : () => setState(() => _confirmed = true),
                child: Text(t('device_is_in_front_of_me')),
              )
            else ...[
              Text(t('pairing_type_code'), textAlign: TextAlign.center),
              const SizedBox(height: 8),
              SelectableText(
                widget.session.code,
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.displaySmall
                    ?.copyWith(letterSpacing: 8),
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _cancel,
          child: Text(_finished || closed ? t('close') : t('cancel')),
        ),
      ],
    );
  }
}

extension on String {
  String ifEmpty(String other) => isEmpty ? other : this;
}
