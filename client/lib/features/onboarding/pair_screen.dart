// SPDX-License-Identifier: AGPL-3.0-only
import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:liso_sdk/liso_sdk.dart';
import 'package:material_ui/material_ui.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:material_symbols_icons/symbols.dart';

import '../../l10n/l10n.dart';
import '../../state/providers.dart';
import '../../ui/snack.dart';
import '../../ui/widgets.dart';
import 'onboarding_layout.dart';

/// Whether the new device should show the 6-digit code field. The new device's session goes
/// `waitingForApprover` → `approverJoined` → (`codeRejected`)* → `verified`; `waitingForCode`
/// is only reached by the approver, so keying on it alone hid the field for good.
bool pairingNeedsCode(PairingStatus s) =>
    s == PairingStatus.approverJoined ||
    s == PairingStatus.waitingForCode ||
    s == PairingStatus.codeRejected;

/// New device side of QR pairing (PLAN §5.3): show the QR, then type the 6-digit code the
/// approving device shows.
class PairNewDeviceScreen extends ConsumerStatefulWidget {
  const PairNewDeviceScreen({super.key});

  @override
  ConsumerState<PairNewDeviceScreen> createState() =>
      _PairNewDeviceScreenState();
}

class _PairNewDeviceScreenState extends ConsumerState<PairNewDeviceScreen> {
  PairingNewDeviceSession? _session;
  StreamSubscription<PairingStatus>? _sub;
  PairingStatus _status = PairingStatus.connecting;
  Object? _error;
  final _code = TextEditingController();

  @override
  void initState() {
    super.initState();
    unawaited(_start());
  }

  Future<void> _start() async {
    setState(() {
      _error = null;
      _status = PairingStatus.connecting;
    });
    try {
      final s = await ref.read(lisoProvider).requireValue.startPairing();
      if (!mounted) {
        await s.cancel();
        return;
      }
      _session = s;
      _sub = s.statusChanges.listen((st) {
        if (mounted) setState(() => _status = st);
      });
      setState(() => _status = s.status);
      unawaited(
        s.done.catchError((Object e) {
          if (mounted) setState(() => _error = e);
        }),
      );
    } on Object catch (e) {
      if (mounted) setState(() => _error = e);
    }
  }

  @override
  void dispose() {
    unawaited(_sub?.cancel());
    final s = _session;
    if (s != null && s.status != PairingStatus.completed) unawaited(s.cancel());
    _code.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final bool ok;
    try {
      ok = await _session!.submitCode(_code.text.trim());
    } on Object catch (e) {
      if (mounted) showError(context, e);
      return;
    }
    if (!ok && mounted) {
      showSnack(
        context,
        t('pairing_code_rejected', args: {'n': '${_session!.attemptsLeft}'}),
        kind: SnackKind.error,
      );
    }
  }

  String _statusText() => switch (_status) {
    PairingStatus.connecting => t('pairing_connecting'),
    PairingStatus.waitingForApprover => t('pairing_scan_hint'),
    // The new device never gets `waitingForCode` (that status is the approver's): once the
    // approver is connected, it shows the code field.
    PairingStatus.approverJoined ||
    PairingStatus.waitingForCode ||
    PairingStatus.codeRejected => t('pairing_enter_code'),
    PairingStatus.verified => t('pairing_verified'),
    PairingStatus.completed => t('pairing_completed'),
    PairingStatus.closed || PairingStatus.failed => t('pairing_closed'),
  };

  @override
  Widget build(BuildContext context) {
    final s = _session;
    final needCode = pairingNeedsCode(_status);
    return AuthScaffold(
      step: 2,
      steps: 2,
      title: t('pair_with_device'),
      subtitle: t('pair_new_device_desc'),
      children: [
        if (_error != null)
          EmptyState(
            icon: Symbols.link_off_rounded,
            title: t('pairing_closed'),
            message: describeError(_error!),
            action: FilledButton(
              onPressed: _start,
              child: Text(t('try_again')),
            ),
          )
        else if (s == null)
          const Center(child: CircularProgressIndicator())
        else ...[
          Center(
            child: Container(
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(16),
              ),
              child: QrImageView(data: s.qrText, size: 240),
            ),
          ),
          const SizedBox(height: 16),
          Text(_statusText(), textAlign: TextAlign.center),
          if (needCode) ...[
            const SizedBox(height: 16),
            TextField(
              key: const Key('pair.code'),
              controller: _code,
              keyboardType: TextInputType.number,
              inputFormatters: [FilteringTextInputFormatter.digitsOnly],
              autocorrect: false,
              enableSuggestions: false,
              textInputAction: TextInputAction.done,
              onSubmitted: (_) => _submit(),
              maxLength: 6,
              textAlign: TextAlign.center,
              style: const TextStyle(fontSize: 28, letterSpacing: 8),
              decoration: InputDecoration(labelText: t('pairing_code')),
            ),
            BusyButton(label: t('confirm'), onPressed: _submit),
          ],
        ],
      ],
    );
  }
}
