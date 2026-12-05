// SPDX-License-Identifier: AGPL-3.0-only
import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:liso_contracts/liso_contracts.dart';
import 'package:liso_sdk/liso_sdk.dart';
import 'package:material_ui/material_ui.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:material_symbols_icons/symbols.dart';

import '../../l10n/l10n.dart';
import '../../state/providers.dart';
import '../../ui/code_boxes.dart';
import '../../ui/snack.dart';
import '../../ui/widgets.dart';
import '../otp/qr_scan_screen.dart';
import 'onboarding_layout.dart';

/// Whether the new device should show the 6-digit code field. The new device's session goes
/// `waitingForApprover` → `approverJoined` → (`codeRejected`)* → `verified`; `waitingForCode`
/// is only reached by the approver, so keying on it alone hid the field for good.
bool pairingNeedsCode(PairingStatus s) =>
    s == PairingStatus.approverJoined ||
    s == PairingStatus.waitingForCode ||
    s == PairingStatus.codeRejected;

/// Digits in the code the approving device shows (PLAN §5.3).
const pairingCodeLength = 6;

/// New device side of QR pairing (PLAN §5.3): show the QR, then type the 6-digit code the
/// approving device shows. The code submits itself at the sixth digit; Confirm sits in the
/// scaffold's actions, so on a phone it stays pinned just above the number pad.
class PairNewDeviceScreen extends ConsumerStatefulWidget {
  const PairNewDeviceScreen({super.key});

  @override
  ConsumerState<PairNewDeviceScreen> createState() =>
      _PairNewDeviceScreenState();
}

class _PairNewDeviceScreenState extends ConsumerState<PairNewDeviceScreen> {
  PairingNewDeviceSession? _session;
  PairingJoinOfferSession? _joinSession;
  StreamSubscription<PairingStatus>? _sub;
  PairingStatus _status = PairingStatus.connecting;
  Object? _error;
  final _code = TextEditingController();
  final _codeFocus = FocusNode(debugLabel: 'pair-code');

  /// Bumped on each rejected code, to shake the boxes.
  int _rejections = 0;

  /// A proof is out. One at a time: the session keeps a single pending verdict.
  bool _submitting = false;

  @override
  void initState() {
    super.initState();
    unawaited(_start());
  }

  Future<void> _start() async {
    unawaited(_sub?.cancel());
    _sub = null;
    final prevJoin = _joinSession;
    _joinSession = null;
    if (prevJoin != null && prevJoin.status != PairingStatus.completed) {
      unawaited(prevJoin.cancel());
    }
    _code.clear();
    setState(() {
      _error = null;
      _submitting = false;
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
          if (mounted && _session == s) setState(() => _error = e);
        }),
      );
    } on Object catch (e) {
      if (mounted) setState(() => _error = e);
    }
  }

  Future<void> _scanOffer() async {
    final text = await scanQrCode(context);
    if (text == null || !mounted) return;
    final PairingOfferQr offerQr;
    try {
      offerQr = decodePairingOfferQr(text.trim());
    } on Object {
      showSnack(context, t('invalid_pairing_qr'), kind: SnackKind.error);
      return;
    }
    unawaited(_sub?.cancel());
    _sub = null;
    final prev = _session;
    _session = null;
    if (prev != null && prev.status != PairingStatus.completed) {
      unawaited(prev.cancel());
    }
    setState(() {
      _error = null;
      _status = PairingStatus.connecting;
    });
    try {
      final s = await ref
          .read(lisoProvider)
          .requireValue
          .joinPairingOffer(offerQr);
      if (!mounted) {
        await s.cancel();
        return;
      }
      _joinSession = s;
      _sub = s.statusChanges.listen((st) {
        if (mounted) setState(() => _status = st);
      });
      setState(() => _status = s.status);
      unawaited(
        s.done.catchError((Object e) {
          if (mounted && _joinSession == s) setState(() => _error = e);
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
    final j = _joinSession;
    if (j != null && j.status != PairingStatus.completed) unawaited(j.cancel());
    _code.dispose();
    _codeFocus.dispose();
    super.dispose();
  }

  bool get _codeComplete => _code.text.length == pairingCodeLength;

  void _onCodeChanged(String _) {
    setState(() {}); // Confirm turns on at the sixth digit.
    if (_codeComplete) unawaited(_submit());
  }

  Future<void> _submit() async {
    final s = _session;
    if (s == null || _submitting || !_codeComplete) return;
    setState(() => _submitting = true);
    final bool ok;
    try {
      ok = await s.submitCode(_code.text);
    } on Object catch (e) {
      // The code stays, so Confirm can send it again.
      if (mounted) showError(context, e);
      return;
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
    if (!ok && mounted) {
      // Ready for the next try: an empty field with the keyboard still up.
      setState(() {
        _code.clear();
        _rejections++;
      });
      _codeFocus.requestFocus();
      showSnack(
        context,
        t('pairing_code_rejected', args: {'n': '${s.attemptsLeft}'}),
        kind: SnackKind.error,
      );
    }
  }

  String _statusText() => switch (_status) {
    PairingStatus.connecting => t('pairing_connecting'),
    PairingStatus.waitingForApprover ||
    PairingStatus.waitingForPeer => t('pairing_scan_hint'),
    PairingStatus.waitingForConfirmation => t('pairing_waiting_approval'),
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
    final joining = _joinSession != null;
    final needCode =
        !joining && s != null && _error == null && pairingNeedsCode(_status);
    return AuthScaffold(
      step: 2,
      steps: 2,
      title: t('pair_with_device'),
      subtitle: t('pair_new_device_desc'),
      actions: [
        if (needCode)
          BusyButton(
            key: const Key('pair.confirm'),
            label: t('confirm'),
            busy: _submitting,
            onPressed: _codeComplete ? _submit : null,
          ),
      ],
      children: [
        if (_error != null)
          EmptyState(
            icon: Symbols.link_off_rounded,
            title: t('pairing_closed'),
            message: describeError(_error!),
            action: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                FilledButton(
                  onPressed: _start,
                  child: Text(t('try_again')),
                ),
                const SizedBox(height: 12),
                OutlinedButton.icon(
                  key: const Key('pair.scan_offer'),
                  icon: const Icon(Symbols.qr_code_scanner_rounded),
                  label: Text(t('pairing_scan_from_signed_in')),
                  onPressed: _scanOffer,
                ),
              ],
            ),
          )
        else if (joining) ...[
          const SizedBox(height: 24),
          const Center(child: CircularProgressIndicator()),
          const SizedBox(height: 20),
          Text(_statusText(), textAlign: TextAlign.center),
        ] else if (s == null)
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
          if (!needCode) ...[
            const SizedBox(height: 16),
            Center(
              child: OutlinedButton.icon(
                key: const Key('pair.scan_offer'),
                icon: const Icon(Symbols.qr_code_scanner_rounded),
                label: Text(t('pairing_scan_from_signed_in')),
                onPressed: _scanOffer,
              ),
            ),
          ],
          if (needCode) ...[
            const SizedBox(height: 16),
            // Appears under the QR, below the fold on most phones: focusing it scrolls it
            // into view and opens the number pad.
            CodeBoxesField(
              fieldKey: const Key('pair.code'),
              controller: _code,
              focusNode: _codeFocus,
              length: pairingCodeLength,
              autofocus: true,
              label: t('pairing_code'),
              errorSignal: _rejections,
              onChanged: _onCodeChanged,
              onSubmitted: (_) => _submit(),
            ),
          ],
        ],
      ],
    );
  }
}
