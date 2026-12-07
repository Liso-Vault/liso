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
import 'adaptive_sheet.dart';
import 'pin_entry.dart';
import 'snack.dart';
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
  final ok = await showResponsiveDialog<bool>(
    context,
    builder: (c, isSheet) => AdaptiveDialogSurface(
      isSheet: isSheet,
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
  return showResponsiveDialog<String>(
    context,
    builder: (c, isSheet) => _TextInputDialog(
      isSheet: isSheet,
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
    required this.isSheet,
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
  final bool isSheet;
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
  Widget build(BuildContext context) => AdaptiveDialogSurface(
    isSheet: widget.isSheet,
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

  /// Biometrics (including with device-passcode fallback / Windows Hello), a passkey or the
  /// master password; never the Liso PIN. Matches a passkey's own OS user verification so
  /// enabling "Allow Device Passcode" or Windows Hello does not force the master password on
  /// routine actions (export, device approval, Move, adding a passkey, account deletion).
  strong,

  /// A sensitive agent approval or "Trust this agent": biometrics (also with the device
  /// passcode fallback), a passkey or the master password; never the Liso PIN. Nothing new
  /// is unlocked: the vault is open and the answer is signed with this device's key.
  approval,

  /// The master password only. For actions that prove account ownership or defeat a safety
  /// net: changing the password, the emergency kit and recovery phrase, turning off Travel
  /// Mode, enabling the PIN or the device passcode, lengthening the quick-unlock interval.
  password,
}

/// Fresh re-authentication for protected items, exports, account deletion and pairing approval
/// (PLAN §5.3, §5.7, §9.1, K1b). Every path is backed by crypto, never by a PIN or passcode
/// compared in Dart:
/// - biometrics (or the device passcode / Windows Hello, when the user allowed it) only through
///   the hardware-bound biometric slot ([Liso.verifyBiometric] reads the biometric KEK and unwraps
///   the AMK, as biometric unlock does);
/// - a passkey only by opening a device-local passkey slot with the authenticator's PRF output
///   ([Liso.verifyPasskey], SPEC §4.6);
/// - the PIN only by opening the device-local PIN slot ([Liso.verifyPin], SPEC §4.5), which
///   counts wrong PINs like PIN unlock and deletes the slot after 5;
/// - otherwise the master password, checked by opening the password slot.
/// Passkey, PIN and passcode stop counting after [Liso.quickUnlockFreshness] without the
/// master password ([Liso.quickUnlockNeedsPassword]); then the password is asked for.
/// [level] limits which of these count ([ReauthLevel]).
/// Accounts without a master password accept every method at every level. Fast path tries the
/// strongest enabled OS method immediately (zero extra taps); cancelling or failing falls into
/// [_ReauthDialog], where the user can enter their master password or pick any other allowed
/// method (Biometrics, Passkey, PIN) directly.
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

Future<bool> _verifyPinDialog(
  BuildContext context,
  Liso liso, {
  required String reason,
  required bool hasPassword,
}) async {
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
  return pin != null && pin.isNotEmpty;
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
  final allowBiometric =
      effective != ReauthLevel.password && liso.biometricUsable;
  final allowPasskey = effective != ReauthLevel.password && liso.passkeyUsable;
  final allowPin = effective == ReauthLevel.any && liso.pinUsable;

  // Fast path: fire the primary enabled quick method immediately with zero extra taps.
  if (allowBiometric) {
    try {
      if (await liso.verifyBiometric(reason: reason)) return true;
    } on Object {
      // Cancelled or failed: fall through to the chooser / master password dialog.
    }
  } else if (allowPasskey) {
    try {
      if (await liso.verifyPasskey()) return true;
    } on LisoPasskeyPrfUnsupportedException {
      if (context.mounted) {
        showSnack(context, t('passkey_cannot_unlock'), kind: SnackKind.error);
      }
    } on Object {
      // Cancelled or failed: fall through to the chooser / master password dialog.
    }
  } else if (allowPin) {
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
          return const PinCheck.fallback();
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

  if (!context.mounted) return false;

  // Passwordless account: if another method exists after cancelling the primary one, try it.
  if (!hasPassword) {
    if (allowBiometric && allowPasskey) {
      try {
        if (await liso.verifyPasskey()) return true;
      } on Object {
        // fall through to PIN if enabled
      }
    }
    if ((allowBiometric || allowPasskey) && allowPin) {
      if (!context.mounted) return false;
      return _verifyPinDialog(
        context,
        liso,
        reason: reason,
        hasPassword: false,
      );
    }
    return false;
  }

  final ok = await showResponsiveDialog<bool>(
    context,
    builder: (_, isSheet) => _ReauthDialog(
      isSheet: isSheet,
      liso: liso,
      reason: reason,
      allowBiometric: allowBiometric,
      allowPasskey: allowPasskey,
      allowPin: allowPin,
    ),
  );
  return ok ?? false;
}

/// Unified re-authentication dialog: shows the action [reason], master password input with
/// inline error feedback (stays open on typos), and one-tap chips to use any other enabled
/// method allowed for this action (Biometrics / Windows Hello, Passkey, PIN).
class _ReauthDialog extends StatefulWidget {
  const _ReauthDialog({
    required this.isSheet,
    required this.liso,
    required this.reason,
    required this.allowBiometric,
    required this.allowPasskey,
    required this.allowPin,
  });

  final bool isSheet;
  final Liso liso;
  final String reason;
  final bool allowBiometric;
  final bool allowPasskey;
  final bool allowPin;

  @override
  State<_ReauthDialog> createState() => _ReauthDialogState();
}

class _ReauthDialogState extends State<_ReauthDialog> {
  final _ctl = TextEditingController();
  bool _obscure = true;
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _ctl.dispose();
    super.dispose();
  }

  Future<void> _submitPassword() async {
    if (_busy) return;
    final pw = _ctl.text;
    if (pw.isEmpty) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final ok = await widget.liso.verifyPassword(pw);
      if (!mounted) return;
      if (ok) {
        Navigator.pop(context, true);
      } else {
        setState(() {
          _busy = false;
          _error = t('incorrect_master_password');
        });
      }
    } on Object catch (e) {
      if (!mounted) return;
      setState(() => _busy = false);
      showError(context, e);
    }
  }

  Future<void> _tryBiometric() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final ok = await widget.liso.verifyBiometric(reason: widget.reason);
      if (!mounted) return;
      if (ok) {
        Navigator.pop(context, true);
        return;
      }
    } on Object {
      // User cancelled or biometric failed; keep dialog open.
    }
    if (mounted) setState(() => _busy = false);
  }

  Future<void> _tryPasskey() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final ok = await widget.liso.verifyPasskey();
      if (!mounted) return;
      if (ok) {
        Navigator.pop(context, true);
        return;
      }
    } on LisoPasskeyPrfUnsupportedException {
      if (mounted) {
        showSnack(context, t('passkey_cannot_unlock'), kind: SnackKind.error);
      }
    } on Object {
      // Cancelled or failed; keep dialog open.
    }
    if (mounted) setState(() => _busy = false);
  }

  Future<void> _tryPin() async {
    if (_busy) return;
    final ok = await _verifyPinDialog(
      context,
      widget.liso,
      reason: widget.reason,
      hasPassword: true,
    );
    if (ok && mounted) Navigator.pop(context, true);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final sc = theme.colorScheme;
    final hasAlternatives =
        widget.allowBiometric || widget.allowPasskey || widget.allowPin;

    return AdaptiveDialogSurface(
      isSheet: widget.isSheet,
      dialogMaxWidth: 400,
      title: Row(
        children: [
          Icon(Symbols.lock_rounded, size: 22, color: sc.primary),
          const SizedBox(width: 10),
          Expanded(child: Text(t('authenticate'))),
        ],
      ),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (widget.reason.isNotEmpty) ...[
            Text(
              widget.reason,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: sc.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 14),
          ],
          TextField(
            key: const Key('reauth.password'),
            controller: _ctl,
            autofocus: true,
            obscureText: _obscure,
            enabled: !_busy,
            autocorrect: false,
            enableSuggestions: false,
            enableIMEPersonalizedLearning: false,
            textInputAction: TextInputAction.done,
            decoration: InputDecoration(
              labelText: t('master_password'),
              errorText: _error,
              suffixIcon: IconButton(
                tooltip: _obscure ? t('show') : t('hide'),
                icon: Icon(
                  _obscure
                      ? Symbols.visibility_rounded
                      : Symbols.visibility_off_rounded,
                ),
                onPressed: () => setState(() => _obscure = !_obscure),
              ),
            ),
            onChanged: (_) {
              if (_error != null) setState(() => _error = null);
            },
            onSubmitted: (_) => _submitPassword(),
          ),
          if (hasAlternatives) ...[
            const SizedBox(height: 14),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                if (widget.allowBiometric)
                  ActionChip(
                    key: const Key('reauth.method.biometric'),
                    avatar: const Icon(Symbols.fingerprint_rounded, size: 18),
                    label: Text(
                      SecurePlatform.windowsHello
                          ? t('unlock_with_windows_hello')
                          : t('biometrics'),
                    ),
                    onPressed: _busy ? null : _tryBiometric,
                  ),
                if (widget.allowPasskey)
                  ActionChip(
                    key: const Key('reauth.method.passkey'),
                    avatar: const Icon(Symbols.passkey_rounded, size: 18),
                    label: Text(t('passkey')),
                    onPressed: _busy ? null : _tryPasskey,
                  ),
                if (widget.allowPin)
                  ActionChip(
                    key: const Key('reauth.method.pin'),
                    avatar: const Icon(Symbols.dialpad_rounded, size: 18),
                    label: Text(t('pin')),
                    onPressed: _busy ? null : _tryPin,
                  ),
              ],
            ),
          ],
        ],
      ),
      actions: [
        TextButton(
          onPressed: _busy ? null : () => Navigator.pop(context, false),
          child: Text(t('cancel')),
        ),
        FilledButton(
          key: const Key('reauth.confirm'),
          onPressed: _busy ? null : _submitPassword,
          child: _busy
              ? const SizedBox.square(
                  dimension: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : Text(t('confirm')),
        ),
      ],
    );
  }
}
