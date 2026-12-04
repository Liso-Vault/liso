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
  StreamSubscription<PairingStatus>? _sub;
  PairingStatus _status = PairingStatus.connecting;
  Object? _error;
  final _code = TextEditingController();
  final _codeFocus = FocusNode(debugLabel: 'pair-code');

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
      setState(_code.clear);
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
    final needCode = s != null && _error == null && pairingNeedsCode(_status);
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
              focusNode: _codeFocus,
              // Appears under the QR, below the fold on most phones: focusing it scrolls it
              // into view and opens the number pad.
              autofocus: true,
              keyboardType: TextInputType.number,
              // Digits only, so a pasted "123 456" or "Code: 123456" still fits.
              inputFormatters: [FilteringTextInputFormatter.digitsOnly],
              maxLength: pairingCodeLength,
              autofillHints: const [AutofillHints.oneTimeCode],
              autocorrect: false,
              enableSuggestions: false,
              textInputAction: TextInputAction.done,
              onChanged: _onCodeChanged,
              onSubmitted: (_) => _submit(),
              onTapOutside: dismissKeyboard,
              textAlign: TextAlign.center,
              style: const TextStyle(fontSize: 28, letterSpacing: 8),
              decoration: InputDecoration(labelText: t('pairing_code')),
            ),
          ],
        ],
      ],
    );
  }
}
