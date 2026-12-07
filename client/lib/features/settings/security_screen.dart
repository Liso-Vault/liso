// SPDX-License-Identifier: AGPL-3.0-only
import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:liso_sdk/liso_sdk.dart';
import 'package:liso_windows_hello/liso_windows_hello.dart';
import 'package:material_ui/material_ui.dart';
import 'package:material_symbols_icons/symbols.dart';

import '../../app/deferred_load.dart';
import '../../core/emergency_kit.dart' deferred as kit;
import '../../core/passkeys/passkey_errors.dart';
import '../../core/file_io.dart';
import '../../core/secure_platform.dart';
import '../../l10n/l10n.dart';
import '../../state/providers.dart';
import '../../state/vault_repository.dart';
import '../../ui/adaptive_sheet.dart';
import '../../ui/dialogs.dart';
import '../../ui/humane_time.dart';
import '../../ui/pin_entry.dart';
import '../../ui/snack.dart';
import '../../ui/widgets.dart';
import '../agents/remote_approvals_widgets.dart';
import '../autofill/autofill_controller.dart';
import '../files/files_screen.dart'
    show filesFolderProvider, filesVaultProvider;
import '../onboarding/create_account_screens.dart';
import '../tray/tray_settings_section.dart';
import '../vault/vault_state.dart'
    show revealedProtectedProvider, selectedItemProvider, vaultFilterProvider;
import 'rotate_phrase.dart';
import 'settings_tiles.dart';
import '../../ui/insets.dart';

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

  /// The account's device name, unless it is the "localhost" that sandboxed mobile apps
  /// reported as their host name before.
  String? _usableDeviceName(Liso liso) {
    final d = liso.account?.deviceName?.trim();
    return d == null || d.isEmpty || d.toLowerCase() == 'localhost' ? null : d;
  }

  String _defaultPasskeyLabel(Liso liso) {
    final device = _usableDeviceName(liso);
    if (device != null) return device;
    if (kIsWeb) return 'Web Passkey';
    if (Platform.isIOS) return 'iPhone';
    if (Platform.isMacOS) return 'Mac';
    if (Platform.isAndroid) return 'Android';
    if (Platform.isWindows) return 'Windows';
    if (Platform.isLinux) return 'Linux';
    return '';
  }

  List<String> _passkeySuggestions(Liso liso) {
    final suggestions = <String>[];
    final device = _usableDeviceName(liso);
    if (device != null) suggestions.add(device);
    if (!kIsWeb && (Platform.isIOS || Platform.isMacOS)) {
      suggestions.addAll(const ['iCloud Keychain', 'iPhone', 'Mac']);
    } else if (!kIsWeb && Platform.isAndroid) {
      suggestions.addAll(const ['Google Password Manager', 'Android']);
    } else if (kIsWeb) {
      suggestions.addAll(const ['Browser Passkey', 'Laptop']);
    }
    suggestions.addAll(const ['YubiKey', 'Work', 'Personal']);
    // Deduplicate while preserving order.
    return suggestions.toSet().take(5).toList();
  }

  /// Master password first, then the platform passkey prompt (create, plus one assertion where
  /// the platform does not evaluate PRF at create).
  Future<void> _addPasskey() async {
    if (!await reauthenticate(
          context,
          ref,
          reason: t('add_passkey'),
          level: ReauthLevel.strong,
        ) ||
        !mounted) {
      return;
    }
    final liso = ref.read(lisoProvider).requireValue;
    try {
      final info = await liso.addPasskey(label: _defaultPasskeyLabel(liso));
      if (info == null || !mounted) return; // cancelled
      setState(() {});
      showSnack(context, t('passkey_added'), kind: SnackKind.success);
    } on LisoPasskeyPrfUnsupportedException {
      if (mounted) {
        showSnack(context, t('passkey_cannot_unlock'), kind: SnackKind.error);
      }
    } on PasskeyPlatformException catch (e) {
      if (!mounted) return;
      final android = !kIsWeb && Platform.isAndroid;
      switch (e.failure) {
        case PasskeyFailure.noProvider:
          showSnack(
            context,
            t('passkey_no_provider'),
            kind: SnackKind.error,
            actionLabel: android ? t('settings') : null,
            onAction: android
                ? () => unawaited(
                    ref
                        .read(autofillBridgeProvider)
                        .openPasskeyProviderSettings(),
                  )
                : null,
          );
        case PasskeyFailure.domainNotAssociated:
          showSnack(
            context,
            t('passkey_domain_not_associated'),
            kind: SnackKind.error,
          );
        case PasskeyFailure.createFailed:
          showSnack(
            context,
            t('passkey_create_failed', args: {'code': e.code}),
            kind: SnackKind.error,
            actionLabel: android ? t('settings') : null,
            onAction: android
                ? () => unawaited(
                    ref
                        .read(autofillBridgeProvider)
                        .openPasskeyProviderSettings(),
                  )
                : null,
          );
      }
    } on LisoPasskeyException catch (e) {
      if (mounted) {
        showSnack(context, e.message, kind: SnackKind.error);
      }
    }
  }

  Future<void> _renamePasskey(PasskeyInfo p) async {
    final liso = ref.read(lisoProvider).requireValue;
    final nextName = await showAdaptiveSheet<String>(
      context,
      builder: (c) => _RenamePasskeySheet(
        passkey: p,
        suggestions: _passkeySuggestions(liso),
      ),
    );
    if (nextName == null || !mounted) return;
    final updated = await liso.renamePasskey(p.id, nextName);
    if (updated != null && mounted) {
      setState(() {});
      showSnack(context, t('passkey_renamed'), kind: SnackKind.success);
    }
  }

  /// Returns true if removing a local unlock method on a passwordless account would leave
  /// no durable unlock method. A PIN alone does not count as durable because 5 wrong tries
  /// permanently delete the PIN slot (SPEC §4.5).
  bool _wouldLeaveNoUnlockMethod(
    Liso liso, {
    bool removingBiometric = false,
    bool removingPin = false,
    bool removingPasskey = false,
  }) {
    if (liso.hasPassword) return false;
    final hasBio = liso.biometricEnabled && !removingBiometric;
    final passkeyCount = liso.passkeys.length - (removingPasskey ? 1 : 0);
    if (removingPin) {
      // Disabling PIN is only blocked if neither biometrics nor a passkey is active.
      return !hasBio && passkeyCount <= 0;
    }
    return !hasBio && passkeyCount <= 0;
  }

  Future<void> _removePasskey(PasskeyInfo p) async {
    final liso = ref.read(lisoProvider).requireValue;
    if (_wouldLeaveNoUnlockMethod(liso, removingPasskey: true)) {
      showSnack(
        context,
        t('last_unlock_method_warning'),
        kind: SnackKind.error,
      );
      return;
    }
    final ok = await confirmDialog(
      context,
      title: t('remove_passkey'),
      message: t('passkey_remove_confirm'),
      confirmLabel: t('remove'),
      destructive: true,
    );
    if (!ok) return;
    await liso.removePasskey(p.id);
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

  /// Lengthening the interval weakens a safety net, so it needs the master password;
  /// shortening it needs nothing.
  Future<void> _pickQuickUnlockFreshness() async {
    final liso = ref.read(lisoProvider).requireValue;
    final current = liso.quickUnlockFreshness;
    final days = await showAdaptiveSheet<int>(
      context,
      title: t('quick_unlock_interval'),
      builder: (c) => ListView(
        shrinkWrap: true,
        padding: const EdgeInsets.only(bottom: 16),
        children: [
          for (final d in PinPolicy.freshnessChoices)
            ListTile(
              key: Key('security.quick_unlock_interval.${d.inDays}'),
              contentPadding: const EdgeInsets.symmetric(horizontal: 24),
              title: Text(
                t('n_days', args: {'n': '${d.inDays}'}),
                style: Theme.of(c).textTheme.titleMedium?.copyWith(
                  fontWeight: d == current ? FontWeight.w700 : FontWeight.w500,
                ),
              ),
              trailing: d == current
                  ? Icon(
                      Symbols.check_rounded,
                      color: Theme.of(c).colorScheme.primary,
                    )
                  : null,
              onTap: () => Navigator.pop(c, d.inDays),
            ),
        ],
      ),
    );
    if (days == null || !mounted) return;
    final value = Duration(days: days);
    if (value == current) return;
    if (value > current &&
        !await reauthenticate(
          context,
          ref,
          reason: t('quick_unlock_interval'),
          level: ReauthLevel.password,
        )) {
      return;
    }
    await liso.setQuickUnlockFreshness(value);
    if (mounted) setState(() {});
  }

  Future<int?> _pick(String title, List<int> options, int current) =>
      showAdaptiveSheet<int>(
        context,
        title: title,
        builder: (c) => ListView(
          shrinkWrap: true,
          padding: const EdgeInsets.only(bottom: 16),
          children: [
            for (final o in options)
              ListTile(
                contentPadding: const EdgeInsets.symmetric(horizontal: 24),
                title: Text(
                  _seconds(o),
                  style: Theme.of(c).textTheme.titleMedium?.copyWith(
                    fontWeight: o == current
                        ? FontWeight.w700
                        : FontWeight.w500,
                  ),
                ),
                trailing: o == current
                    ? Icon(
                        Symbols.check_rounded,
                        color: Theme.of(c).colorScheme.primary,
                      )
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
          level: ReauthLevel.strong,
        )) {
          return;
        }
        await liso.enableBiometric();
      } else {
        if (_wouldLeaveNoUnlockMethod(liso, removingBiometric: true)) {
          showSnack(
            context,
            t('last_unlock_method_warning'),
            kind: SnackKind.error,
          );
          return;
        }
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
          reason: t(
            SecurePlatform.windowsHello
                ? 'unlock_with_windows_hello'
                : 'allow_device_passcode',
          ),
          level: ReauthLevel.password,
        )) {
          return;
        }
        try {
          await liso.setBiometricDeviceCredential(true);
        } on WindowsHelloException catch (e) {
          if (e.status != WindowsHelloStatus.cancelled) rethrow;
          if (mounted) setState(() {});
          return; // the user closed the Windows Hello prompt
        }
      } else if (_bioAvailable ?? false) {
        if (!liso.hasPassword && ref.read(phraseUnconfirmedProvider)) {
          final ok = await confirmDialog(
            context,
            title: t('allow_device_passcode'),
            message: t('biometry_only_lockout_warning'),
            confirmLabel: t('continue'),
            destructive: true,
          );
          if (!ok) return;
        }
        await liso.setBiometricDeviceCredential(false);
      } else {
        if (_wouldLeaveNoUnlockMethod(liso, removingBiometric: true)) {
          showSnack(
            context,
            t('last_unlock_method_warning'),
            kind: SnackKind.error,
          );
          return;
        }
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
        if (_wouldLeaveNoUnlockMethod(liso, removingPin: true)) {
          showSnack(
            context,
            t('last_unlock_method_warning'),
            kind: SnackKind.error,
          );
          return;
        }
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
          level: ReauthLevel.password,
        ) ||
        !mounted) {
      return;
    }
    final pin = await pinSetupDialog(
      context,
      minLength: ref.read(lisoProvider).requireValue.pinMinLength,
    );
    if (pin == null || !mounted) return;
    await ref.read(lisoProvider).requireValue.enablePin(pin);
    if (mounted) {
      setState(() {});
      showSnack(context, t('pin_set'), kind: SnackKind.success);
    }
  }

  Future<void> _setOrChangePassword() async {
    final liso = ref.read(lisoProvider).requireValue;
    if (!liso.hasPassword) {
      if (!await reauthenticate(
            context,
            ref,
            reason: t('set_master_password'),
          ) ||
          !mounted) {
        return;
      }
      await promptSetMasterPassword(context, ref);
      if (mounted) setState(() {});
      return;
    }
    await _changePassword();
  }

  Future<void> _backupPhrase() async {
    if (await backupRecoveryPhraseFlow(context, ref) && mounted) {
      setState(() {});
    }
  }

  Future<void> _changePassword() async {
    if (!await reauthenticate(
          context,
          ref,
          reason: t('change_password'),
          level: ReauthLevel.password,
        ) ||
        !mounted) {
      return;
    }
    final pw = await textInputDialog(
      context,
      title: t('new_master_password'),
      obscure: true,
      confirmLabel: t('next'),
      textInputAction: TextInputAction.next,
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
    if (again == null || !mounted) return;
    if (again != pw) {
      if (mounted) {
        showSnack(context, t('passwords_do_not_match'), kind: SnackKind.error);
      }
      return;
    }
    final liso = ref.read(lisoProvider).requireValue;
    final hadQuickUnlock = liso.quickUnlockConfigured;
    // Argon2 plus a server round trip: show progress and block a second change meanwhile.
    await runWithProgress(
      context,
      t('changing_password'),
      () => liso.changePassword(pw),
    );
    _quickUnlockResetNotice(hadQuickUnlock, otherwise: t('password_changed'));
  }

  Future<void> _rotatePhrase() async {
    if (await rotateRecoveryPhraseFlow(context, ref) && mounted) {
      setState(() {});
    }
  }

  /// Verifies the user's written recovery phrase against this account's recovery slot and
  /// generates a fresh Emergency Kit PDF on device (the phrase is never stored).
  Future<void> _exportEmergencyKit() async {
    if (!await reauthenticate(
          context,
          ref,
          reason: t('view_emergency_kit'),
          level: ReauthLevel.password,
        ) ||
        !mounted) {
      return;
    }
    final entered = await textInputDialog(
      context,
      title: t('view_emergency_kit'),
      label: t('recovery_phrase'),
      confirmLabel: t('save_emergency_kit'),
      autocorrect: false,
      enableSuggestions: false,
      monospace: true,
    );
    if (entered == null || entered.trim().isEmpty || !mounted) return;
    final liso = ref.read(lisoProvider).requireValue;
    final normalized = entered
        .trim()
        .toLowerCase()
        .split(RegExp(r'\s+'))
        .join(' ');
    final ok = await liso.verifyRecoveryPhrase(normalized);
    if (!mounted) return;
    if (!ok) {
      showSnack(context, t('invalid_recovery_phrase'), kind: SnackKind.error);
      return;
    }
    if (!await loadDeferred(context, kit.loadLibrary) || !mounted) return;
    final bytes = await kit.buildEmergencyKit(
      phrase: normalized,
      lisoId: liso.lisoId,
      server: liso.account?.serverUrl ?? t('local_only'),
      createdAt: DateTime.now(),
    );
    if (await saveBytes(
          'Liso-Emergency-Kit.pdf',
          bytes,
          mime: 'application/pdf',
        ) &&
        mounted) {
      showSnack(context, t('save_successful'), kind: SnackKind.success);
    }
  }

  void _resetTravelSelections() {
    ref.read(selectedItemProvider.notifier).select(null);
    ref.read(vaultFilterProvider.notifier).set(const ItemFilter());
    ref.read(filesVaultProvider.notifier).set(null);
    ref.read(filesFolderProvider.notifier).set(null);
    ref.invalidate(revealedProtectedProvider);
  }

  Future<void> _toggleTravelMode(bool enable) async {
    final liso = ref.read(lisoProvider).requireValue;
    if (!enable) {
      if (!await reauthenticate(
        context,
        ref,
        reason: t('travel_mode_disable_auth'),
        level: ReauthLevel.password,
      )) {
        return;
      }
      await liso.travelMode.disable();
    } else {
      await liso.travelMode.enable();
      _resetTravelSelections();
    }
    if (mounted) {
      ref.read(vaultRevisionProvider.notifier).bump();
      setState(() {});
      showSnack(
        context,
        enable ? t('travel_mode_on') : t('travel_mode_off'),
        kind: SnackKind.success,
      );
    }
  }

  Future<void> _manageTravelVaults() async {
    final liso = ref.read(lisoProvider).requireValue;
    // Security: when Travel Mode is ON, require master password re-authentication before
    // revealing hidden vault names or modifying the Travel-Safe allowlist.
    if (liso.travelMode.isEnabled) {
      if (!await reauthenticate(
        context,
        ref,
        reason: t('travel_mode_disable_auth'),
        level: ReauthLevel.password,
      )) {
        return;
      }
      if (!mounted) return;
    }
    final vaults = ref.read(allVaultsProvider);
    await showAdaptiveSheet<void>(
      context,
      title: t('travel_safe_vaults'),
      builder: (c) => StatefulBuilder(
        builder: (c, setDlg) => Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Flexible(
              child: ListView(
                shrinkWrap: true,
                children: [
                  for (final (v, name) in vaults)
                    CheckboxListTile(
                      value: liso.travelMode.isVaultSafe(v.vaultId),
                      title: Text(name),
                      onChanged: (val) async {
                        await liso.travelMode.setVaultSafe(
                          v.vaultId,
                          safe: val == true,
                        );
                        if (liso.travelMode.isEnabled) {
                          _resetTravelSelections();
                        }
                        ref.read(vaultRevisionProvider.notifier).bump();
                        setDlg(() {});
                        if (mounted) setState(() {});
                      },
                    ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 8, 24, 16),
              child: Align(
                alignment: Alignment.centerRight,
                child: FilledButton(
                  onPressed: () => Navigator.pop(c),
                  child: Text(t('done')),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final prefs = ref.watch(prefsProvider);
    ref.watch(vaultRevisionProvider);
    final liso = ref.watch(lisoOrNullProvider);
    if (liso == null || !liso.isUnlocked) return const Scaffold();
    final android = !kIsWeb && Platform.isAndroid;
    final scheme = Theme.of(context).colorScheme;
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
          padding: EdgeInsets.only(bottom: bottomInset(context, extra: 40)),
          children: [
            SettingsSection(
              title: t('lock'),
              topPadding: 12,
              children: [
                SettingsRow(
                  icon: Symbols.timer_rounded,
                  title: t('auto_lock'),
                  trailingValue: _seconds(prefs.autoLockSeconds),
                  onTap: () async {
                    final v = await _pick(t('auto_lock'), const [
                      60,
                      300,
                      900,
                      3600,
                      0,
                    ], prefs.autoLockSeconds);
                    if (v != null) {
                      setState(() => prefs.autoLockSeconds = v);
                      ref.read(lockPrefsRevisionProvider.notifier).bump();
                    }
                  },
                ),
                SettingsSwitchRow(
                  icon: Symbols.exit_to_app_rounded,
                  title: t('lock_on_background'),
                  value: prefs.lockOnBackground,
                  onChanged: (v) => setState(() => prefs.lockOnBackground = v),
                ),
                if (_bioAvailable ?? false)
                  SettingsSwitchRow(
                    icon: Symbols.fingerprint_rounded,
                    title: t('unlock_with_biometrics'),
                    subtitle: t('unlock_with_biometrics_desc'),
                    badgeColor: SettingsAccent.emerald(context),
                    value: liso.biometricEnabled,
                    onChanged: _toggleBio,
                  ),
                // Under the biometrics switch; alone on devices with a passcode but no biometrics.
                if ((_passcodeAvailable ?? false) &&
                    (liso.biometricEnabled || !(_bioAvailable ?? false)))
                  SettingsSwitchRow(
                    tileKey: const Key('security.passcode'),
                    icon: Symbols.lock_open_rounded,
                    // Windows: Windows Hello, which always accepts its PIN too.
                    title: SecurePlatform.windowsHello
                        ? t('unlock_with_windows_hello')
                        : t('allow_device_passcode'),
                    subtitle: SecurePlatform.windowsHello
                        ? t('unlock_with_windows_hello_desc')
                        : t('allow_device_passcode_desc'),
                    badgeColor: SettingsAccent.emerald(context),
                    value: liso.biometricAllowsDeviceCredential,
                    onChanged: _togglePasscode,
                  ),
                if (_pinAvailable) ...[
                  SettingsSwitchRow(
                    tileKey: const Key('security.pin'),
                    icon: Symbols.dialpad_rounded,
                    title: t('unlock_with_pin'),
                    // Windows and Linux keep the PIN slot in the system keychain, not in secure
                    // hardware: say so, with the PIN length.
                    subtitle: liso.pinStoreIsSoftware
                        ? '${pinProblemText(PinProblem.tooShort, min: liso.pinMinLength)}. '
                              '${t('pin_software_store_note')}'
                        : t('unlock_with_pin_desc'),
                    subtitleKey: const Key('security.pin_note'),
                    badgeColor: SettingsAccent.blue(context),
                    value: liso.pinEnabled,
                    onChanged: _togglePin,
                  ),
                  if (liso.pinEnabled)
                    SettingsRow(
                      tileKey: const Key('security.change_pin'),
                      icon: Symbols.pin_rounded,
                      title: t('change_pin'),
                      badgeColor: SettingsAccent.blue(context),
                      onTap: () => guard(_setPin),
                    ),
                ],
                // PIN, passkey and device-passcode unlock expire without the master password.
                if (liso.hasPassword &&
                    (liso.pinEnabled ||
                        liso.passkeyEnabled ||
                        liso.biometricAllowsDeviceCredential))
                  SettingsRow(
                    tileKey: const Key('security.quick_unlock_interval'),
                    icon: Symbols.event_repeat_rounded,
                    title: t('quick_unlock_interval'),
                    subtitle: t('quick_unlock_interval_desc'),
                    trailingValue: t(
                      'n_days',
                      args: {'n': '${liso.quickUnlockFreshness.inDays}'},
                    ),
                    onTap: () => guard(_pickQuickUnlockFreshness),
                  ),
              ],
            ),
            if ((_passkeyAvailable ?? false) || liso.passkeyEnabled) ...[
              SettingsSectionHeader(t('unlock_with_passkey')),
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 10),
                child: Text(
                  t('unlock_with_passkey_desc'),
                  style: Theme.of(context).textTheme.bodySmall
                      ?.copyWith(color: scheme.onSurfaceVariant, height: 1.35),
                ),
              ),
              SettingsSection(
                topPadding: 0,
                children: [
                  for (final p in liso.passkeys)
                    SettingsRow(
                      tileKey: Key('security.passkey.${p.id}'),
                      icon: Symbols.passkey_rounded,
                      badgeColor: SettingsAccent.emerald(context),
                      title: p.label.isEmpty ? t('passkey') : p.label,
                      subtitle:
                          '${t('passkey_added_on', args: {'date': humaneDate(DateTime.fromMillisecondsSinceEpoch(p.createdAtMs))})} · ${p.rpId}',
                      onTap: () => guard(() => _renamePasskey(p)),
                      trailing: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          IconButton(
                            key: Key('security.passkey_rename.${p.id}'),
                            tooltip: t('rename_passkey'),
                            icon: const Icon(Symbols.edit_rounded, size: 20),
                            onPressed: () => guard(() => _renamePasskey(p)),
                          ),
                          IconButton(
                            key: Key('security.passkey_remove.${p.id}'),
                            tooltip: t('remove_passkey'),
                            icon: Icon(
                              Symbols.delete_rounded,
                              size: 20,
                              color: scheme.onSurfaceVariant,
                            ),
                            onPressed: () => guard(() => _removePasskey(p)),
                          ),
                        ],
                      ),
                    ),
                  if (liso.passkeys.isEmpty)
                    Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 20,
                        vertical: 10,
                      ),
                      child: Text(
                        t('passkey_none'),
                        style: Theme.of(context).textTheme.bodyMedium
                            ?.copyWith(color: scheme.onSurfaceVariant),
                      ),
                    ),
                  if (_passkeyAvailable ?? false)
                    SettingsRow(
                      tileKey: const Key('security.add_passkey'),
                      icon: Symbols.add_rounded,
                      badgeColor: scheme.primary,
                      title: t('add_passkey'),
                      subtitle: t('passkey_add_desc'),
                      onTap: () => guard(_addPasskey),
                    ),
                ],
              ),
            ],
            SettingsSection(
              title: t('privacy'),
              children: [
                SettingsRow(
                  icon: Symbols.content_paste_off_rounded,
                  title: t('clipboard_clear'),
                  trailingValue: _seconds(prefs.clipboardClearSeconds),
                  badgeColor: SettingsAccent.violet(context),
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
                  SettingsSwitchRow(
                    icon: Symbols.screenshot_monitor_rounded,
                    title: t('secure_screen'),
                    subtitle: t('secure_screen_desc'),
                    badgeColor: SettingsAccent.violet(context),
                    value: prefs.secureScreen,
                    onChanged: (v) {
                      setState(() => prefs.secureScreen = v);
                      unawaited(SecurePlatform.setSecureScreen(v));
                    },
                  ),
                SettingsSwitchRow(
                  tileKey: const Key('security.travel_mode'),
                  icon: Symbols.flight_takeoff_rounded,
                  title: t('travel_mode'),
                  subtitle: t('travel_mode_desc'),
                  badgeColor: SettingsAccent.blue(context),
                  value: liso.travelMode.isEnabled,
                  onChanged: (v) => guard(() => _toggleTravelMode(v)),
                ),
                SettingsRow(
                  tileKey: const Key('security.travel_vaults'),
                  icon: Symbols.luggage_rounded,
                  title: t('travel_safe_vaults'),
                  trailingValue: formatCount(
                    liso.travelMode.safeVaultIds.length,
                  ),
                  badgeColor: SettingsAccent.blue(context),
                  onTap: () => guard(_manageTravelVaults),
                ),
              ],
            ),
            const TraySettingsSection(), // desktop only
            const AgentApprovalsSection(), // server accounts with approvals
            SettingsSection(
              title: t('master_password'),
              children: [
                SettingsRow(
                  tileKey: liso.hasPassword
                      ? const Key('security.change_password')
                      : const Key('security.set_password'),
                  icon: Symbols.password_rounded,
                  title: liso.hasPassword
                      ? t('change_password')
                      : t('set_master_password'),
                  subtitle: liso.hasPassword
                      ? null
                      : t('add_master_password_short_desc'),
                  badgeColor: SettingsAccent.amber(context),
                  onTap: () => guard(_setOrChangePassword),
                ),
                if (ref.watch(phraseUnconfirmedProvider))
                  SettingsRow(
                    tileKey: const Key('security.backup_phrase'),
                    icon: Symbols.key_rounded,
                    title: t('backup_recovery_phrase'),
                    subtitle: t('backup_recovery_phrase_short_desc'),
                    badgeColor: SettingsAccent.amber(context),
                    onTap: () => guard(_backupPhrase),
                  ),
                SettingsRow(
                  tileKey: const Key('security.emergency_kit'),
                  icon: Symbols.health_and_safety_rounded,
                  title: t('view_emergency_kit'),
                  subtitle: t('view_emergency_kit_desc'),
                  badgeColor: SettingsAccent.emerald(context),
                  onTap: () => guard(_exportEmergencyKit),
                ),
                SettingsRow(
                  icon: Symbols.autorenew_rounded,
                  title: t('rotate_recovery_phrase'),
                  subtitle: t('rotate_recovery_phrase_hint'),
                  badgeColor: SettingsAccent.rose(context),
                  onTap: () => guard(_rotatePhrase),
                ),
              ],
            ),
            // Read-only: every account is post-quantum (SPEC v2.2), so there is nothing to
            // switch or upgrade.
            SettingsSection(
              children: [
                SettingsRow(
                  tileKey: const Key('security.post_quantum'),
                  icon: Symbols.verified_user_rounded,
                  title: t('post_quantum_protection'),
                  subtitle: t('post_quantum_protection_desc'),
                  trailingValue: t('post_quantum_on'),
                  showChevron: false,
                  badgeColor: SettingsAccent.emerald(context),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// Adaptive bottom sheet / dialog for renaming an enrolled passkey with one-tap suggestions.
class _RenamePasskeySheet extends StatefulWidget {
  const _RenamePasskeySheet({required this.passkey, required this.suggestions});

  final PasskeyInfo passkey;
  final List<String> suggestions;

  @override
  State<_RenamePasskeySheet> createState() => _RenamePasskeySheetState();
}

class _RenamePasskeySheetState extends State<_RenamePasskeySheet> {
  late final TextEditingController _controller;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.passkey.label);
    _controller.selection = TextSelection(
      baseOffset: 0,
      extentOffset: _controller.text.length,
    );
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() {
    Navigator.of(context).pop(_controller.text.trim());
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final added = humaneDate(
      DateTime.fromMillisecondsSinceEpoch(widget.passkey.createdAtMs),
    );

    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(24, 12, 24, 24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              SettingsIconBadge(
                icon: Symbols.passkey_rounded,
                color: SettingsAccent.emerald(context),
                size: 44,
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      t('rename_passkey'),
                      style: theme.textTheme.titleLarge?.copyWith(
                        fontWeight: FontWeight.w700,
                        letterSpacing: -0.2,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '${widget.passkey.rpId} · $added',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              IconButton(
                onPressed: () => Navigator.of(context).pop(),
                icon: const Icon(Symbols.close_rounded),
              ),
            ],
          ),
          const SizedBox(height: 20),
          ValueListenableBuilder<TextEditingValue>(
            valueListenable: _controller,
            builder: (context, value, _) => TextField(
              key: const Key('security.passkey_rename.input'),
              controller: _controller,
              autofocus: true,
              maxLength: 60,
              textCapitalization: TextCapitalization.words,
              textInputAction: TextInputAction.done,
              onSubmitted: (_) => _submit(),
              decoration: InputDecoration(
                labelText: t('passkey_name'),
                hintText: t('passkey_name_hint'),
                counterText: '',
                suffixIcon: value.text.isEmpty
                    ? null
                    : IconButton(
                        tooltip: t('clear'),
                        icon: const Icon(Symbols.close_rounded, size: 18),
                        onPressed: _controller.clear,
                      ),
              ),
            ),
          ),
          if (widget.suggestions.isNotEmpty) ...[
            const SizedBox(height: 14),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final label in widget.suggestions)
                  ValueListenableBuilder<TextEditingValue>(
                    valueListenable: _controller,
                    builder: (context, value, _) {
                      final active = value.text.trim() == label;
                      return ChoiceChip(
                        label: Text(label),
                        selected: active,
                        onSelected: (_) {
                          _controller
                            ..text = label
                            ..selection = TextSelection.collapsed(
                              offset: label.length,
                            );
                        },
                      );
                    },
                  ),
              ],
            ),
          ],
          const SizedBox(height: 24),
          FilledButton(
            key: const Key('security.passkey_rename.save'),
            onPressed: _submit,
            child: Text(t('save')),
          ),
          const SizedBox(height: 8),
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: Text(t('cancel')),
          ),
        ],
      ),
    );
  }
}
