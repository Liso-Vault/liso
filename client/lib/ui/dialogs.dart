// SPDX-License-Identifier: AGPL-3.0-only
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:liso_sdk/liso_sdk.dart';
import 'package:material_ui/material_ui.dart';

import '../l10n/l10n.dart';
import '../state/providers.dart';
import 'pin_entry.dart';
import 'widgets.dart';

Future<bool> confirmDialog(
  BuildContext context, {
  required String title,
  required String message,
  String? confirmLabel,
  bool destructive = false,
}) async {
  final ok = await showDialog<bool>(
    context: context,
    builder: (c) => AlertDialog(
      title: Text(title),
      content: Text(message),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(c, false),
          child: Text(t('cancel')),
        ),
        FilledButton(
          // The theme paints filled buttons with the brand gradient; a destructive one is
          // plain red.
          style: destructive
              ? FilledButton.styleFrom(
                  backgroundColor: Theme.of(c).colorScheme.error,
                  foregroundColor: Theme.of(c).colorScheme.onError,
                ).copyWith(backgroundBuilder: (_, _, child) => child!)
              : null,
          onPressed: () => Navigator.pop(c, true),
          child: Text(confirmLabel ?? t('confirm')),
        ),
      ],
    ),
  );
  return ok ?? false;
}

Future<String?> textInputDialog(
  BuildContext context, {
  required String title,
  String? label,
  String initial = '',
  bool obscure = false,
  String? confirmLabel,
  int maxLines = 1,
  TextInputType? keyboardType,
  TextCapitalization textCapitalization = TextCapitalization.none,
  bool autocorrect = true,
  bool enableSuggestions = true,
  bool enableIMEPersonalizedLearning = true,
  TextInputAction? textInputAction,
  List<TextInputFormatter>? inputFormatters,
  bool monospace = false,
}) => showDialog<String>(
  context: context,
  builder: (c) => _TextInputDialog(
    title: title,
    label: label,
    initial: initial,
    obscure: obscure,
    confirmLabel: confirmLabel,
    maxLines: maxLines,
    keyboardType: keyboardType,
    textCapitalization: textCapitalization,
    autocorrect: autocorrect,
    enableSuggestions: enableSuggestions,
    enableIMEPersonalizedLearning: enableIMEPersonalizedLearning,
    textInputAction: textInputAction,
    inputFormatters: inputFormatters,
    monospace: monospace,
  ),
);

/// Owns its controller, so it is disposed with the dialog (after the closing animation), not
/// while the fading dialog still shows the field.
class _TextInputDialog extends StatefulWidget {
  const _TextInputDialog({
    required this.title,
    required this.label,
    required this.initial,
    required this.obscure,
    required this.confirmLabel,
    required this.maxLines,
    required this.keyboardType,
    required this.textCapitalization,
    required this.autocorrect,
    required this.enableSuggestions,
    required this.enableIMEPersonalizedLearning,
    required this.textInputAction,
    required this.inputFormatters,
    required this.monospace,
  });
  final String title;
  final String? label;
  final String initial;
  final bool obscure;
  final String? confirmLabel;
  final int maxLines;
  final TextInputType? keyboardType;
  final TextCapitalization textCapitalization;
  final bool autocorrect;
  final bool enableSuggestions;
  final bool enableIMEPersonalizedLearning;
  final TextInputAction? textInputAction;
  final List<TextInputFormatter>? inputFormatters;
  final bool monospace;

  @override
  State<_TextInputDialog> createState() => _TextInputDialogState();
}

class _TextInputDialogState extends State<_TextInputDialog> {
  late final TextEditingController _ctl = TextEditingController(
    text: widget.initial,
  );

  @override
  void dispose() {
    _ctl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(widget.title),
    content: widget.obscure
        ? PasswordField(
            controller: _ctl,
            label: widget.label ?? '',
            autofocus: true,
            keyboardType: widget.keyboardType ?? TextInputType.visiblePassword,
            textCapitalization: widget.textCapitalization,
            textInputAction: widget.textInputAction ?? TextInputAction.done,
            inputFormatters: widget.inputFormatters,
            monospace: widget.monospace,
            onSubmitted: (v) => Navigator.pop(context, v),
          )
        : TextField(
            controller: _ctl,
            autofocus: true,
            maxLines: widget.maxLines,
            keyboardType:
                widget.keyboardType ??
                (widget.maxLines > 1
                    ? TextInputType.multiline
                    : TextInputType.text),
            textCapitalization: widget.textCapitalization,
            autocorrect: widget.autocorrect,
            enableSuggestions: widget.enableSuggestions,
            enableIMEPersonalizedLearning: widget.enableIMEPersonalizedLearning,
            textInputAction:
                widget.textInputAction ??
                (widget.maxLines == 1
                    ? TextInputAction.done
                    : TextInputAction.newline),
            inputFormatters: widget.inputFormatters,
            onTapOutside: keyboardHasNoReturnKey(widget.keyboardType)
                ? dismissKeyboard
                : null,
            style: widget.monospace
                ? const TextStyle(fontFamily: 'monospace')
                : null,
            decoration: InputDecoration(labelText: widget.label),
            onSubmitted: widget.maxLines == 1
                ? (v) => Navigator.pop(context, v)
                : null,
          ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: Text(t('cancel')),
      ),
      FilledButton(
        onPressed: () => Navigator.pop(context, _ctl.text),
        child: Text(widget.confirmLabel ?? t('okay')),
      ),
    ],
  );
}

/// Fresh re-authentication for protected items, exports, account deletion and pairing approval
/// (PLAN §5.3, §5.7, §9.1, K1b). Every path is backed by crypto, never by a PIN or passcode
/// compared in Dart:
/// - biometrics (or the device passcode, when the user allowed it) only through the
///   hardware-bound biometric slot ([Liso.verifyBiometric] reads the biometric KEK and unwraps
///   the AMK, as biometric unlock does);
/// - a passkey only by opening a device-local passkey slot with the authenticator's PRF output
///   ([Liso.verifyPasskey], SPEC §4.6);
/// - the PIN only by opening the device-local PIN slot ([Liso.verifyPin], SPEC §4.5), which
///   counts wrong PINs like PIN unlock and deletes the slot after 5;
/// - otherwise the master password, checked by opening the password slot.
/// Passkey, PIN and passcode stop counting after 14 days without the master password
/// ([Liso.quickUnlockNeedsPassword]); then the password is asked for.
/// [requirePassword] skips biometrics, passcode, passkeys and PIN (password change,
/// recovery-phrase rotation, device approval and enabling biometrics, passcode, a passkey or
/// the PIN always need the master password). Order: biometrics or passcode, passkey, PIN,
/// password; cancelling one moves to the next.
Future<bool> reauthenticate(
  BuildContext context,
  WidgetRef ref, {
  required String reason,
  bool requirePassword = false,
}) async {
  final liso = ref.read(lisoProvider).requireValue;
  if (!requirePassword && liso.biometricUsable) {
    try {
      if (await liso.verifyBiometric(reason: reason)) return true;
    } on Object {
      // fall back to a passkey, the PIN or the password
    }
  }
  if (!requirePassword && liso.passkeyUsable) {
    try {
      if (await liso.verifyPasskey()) return true;
    } on LisoPasskeyPrfUnsupportedException {
      if (context.mounted) {
        ScaffoldMessenger.maybeOf(context)
            ?.showSnackBar(SnackBar(content: Text(t('passkey_cannot_unlock'))));
      }
    } on Object {
      // cancelled or failed: fall back to the PIN or the password
    }
  }
  while (!requirePassword && liso.pinUsable) {
    if (!context.mounted) return false;
    final pin = await pinInputDialog(
      context,
      title: t('authenticate'),
      label: t('enter_your_pin'),
      alternativeLabel: t('use_master_password'),
    );
    if (pin == null) return false;
    if (pin.isEmpty) break; // "Use Master Password"
    try {
      if (await liso.verifyPin(pin)) return true;
      break; // the slot is gone or stale
    } on LisoPinException catch (e) {
      if (!context.mounted) return false;
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        SnackBar(
          content: Text(
            e.slotDeleted
                ? t('pin_disabled_too_many_attempts')
                : t(
                    'wrong_pin_attempts_left',
                    args: {'n': '${e.attemptsLeft}'},
                  ),
          ),
        ),
      );
    } on LisoInvalidPinException catch (e) {
      if (!context.mounted) return false;
      ScaffoldMessenger.maybeOf(context)
          ?.showSnackBar(SnackBar(content: Text(pinProblemText(e.problem))));
    }
  }
  if (!context.mounted) return false;
  final pw = await textInputDialog(
    context,
    title: t('authenticate'),
    label: t('master_password'),
    obscure: true,
    confirmLabel: t('confirm'),
  );
  if (pw == null || pw.isEmpty) return false;
  final ok = await liso.verifyPassword(pw);
  if (!ok && context.mounted) {
    ScaffoldMessenger.maybeOf(context)
        ?.showSnackBar(SnackBar(content: Text(t('incorrect_master_password'))));
  }
  return ok;
}
