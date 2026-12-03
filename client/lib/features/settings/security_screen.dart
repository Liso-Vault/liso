// SPDX-License-Identifier: AGPL-3.0-only
import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:liso_sdk/liso_sdk.dart';
import 'package:material_ui/material_ui.dart';
import 'package:material_symbols_icons/symbols.dart';

import '../../core/secure_platform.dart';
import '../../l10n/l10n.dart';
import '../../state/providers.dart';
import '../../ui/dialogs.dart';
import '../../ui/humane_time.dart';
import '../../ui/pin_entry.dart';
import '../../ui/snack.dart';
import '../../ui/widgets.dart';
import '../onboarding/create_account_screens.dart';
import '../tray/tray_settings_section.dart';

/// Auto-lock, clipboard clearing, screen protection, biometrics / device passcode, PIN,
/// passkeys (SPEC §4.6), password and recovery phrase. A password change or recovery-phrase
/// rotation turns every quick-unlock method off on this device.
class SecurityScreen extends ConsumerStatefulWidget {
  const SecurityScreen({super.key});

  @override
  ConsumerState<SecurityScreen> createState() => _SecurityScreenState();
}

class _SecurityScreenState extends ConsumerState<SecurityScreen> {
  bool? _bioAvailable;
  bool? _passcodeAvailable;
  bool? _passkeyAvailable;

  /// The PIN slot needs the OS secure store, which the web does not have.
  static const bool _pinAvailable = !kIsWeb;

  @override
  void initState() {
    super.initState();
    final liso = ref.read(lisoProvider).requireValue;
    unawaited(
      liso.biometricAvailable.then((v) {
        if (mounted) setState(() => _bioAvailable = v);
      }),
    );
    unawaited(
      liso.deviceCredentialAvailable.then((v) {
        if (mounted) setState(() => _passcodeAvailable = v);
      }),
    );
    unawaited(
      liso.passkeyAvailable.then((v) {
        if (mounted) setState(() => _passkeyAvailable = v);
      }),
    );
  }

  /// Master password first, then the platform passkey prompt (create, plus one assertion where
  /// the platform does not evaluate PRF at create).
  Future<void> _addPasskey() async {
    if (!await reauthenticate(
          context,
          ref,
          reason: t('add_passkey'),
          requirePassword: true,
        ) ||
        !mounted) {
      return;
    }
    try {
      final info = await ref.read(lisoProvider).requireValue.addPasskey();
      if (info == null || !mounted) return; // cancelled
      setState(() {});
      showSnack(context, t('passkey_added'), kind: SnackKind.success);
    } on LisoPasskeyPrfUnsupportedException {
      if (mounted) {
        showSnack(context, t('passkey_cannot_unlock'), kind: SnackKind.error);
      }
    }
  }

  Future<void> _removePasskey(PasskeyInfo p) async {
    final ok = await confirmDialog(
      context,
      title: t('remove_passkey'),
      message: t('passkey_remove_confirm'),
      confirmLabel: t('remove'),
      destructive: true,
    );
    if (!ok) return;
    await ref.read(lisoProvider).requireValue.removePasskey(p.id);
    if (mounted) {
      setState(() {});
      showSnack(context, t('passkey_removed'));
    }
  }

  /// After a password change or phrase rotation, which remove every quick-unlock slot.
  void _quickUnlockResetNotice(bool hadQuickUnlock, {String? otherwise}) {
    if (!mounted) return;
    setState(() {});
    if (hadQuickUnlock) {
      showSnack(context, t('quick_unlock_reset_after_change'));
    } else if (otherwise != null) {
      showSnack(context, otherwise, kind: SnackKind.success);
    }
  }

  String _seconds(int s) => s == 0
      ? t('never')
      : s < 60
      ? t('n_seconds', args: {'n': '$s'})
      : t('n_minutes', args: {'n': '${s ~/ 60}'});

  Future<int?> _pick(String title, List<int> options, int current) =>
      showDialog<int>(
        context: context,
        builder: (c) => SimpleDialog(
          title: Text(title),
          children: [
            for (final o in options)
              ListTile(
                title: Text(_seconds(o)),
                trailing: o == current
                    ? const Icon(Symbols.check_rounded)
                    : null,
                onTap: () => Navigator.pop(c, o),
              ),
          ],
        ),
      );

  Future<void> _toggleBio(bool on) async {
    final liso = ref.read(lisoProvider).requireValue;
    try {
      if (on) {
        if (!await reauthenticate(
          context,
          ref,
          reason: t('unlock_with_biometrics'),
          requirePassword: true,
        )) {
          return;
        }
        await liso.enableBiometric();
      } else {
        await liso.disableBiometric();
      }
      if (mounted) setState(() {});
    } on Object catch (e) {
      if (mounted) showError(context, e);
    }
  }

  /// Turning the device passcode on needs the master password; turning it off re-creates the
  /// slot biometric-only (or removes it where biometrics are not available).
  Future<void> _togglePasscode(bool on) async {
    final liso = ref.read(lisoProvider).requireValue;
    try {
      if (on) {
        if (!await reauthenticate(
          context,
          ref,
          reason: t('allow_device_passcode'),
          requirePassword: true,
        )) {
          return;
        }
        await liso.setBiometricDeviceCredential(true);
      } else if (_bioAvailable ?? false) {
        await liso.setBiometricDeviceCredential(false);
      } else {
        await liso.disableBiometric();
      }
      if (mounted) setState(() {});
    } on Object catch (e) {
      if (mounted) showError(context, e);
    }
  }

  Future<void> _togglePin(bool on) async {
    final liso = ref.read(lisoProvider).requireValue;
    try {
      if (on) {
        await _setPin();
      } else {
        await liso.disablePin();
      }
      if (mounted) setState(() {});
    } on Object catch (e) {
      if (mounted) showError(context, e);
    }
  }

  /// Master password first, then the new PIN twice.
  Future<void> _setPin() async {
    if (!await reauthenticate(
          context,
          ref,
          reason: t('unlock_with_pin'),
          requirePassword: true,
        ) ||
        !mounted) {
      return;
    }
    final pin = await pinInputDialog(
      context,
      title: t('new_pin'),
      confirmLabel: t('next'),
    );
    if (pin == null || !mounted) return;
    final liso = ref.read(lisoProvider).requireValue;
    final problem = PinPolicy.check(pin, min: liso.pinMinLength);
    if (problem != null) {
      showSnack(
        context,
        pinProblemText(problem, min: liso.pinMinLength),
        kind: SnackKind.error,
      );
      return;
    }
    final again = await pinInputDialog(context, title: t('confirm_pin'));
    if (again == null || !mounted) return;
    if (again != pin) {
      showSnack(context, t('pins_do_not_match'), kind: SnackKind.error);
      return;
    }
    await ref.read(lisoProvider).requireValue.enablePin(pin);
    if (mounted) {
      setState(() {});
      showSnack(context, t('pin_set'), kind: SnackKind.success);
    }
  }

  Future<void> _changePassword() async {
    if (!await reauthenticate(
          context,
          ref,
          reason: t('change_password'),
          requirePassword: true,
        ) ||
        !mounted) {
      return;
    }
    final pw = await textInputDialog(
      context,
      title: t('new_master_password'),
      obscure: true,
      confirmLabel: t('next'),
    );
    if (pw == null || !mounted) return;
    if (pw.length < minPasswordLength) {
      showSnack(
        context,
        t('password_too_short', args: {'min': '$minPasswordLength'}),
        kind: SnackKind.error,
      );
      return;
    }
    final again = await textInputDialog(
      context,
      title: t('confirm_password'),
      obscure: true,
      confirmLabel: t('change'),
    );
    if (again != pw) {
      if (mounted) {
        showSnack(context, t('passwords_do_not_match'), kind: SnackKind.error);
      }
      return;
    }
    final liso = ref.read(lisoProvider).requireValue;
    final hadQuickUnlock = liso.quickUnlockConfigured;
    await liso.changePassword(pw);
    _quickUnlockResetNotice(hadQuickUnlock, otherwise: t('password_changed'));
  }

  Future<void> _rotatePhrase() async {
    final ok = await confirmDialog(
      context,
      title: t('rotate_recovery_phrase'),
      message: t('rotate_recovery_phrase_desc'),
      confirmLabel: t('continue'),
    );
    if (!ok || !mounted) return;
    if (!await reauthenticate(
      context,
      ref,
      reason: t('rotate_recovery_phrase'),
      requirePassword: true,
    )) {
      return;
    }
    final liso = ref.read(lisoProvider).requireValue;
    final hadQuickUnlock = liso.quickUnlockConfigured;
    final phrase = await liso.rotateRecoveryPhrase();
    ref.read(onboardingProvider.notifier).setPhrase(phrase);
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (c) => AlertDialog(
        title: Text(t('new_recovery_phrase')),
        content: SizedBox(
          width: 480,
          child: SingleChildScrollView(
            child: PhraseGrid(words: phrase.split(' ')),
          ),
        ),
        actions: [
          FilledButton(
            onPressed: () => Navigator.pop(c),
            child: Text(t('i_have_written_down_my_seed')),
          ),
        ],
      ),
    );
    ref.read(onboardingProvider.notifier).finish();
    _quickUnlockResetNotice(hadQuickUnlock);
  }

  @override
  Widget build(BuildContext context) {
    final prefs = ref.watch(prefsProvider);
    final liso = ref.watch(lisoOrNullProvider);
    if (liso == null || !liso.isUnlocked) return const Scaffold();
    final android = !kIsWeb && Platform.isAndroid;
    Future<void> guard(Future<void> Function() f) async {
      try {
        await f();
      } on Object catch (e) {
        if (context.mounted) showError(context, e);
      }
    }

    return Scaffold(
      appBar: AppBar(title: Text(t('security'))),
      body: PageBody(
        child: ListView(
          children: [
            SectionTitle(t('lock')),
            ListTile(
              leading: const Icon(Symbols.timer_rounded),
              title: Text(t('auto_lock')),
              subtitle: Text(_seconds(prefs.autoLockSeconds)),
              onTap: () async {
                final v = await _pick(t('auto_lock'), const [
                  60,
                  300,
                  900,
                  3600,
                  0,
                ], prefs.autoLockSeconds);
                if (v != null) setState(() => prefs.autoLockSeconds = v);
              },
            ),
            SwitchListTile(
              secondary: const Icon(Symbols.exit_to_app_rounded),
              title: Text(t('lock_on_background')),
              value: prefs.lockOnBackground,
              onChanged: (v) => setState(() => prefs.lockOnBackground = v),
            ),
            if (_bioAvailable ?? false)
              SwitchListTile(
                secondary: const Icon(Symbols.fingerprint_rounded),
                title: Text(t('unlock_with_biometrics')),
                subtitle: Text(t('unlock_with_biometrics_desc')),
                value: liso.biometricEnabled,
                onChanged: _toggleBio,
              ),
            // Under the biometrics switch; alone on devices with a passcode but no biometrics.
            if ((_passcodeAvailable ?? false) &&
                (liso.biometricEnabled || !(_bioAvailable ?? false)))
              SwitchListTile(
                key: const Key('security.passcode'),
                secondary: const Icon(Symbols.lock_open_rounded),
                title: Text(t('allow_device_passcode')),
                subtitle: Text(t('allow_device_passcode_desc')),
                value: liso.biometricAllowsDeviceCredential,
                onChanged: _togglePasscode,
              ),
            if (_pinAvailable) ...[
              SwitchListTile(
                key: const Key('security.pin'),
                secondary: const Icon(Symbols.dialpad_rounded),
                title: Text(t('unlock_with_pin')),
                // Windows and Linux keep the PIN slot in the system keychain, not in secure
                // hardware: say so, and ask for 8 digits there.
                subtitle: Text(
                  liso.pinStoreIsSoftware
                      ? '${pinProblemText(PinProblem.tooShort, min: liso.pinMinLength)}. '
                            '${t('pin_software_store_note')}'
                      : t('unlock_with_pin_desc'),
                  key: const Key('security.pin_note'),
                ),
                value: liso.pinEnabled,
                onChanged: _togglePin,
              ),
              if (liso.pinEnabled)
                ListTile(
                  key: const Key('security.change_pin'),
                  leading: const Icon(Symbols.pin_rounded),
                  title: Text(t('change_pin')),
                  onTap: () => guard(_setPin),
                ),
            ],
            if ((_passkeyAvailable ?? false) || liso.passkeyEnabled) ...[
              SectionTitle(t('unlock_with_passkey')),
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 4,
                ),
                child: Text(
                  t('unlock_with_passkey_desc'),
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ),
              for (final p in liso.passkeys)
                ListTile(
                  key: Key('security.passkey.${p.id}'),
                  leading: const Icon(Symbols.passkey_rounded),
                  title: Text(p.label.isEmpty ? t('passkey') : p.label),
                  subtitle: Text(
                    t(
                      'passkey_added_on',
                      args: {
                        'date': humaneDate(
                          DateTime.fromMillisecondsSinceEpoch(p.createdAtMs),
                        ),
                      },
                    ),
                  ),
                  trailing: IconButton(
                    key: Key('security.passkey_remove.${p.id}'),
                    tooltip: t('remove_passkey'),
                    icon: const Icon(Symbols.delete_rounded),
                    onPressed: () => guard(() => _removePasskey(p)),
                  ),
                ),
              if (liso.passkeys.isEmpty)
                ListTile(dense: true, title: Text(t('passkey_none'))),
              if (_passkeyAvailable ?? false)
                ListTile(
                  key: const Key('security.add_passkey'),
                  leading: const Icon(Symbols.add_rounded),
                  title: Text(t('add_passkey')),
                  onTap: () => guard(_addPasskey),
                ),
            ],
            SectionTitle(t('privacy')),
            ListTile(
              leading: const Icon(Symbols.content_paste_off_rounded),
              title: Text(t('clipboard_clear')),
              subtitle: Text(_seconds(prefs.clipboardClearSeconds)),
              onTap: () async {
                final v = await _pick(t('clipboard_clear'), const [
                  15,
                  30,
                  60,
                  0,
                ], prefs.clipboardClearSeconds);
                if (v != null) {
                  setState(() => prefs.clipboardClearSeconds = v);
                  ref.read(clipboardProvider).seconds = v;
                }
              },
            ),
            if (android)
              SwitchListTile(
                secondary: const Icon(Symbols.screenshot_monitor_rounded),
                title: Text(t('secure_screen')),
                subtitle: Text(t('secure_screen_desc')),
                value: prefs.secureScreen,
                onChanged: (v) {
                  setState(() => prefs.secureScreen = v);
                  unawaited(SecurePlatform.setSecureScreen(v));
                },
              ),
            const TraySettingsSection(), // desktop only
            SectionTitle(t('master_password')),
            ListTile(
              leading: const Icon(Symbols.password_rounded),
              title: Text(t('change_password')),
              onTap: () => guard(_changePassword),
            ),
            ListTile(
              leading: const Icon(Symbols.autorenew_rounded),
              title: Text(t('rotate_recovery_phrase')),
              subtitle: Text(t('rotate_recovery_phrase_hint')),
              onTap: () => guard(_rotatePhrase),
            ),
          ],
        ),
      ),
    );
  }
}
