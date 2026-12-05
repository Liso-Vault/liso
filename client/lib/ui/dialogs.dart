// SPDX-License-Identifier: AGPL-3.0-only
import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:liso_sdk/liso_sdk.dart';
import 'package:material_ui/material_ui.dart';
import 'package:material_symbols_icons/symbols.dart';

import '../core/recent_auth.dart';
import '../core/secure_platform.dart';
import '../l10n/l10n.dart';
import '../state/providers.dart';
import 'pin_entry.dart';
import 'widgets.dart';

/// Runs [action] behind a non-dismissible progress dialog showing [message], for slow work
/// the user must not interrupt or start twice (key derivation plus a server round trip).
/// Auto-lock holds off meanwhile so a lock cannot cut the work short. Errors propagate.
Future<T> runWithProgress<T>(
  BuildContext context,
  String message,
  Future<T> Function() action,
) async {
  FocusManager.instance.primaryFocus?.unfocus();
  final nav = Navigator.of(context, rootNavigator: true);
  var open = true;
  unawaited(
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      useRootNavigator: true,
      builder: (_) => PopScope(
        canPop: false,
        child: AlertDialog(
          key: const Key('progress_dialog'),
          content: Row(
            children: [
              const SizedBox.square(
                dimension: 24,
                child: CircularProgressIndicator(strokeWidth: 2.5),
              ),
              const SizedBox(width: 20),
              Expanded(child: Text(message)),
            ],
          ),
        ),
      ),
    ).whenComplete(() => open = false),
  );
  try {
    return await BackgroundLockSuppressor.run(action);
  } finally {
    if (open && nav.mounted) nav.pop();
  }
}

Future<bool> confirmDialog(
  BuildContext context, {
  required String title,
  required String message,
  String? confirmLabel,
  bool destructive = false,
}) async {
  // Drop the keyboard first: closing the dialog must not refocus a field the user left.
  FocusManager.instance.primaryFocus?.unfocus();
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
}) {
  FocusManager.instance.primaryFocus?.unfocus();
  return showDialog<String>(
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
}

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

/// How strong a fresh re-authentication must be (see [reauthenticate]).
enum ReauthLevel {
  /// Biometrics, the device passcode, a passkey, the PIN or the master password. For using
  /// data on this device: protected items, codes, the tray panel.
  any,

  /// Biometrics without the device-passcode fallback, a passkey or the master password; never
  /// the PIN or the device passcode, which can be watched over a shoulder. For actions that
  /// add a way in or move the vault elsewhere: enabling biometrics or a passkey, approving a
  /// device, Move, export, account deletion.
  strong,

  /// A sensitive agent approval or "Trust this agent": biometrics (also with the device
  /// passcode fallback), a passkey or the master password; never the Liso PIN. The passcode
  /// counts because a passkey's own user verification usually accepts that same passcode, so
  /// refusing it only made approving slower. Nothing new is unlocked: the vault is open and
  /// the answer is signed with this device's key.
  approval,

  /// The master password only. For actions that prove account ownership or defeat a safety
  /// net: changing the password, the emergency kit and recovery phrase, turning off Travel
  /// Mode, enabling the PIN or the device passcode, lengthening the quick-unlock interval.
  password,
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
/// Passkey, PIN and passcode stop counting after [Liso.quickUnlockFreshness] without the
/// master password ([Liso.quickUnlockNeedsPassword]); then the password is asked for.
/// [level] limits which of these count ([ReauthLevel]). A biometric slot that also accepts the
/// device passcode cannot tell the two apart, so it does not count for [ReauthLevel.strong]
/// (it does for [ReauthLevel.approval]).
/// Accounts without a master password accept every method at every level. Order: biometrics
/// or passcode, passkey, PIN, password; cancelling one moves to the next.
/// A success is remembered for a few seconds in [recentAuthProvider] (agent approvals at
/// [ReauthLevel.any] use it to skip a second prompt right after an unlock).
Future<bool> reauthenticate(
  BuildContext context,
  WidgetRef ref, {
  required String reason,
  ReauthLevel level = ReauthLevel.any,
}) async {
  // Read first: the caller's widget may be gone by the time the prompt returns.
  final recent = ref.read(recentAuthProvider);
  final ok = await _reauthenticate(context, ref, reason: reason, level: level);
  if (ok) recent.mark();
  return ok;
}

Future<bool> _reauthenticate(
  BuildContext context,
  WidgetRef ref, {
  required String reason,
  required ReauthLevel level,
}) async {
  final liso = ref.read(lisoProvider).requireValue;
  final hasPassword = liso.hasPassword;
  final effective = hasPassword ? level : ReauthLevel.any;
  final allowBiometric = switch (effective) {
    ReauthLevel.any || ReauthLevel.approval => liso.biometricUsable,
    ReauthLevel.strong =>
      liso.biometricUsable && !liso.biometricAllowsDeviceCredential,
    ReauthLevel.password => false,
  };
  final allowPasskey = effective != ReauthLevel.password && liso.passkeyUsable;
  final allowPin = effective == ReauthLevel.any;
  if (allowBiometric) {
    try {
      if (await liso.verifyBiometric(reason: reason)) return true;
    } on Object {
      // fall back to a passkey, the PIN or the password
    }
  }
  if (allowPasskey) {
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
  if (allowPin && liso.pinUsable) {
    if (!context.mounted) return false;
    final pin = await pinInputDialog(
      context,
      title: t('enter_your_pin'),
      label: reason,
      icon: Symbols.lock_rounded,
      alternativeLabel: hasPassword ? t('use_master_password') : null,
      verify: (pin) async {
        try {
          if (await liso.verifyPin(pin)) return const PinCheck.accept();
          return const PinCheck.fallback(); // the slot is gone or stale
        } on LisoPinException catch (e) {
          return e.slotDeleted
              ? PinCheck.fallback(t('pin_disabled_too_many_attempts'))
              : PinCheck.retry(
                  t(
                    'wrong_pin_attempts_left',
                    args: {'n': '${e.attemptsLeft}'},
                  ),
                );
        } on LisoInvalidPinException catch (e) {
          return PinCheck.retry(pinProblemText(e.problem));
        }
      },
    );
    if (pin == null) return false;
    if (pin.isNotEmpty) return true;
    // "Use Master Password", or PIN entry could not continue
  }
  if (!context.mounted || !hasPassword) return false;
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
