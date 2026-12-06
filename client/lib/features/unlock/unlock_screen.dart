// SPDX-License-Identifier: AGPL-3.0-only
import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:liso_sdk/liso_sdk.dart';
import 'package:material_ui/material_ui.dart';
import 'package:material_symbols_icons/symbols.dart';

import '../../core/recent_auth.dart';
import '../../core/secure_platform.dart';
import '../../l10n/l10n.dart';
import '../../state/providers.dart';
import '../../ui/dialogs.dart';
import '../../ui/pin_entry.dart';
import '../../ui/snack.dart';
import '../../ui/widgets.dart';
import '../agents/remote_approvals_widgets.dart';
import '../onboarding/onboarding_layout.dart';
import '../tray/quick_panel_controller.dart';

/// Unlock with the master password (Argon2id against the cached password slot), a device-local
/// passkey slot (SPEC §4.6), the device-local PIN slot (SPEC §4.5) or the hardware-bound
/// biometric slot, optionally with the device passcode (PLAN §5.7). Priority: biometrics or
/// passcode (prompted automatically on cold launch; after an auto-lock or manual lock, the
/// screen waits for the user to initiate unlock), then passkey, then PIN, then the password;
/// "Use Master Password" is always offered. Passkey, PIN and passcode unlock need the master
/// password once every 14 days; then this screen shows the password field with a short
/// explanation.
class UnlockScreen extends ConsumerStatefulWidget {
  const UnlockScreen({super.key});

  @override
  ConsumerState<UnlockScreen> createState() => _UnlockScreenState();
}

class _UnlockScreenState extends ConsumerState<UnlockScreen> {
  final _pw = TextEditingController();
  final _pin = TextEditingController();
  final _focus = FocusNode();
  bool _busy = false;
  late bool _usePin;
  late bool _usePasskey;
  late final bool _lockedInSession;
  String? _pinError;
  Timer? _autoPromptTimer;

  /// The auto prompt waits until the main window is in front (desktop: hidden in the tray,
  /// or showing the quick panel, which has its own unlock).
  bool _autoPromptPending = false;

  bool get _windowInView {
    final bridge = ref.read(desktopBridgeProvider);
    if (!bridge.isSupported) return true;
    return !ref.read(quickPanelProvider).visible && bridge.windowVisible;
  }

  @override
  void initState() {
    super.initState();
    // Read now: the unlock may take this widget away before it can mark.
    _recentAuth = ref.read(recentAuthProvider);
    _lockedInSession = ref.read(lockedInSessionProvider);
    final liso = ref.read(lisoProvider).requireValue;
    _usePasskey = liso.passkeyUsable;
    _usePin = !_usePasskey && liso.pinUsable;
    if (!_lockedInSession && (liso.biometricUsable || _usePasskey)) {
      // Wait until the screen has fully drawn before auto-triggering biometric/passkey
      // unlock: the route transition (~300 ms) must finish tearing down the previous
      // StatefulNavigationShell, so a fast unlock (e.g. Android's 5 s device-credential
      // window) cannot collide with the exiting shell's GlobalKey; and the content's fade-in
      // (FadeInUp, 380 ms) must finish, because on macOS/iOS the keychain prompt blocks the
      // main thread and would freeze the screen half-drawn (blank) while it is up.
      _autoPromptTimer = Timer(
        const Duration(milliseconds: 450),
        () => WidgetsBinding.instance.endOfFrame.then((_) => _runAutoPrompt()),
      );
    }
  }

  void _runAutoPrompt() {
    _autoPromptTimer = null;
    if (!mounted) return;
    final liso = ref.read(lisoOrNullProvider);
    if (liso == null || liso.isUnlocked) return;
    // No Touch ID or passkey sheet out of nowhere while the window is in the tray, nor a
    // second one behind the quick panel's.
    if (!_windowInView) {
      _autoPromptPending = true;
      return;
    }
    if (liso.biometricUsable) {
      unawaited(_biometric());
    } else if (_usePasskey) {
      // Tried once on open. A browser that wants a user gesture first answers
      // NotAllowedError, which reads as "cancelled": the button stays for a tap.
      unawaited(_passkey(auto: true));
    }
  }

  Future<void> _passkey({bool auto = false}) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await ref.read(lisoProvider).requireValue.unlockWithPasskey();
      _unlocked();
    } on LisoPasskeyPrfUnsupportedException {
      if (mounted) {
        setState(() => _usePasskey = false);
        showSnack(context, t('passkey_cannot_unlock'), kind: SnackKind.error);
      }
    } on LisoAuthException {
      if (mounted) {
        setState(() => _usePasskey = false);
        showSnack(context, t('passkey_not_set_up'), kind: SnackKind.error);
      }
    } on Object catch (e) {
      if (mounted && !auto) showError(context, e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  void dispose() {
    _autoPromptTimer?.cancel();
    _autoPromptTimer = null;
    _pw.dispose();
    _pin.dispose();
    _focus.dispose();
    super.dispose();
  }

  /// Remembers the unlock for a few seconds (an agent approval right after it skips its own
  /// prompt; see recent_auth.dart), with a light tap on phones.
  void _unlocked() {
    _recentAuth.mark();
    unawaited(HapticFeedback.lightImpact());
  }

  late final RecentAuth _recentAuth;

  Future<void> _unlock() async {
    if (_pw.text.isEmpty || _busy) return;
    setState(() => _busy = true);
    try {
      await ref.read(lisoProvider).requireValue.unlockWithPassword(_pw.text);
      _unlocked();
      _pw.clear();
    } on Object catch (e) {
      if (mounted) {
        // Clear the wrong password and keep focus so the next attempt starts fresh.
        _pw.clear();
        _focus.requestFocus();
        showError(context, e);
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _unlockPin(String pin) async {
    if (_busy) return;
    final liso = ref.read(lisoProvider).requireValue;
    setState(() {
      _busy = true;
      _pinError = null;
    });
    try {
      if (await liso.unlockWithPin(pin)) {
        _unlocked();
      } else if (mounted) {
        setState(() => _usePin = false); // no PIN slot, or the password is due
      }
    } on LisoPinException catch (e) {
      if (!mounted) return;
      if (e.slotDeleted) {
        setState(() => _usePin = false);
        showSnack(
          context,
          t('pin_disabled_too_many_attempts'),
          kind: SnackKind.error,
        );
      } else {
        setState(
          () => _pinError = t(
            'wrong_pin_attempts_left',
            args: {'n': '${e.attemptsLeft}'},
          ),
        );
      }
    } on LisoInvalidPinException catch (e) {
      if (mounted) setState(() => _pinError = pinProblemText(e.problem));
    } on Object catch (e) {
      if (mounted) showError(context, e);
    } finally {
      _pin.clear();
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _biometric() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final ok = await ref
          .read(lisoProvider)
          .requireValue
          .unlockWithBiometric(reason: t('unlock_your_vault'));
      if (ok) {
        _unlocked();
      } else if (mounted) {
        showSnack(context, t('biometric_unlock_failed'));
      }
    } on Object catch (e) {
      if (mounted) showError(context, e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _forgot() async {
    if (_busy) return; // not while an unlock is running
    final liso = ref.read(lisoProvider).requireValue;
    final onboarding = ref.read(onboardingProvider.notifier);
    final ok = await confirmDialog(
      context,
      title: liso.hasPassword ? t('forgot_password') : t('cant_unlock'),
      message: liso.isLocalOnly
          ? t('forgot_password_local')
          : liso.hasPassword
          ? t('forgot_password_desc')
          : t('cant_unlock_desc'),
      confirmLabel: t('sign_out'),
      destructive: true,
    );
    if (!ok) return;
    try {
      await liso.signOut();
      onboarding.finish();
    } on Object catch (e) {
      if (mounted) showError(context, e);
    }
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(quickPanelProvider.select((s) => s.mainShown), (_, _) {
      if (!_autoPromptPending) return;
      _autoPromptPending = false;
      // After the window has drawn (see initState).
      _autoPromptTimer?.cancel();
      _autoPromptTimer = Timer(
        const Duration(milliseconds: 300),
        () => WidgetsBinding.instance.endOfFrame.then((_) => _runAutoPrompt()),
      );
    });
    final liso = ref.watch(lisoOrNullProvider);
    final hasPassword = liso?.hasPassword ?? true;
    final usePasskey = _usePasskey && liso != null && liso.passkeyUsable;
    final usePin = !usePasskey && _usePin && liso != null && liso.pinUsable;
    final useBiometricPrimary =
        !hasPassword &&
        !usePasskey &&
        !usePin &&
        liso != null &&
        liso.biometricUsable;
    final passkeyOption = !usePasskey && liso != null && liso.passkeyUsable;
    // Passkey, PIN or passcode unlock is set up but the 14-day master-password check is due.
    final passwordDue =
        liso != null &&
        liso.quickUnlockNeedsPassword &&
        (liso.pinEnabled ||
            liso.passkeyEnabled ||
            liso.biometricAllowsDeviceCredential);
    final theme = Theme.of(context);
    Widget spinner() => const SizedBox.square(
      dimension: 20,
      child: CircularProgressIndicator(strokeWidth: 2),
    );

    Widget passkeyAlt() => OutlinedButton.icon(
      key: const Key('unlock.use_passkey'),
      onPressed: _busy ? null : _passkey,
      icon: const Icon(Symbols.passkey_rounded),
      label: Text(t('unlock_with_passkey')),
    );
    Widget pinAlt(VoidCallback onPressed) => OutlinedButton.icon(
      key: const Key('unlock.use_pin'),
      onPressed: _busy ? null : onPressed,
      icon: const Icon(Symbols.dialpad_rounded),
      label: Text(t('use_pin')),
    );
    final biometric = liso != null && liso.biometricUsable
        ? OutlinedButton.icon(
            key: const Key('unlock.biometric'),
            onPressed: _busy ? null : _biometric,
            icon: Icon(
              liso.biometricAllowsDeviceCredential
                  ? Symbols.lock_open_rounded
                  : Symbols.fingerprint_rounded,
            ),
            label: Text(
              liso.biometricAllowsDeviceCredential
                  ? t(SecurePlatform.screenLockKey)
                  : t('unlock_with_biometrics'),
            ),
          )
        : null;

    // The current method, an optional way back to the master password, and the other
    // methods under an "or" rule.
    final List<Widget> primary;
    Widget? back;
    final alts = <Widget>[];
    final noUnlockAvailable =
        !hasPassword && !useBiometricPrimary && !usePasskey && !usePin;
    if (useBiometricPrimary) {
      primary = [
        FilledButton.icon(
          key: const Key('unlock.biometric'),
          style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
          onPressed: _busy ? null : _biometric,
          icon: _busy
              ? spinner()
              : Icon(
                  liso.biometricAllowsDeviceCredential
                      ? Symbols.lock_open_rounded
                      : Symbols.fingerprint_rounded,
                ),
          label: Text(
            liso.biometricAllowsDeviceCredential
                ? t(SecurePlatform.screenLockKey)
                : t('unlock_with_biometrics'),
          ),
        ),
      ];
      if (passkeyOption) alts.add(passkeyAlt());
      if (liso.pinUsable) {
        alts.add(pinAlt(() => setState(() => _usePin = true)));
      }
    } else if (usePasskey) {
      primary = [
        FilledButton.icon(
          key: const Key('unlock.passkey'),
          onPressed: _busy ? null : _passkey,
          icon: _busy ? spinner() : const Icon(Symbols.passkey_rounded),
          label: Text(t('unlock_with_passkey')),
        ),
      ];
      if (hasPassword) {
        back = TextButton(
          key: const Key('unlock.use_password'),
          onPressed: _busy
              ? null
              : () => setState(() {
                  _usePasskey = false;
                  _usePin = false;
                }),
          child: Text(t('use_master_password')),
        );
      }
      if (liso.pinUsable) {
        alts.add(
          pinAlt(
            () => setState(() {
              _usePasskey = false;
              _usePin = true;
            }),
          ),
        );
      }
    } else if (usePin) {
      primary = [
        PinPad(
          key: const Key('unlock.pin'),
          controller: _pin,
          busy: _busy,
          error: _pinError,
          onSubmitted: _unlockPin,
        ),
      ];
      if (hasPassword) {
        back = TextButton(
          key: const Key('unlock.use_password'),
          onPressed: _busy
              ? null
              : () => setState(() {
                  _usePin = false;
                  _pinError = null;
                  _pin.clear();
                }),
          child: Text(t('use_master_password')),
        );
      }
      if (passkeyOption) alts.add(passkeyAlt());
    } else if (noUnlockAvailable) {
      primary = [
        Callout(
          key: const Key('unlock.no_method'),
          icon: Symbols.lock_reset_rounded,
          tone: CalloutTone.warning,
          text: liso != null && liso.isLocalOnly
              ? t('forgot_password_local')
              : t('cant_unlock_desc'),
        ),
        const SizedBox(height: 16),
        FilledButton(
          key: const Key('unlock.recover'),
          style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
          onPressed: _busy ? null : _forgot,
          child: Text(t('sign_out')),
        ),
      ];
    } else {
      primary = [
        PasswordField(
          fieldKey: const Key('unlock.password'),
          controller: _pw,
          focusNode: _focus,
          label: t('master_password'),
          autofocus: !_lockedInSession,
          textInputAction: TextInputAction.done,
          onSubmitted: (_) => _unlock(),
        ),
        const SizedBox(height: 16),
        FilledButton(
          key: const Key('unlock.submit'),
          style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
          onPressed: _busy ? null : _unlock,
          child: _busy ? spinner() : Text(t('unlock')),
        ),
      ];
      if (passkeyOption) alts.add(passkeyAlt());
      if (liso != null && liso.pinUsable) {
        alts.add(pinAlt(() => setState(() => _usePin = true)));
      }
    }
    if (biometric != null && !useBiometricPrimary) alts.add(biometric);

    return AuthScaffold(
      showBack: false,
      centered: true,
      header: Padding(
        padding: const EdgeInsets.only(bottom: 28),
        child: Column(
          children: [
            DecoratedBox(
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(22),
                boxShadow: [
                  BoxShadow(
                    color: theme.colorScheme.primary.withValues(alpha: 0.28),
                    blurRadius: 40,
                    spreadRadius: 2,
                  ),
                ],
              ),
              child: const LisoLogo(size: 80),
            ),
            const SizedBox(height: 24),
            Text(
              t('welcome_back'),
              textAlign: TextAlign.center,
              style: theme.textTheme.headlineSmall?.copyWith(
                fontWeight: FontWeight.w700,
                letterSpacing: -0.3,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              noUnlockAvailable
                  ? t('cant_unlock')
                  : useBiometricPrimary || usePasskey
                  ? t('unlock_your_vault')
                  : usePin
                  ? t('enter_your_pin')
                  : passwordDue
                  ? t('quick_unlock_needs_password')
                  : t('please_enter_your_master_password'),
              key: const Key('unlock.prompt'),
              textAlign: TextAlign.center,
              style: theme.textTheme.bodyLarge?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            const AgentWaitingBanner(),
          ],
        ),
      ),
      children: [
        ...primary,
        if (back != null) ...[const SizedBox(height: 8), back],
        if (alts.isNotEmpty) ...[
          const SizedBox(height: 24),
          OrDivider(label: t('or')),
          const SizedBox(height: 16),
          for (var i = 0; i < alts.length; i++) ...[
            if (i > 0) const SizedBox(height: 12),
            alts[i],
          ],
        ],
        if (!noUnlockAvailable) ...[
          const SizedBox(height: 20),
          Center(
            child: TextButton(
              onPressed: _forgot,
              child: Text(
                hasPassword ? t('forgot_password') : t('cant_unlock'),
              ),
            ),
          ),
        ],
      ],
    );
  }
}
