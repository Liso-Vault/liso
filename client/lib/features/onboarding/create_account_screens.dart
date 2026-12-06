// SPDX-License-Identifier: AGPL-3.0-only
import 'dart:async';
import 'dart:io' show Platform;
import 'dart:math';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:liso_sdk/liso_sdk.dart';
import 'package:material_ui/material_ui.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:printing/printing.dart' deferred as printing;

import '../../app/deferred_load.dart';
import '../../core/emergency_kit.dart' deferred as kit;
import '../../core/file_io.dart';
import '../../core/secure_platform.dart';
import '../../core/strength.dart';
import '../../l10n/l10n.dart';
import '../../state/providers.dart';
import '../../ui/dialogs.dart';
import '../../ui/snack.dart';
import '../../ui/theme.dart';
import '../../ui/widgets.dart';
import 'onboarding_layout.dart';
import 'server_mode_screen.dart';

const int minPasswordLength = 8;

String _deviceLockButtonLabel() {
  if (!kIsWeb && Platform.isIOS) return t('continue_with_device_lock_ios');
  if (!kIsWeb && Platform.isMacOS) return t('continue_with_device_lock_macos');
  return t('continue_with_device_lock');
}

/// Screen-lock sign-up and setup. Not Windows Hello: a Windows account starts with a master
/// password (or a passkey) and can turn Windows Hello on later in Security settings, so a reset
/// Windows Hello never leaves an account with nothing but the recovery phrase.
Future<bool> _onboardingDeviceLockAvailable(Liso liso) async =>
    !SecurePlatform.windowsHello && await liso.deviceCredentialAvailable;

IconData _deviceLockIcon() {
  if (!kIsWeb && Platform.isIOS) return Symbols.face_rounded;
  return Symbols.fingerprint_rounded;
}

String _defaultPasskeyDeviceLabel() {
  if (kIsWeb) return 'Web Passkey';
  if (Platform.isIOS) return 'iPhone';
  if (Platform.isMacOS) return 'Mac';
  if (Platform.isAndroid) return 'Android';
  if (Platform.isWindows) return 'Windows';
  return 'Passkey';
}

/// Platform-adaptive fast-start onboarding (Step 2): on devices with hardware-backed screen
/// lock / biometrics (iOS, Android, macOS), offers 1-tap Screen Lock fast-start with Master
/// Password and Passkey as secondary options. On platforms without hardware screen lock
/// (Windows, Linux, Web), renders [CreatePasswordScreen] directly (with Passkey if available).
/// Recovery phrase backup is deferred until after entering the vault.
class SecureVaultScreen extends ConsumerStatefulWidget {
  const SecureVaultScreen({super.key});

  @override
  ConsumerState<SecureVaultScreen> createState() => _SecureVaultScreenState();
}

class _SecureVaultScreenState extends ConsumerState<SecureVaultScreen> {
  bool? _deviceLockAvailable;
  bool? _passkeyAvailable;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    final liso = ref.read(lisoProvider).requireValue;
    unawaited(
      _onboardingDeviceLockAvailable(liso).then((v) {
        if (mounted) setState(() => _deviceLockAvailable = v);
      }),
    );
    unawaited(
      liso.passkeyAvailable.then((v) {
        if (mounted) setState(() => _passkeyAvailable = v);
      }),
    );
  }

  /// Rolls back a newly created passwordless account whose local unlock enrollment was
  /// cancelled or failed: deletes the server account (falling back to local sign-out) and
  /// resets onboarding in-progress state only after the account is gone, so the router does
  /// not redirect to `/onboarding/device-unlock` while the unfinished account is still unlocked.
  Future<void> _rollbackUnfinishedAccount(
    Liso liso,
    OnboardingController onboarding,
    bool created,
  ) async {
    try {
      if (created && !liso.hasLocalUnlockMethod) {
        try {
          await liso.deleteAccount();
        } on Object {
          try {
            await liso.signOut();
          } on Object {
            // ignore cleanup failure
          }
        }
      }
    } finally {
      onboarding.abortAttempt();
    }
  }

  Future<void> _createWithDeviceLock() async {
    if (_busy) return;
    setState(() => _busy = true);
    final liso = ref.read(lisoProvider).requireValue;
    final codes = ref.read(registrationCodesProvider);
    final onboarding = ref.read(onboardingProvider.notifier);
    final pending = ref.read(phraseUnconfirmedProvider.notifier);
    final sessionPhrase = ref.read(sessionBackupPhraseProvider.notifier);
    final migrating = ref.read(onboardingProvider).isMigrating;
    var created = false;
    try {
      onboarding.begin();
      final phrase = await liso.createAccount(
        setupCode: codes.setupCode,
        inviteCode: codes.inviteCode,
        vaultName: t('personal'),
      );
      created = true;
      await liso.enableBiometric(allowDeviceCredential: true);
      pending.markPending();
      sessionPhrase.set(phrase);
      unawaited(HapticFeedback.mediumImpact()); // account created
      if (migrating) {
        onboarding.setResumeLocation('/onboarding/migrate');
        if (mounted) context.go('/onboarding/migrate');
      } else {
        onboarding.finish();
      }
    } on Object catch (e) {
      await _rollbackUnfinishedAccount(liso, onboarding, created);
      if (mounted) showError(context, e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _createWithPasskey() async {
    if (_busy) return;
    setState(() => _busy = true);
    final liso = ref.read(lisoProvider).requireValue;
    final codes = ref.read(registrationCodesProvider);
    final onboarding = ref.read(onboardingProvider.notifier);
    final pending = ref.read(phraseUnconfirmedProvider.notifier);
    final sessionPhrase = ref.read(sessionBackupPhraseProvider.notifier);
    final migrating = ref.read(onboardingProvider).isMigrating;
    var created = false;
    try {
      onboarding.begin();
      final phrase = await liso.createAccount(
        setupCode: codes.setupCode,
        inviteCode: codes.inviteCode,
        vaultName: t('personal'),
      );
      created = true;
      final info = await liso.addPasskey(label: _defaultPasskeyDeviceLabel());
      if (info == null) {
        await _rollbackUnfinishedAccount(liso, onboarding, created);
        return;
      }
      pending.markPending();
      sessionPhrase.set(phrase);
      unawaited(HapticFeedback.mediumImpact()); // account created
      if (migrating) {
        onboarding.setResumeLocation('/onboarding/migrate');
        if (mounted) context.go('/onboarding/migrate');
      } else {
        onboarding.finish();
      }
    } on LisoPasskeyPrfUnsupportedException {
      await _rollbackUnfinishedAccount(liso, onboarding, created);
      if (mounted) {
        showSnack(context, t('passkey_cannot_unlock'), kind: SnackKind.error);
      }
    } on Object catch (e) {
      await _rollbackUnfinishedAccount(liso, onboarding, created);
      if (mounted) showError(context, e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final deviceLock = _deviceLockAvailable;
    if (deviceLock == null) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    if (!deviceLock) {
      return CreatePasswordScreen(
        offerPasskey: _passkeyAvailable ?? false,
        onPasskey: _createWithPasskey,
        busy: _busy,
      );
    }
    final ob = ref.watch(onboardingProvider);
    return AuthScaffold(
      step: 2,
      steps: ob.totalSteps,
      icon: Symbols.shield_lock_rounded,
      title: t('secure_your_vault'),
      subtitle: t('secure_your_vault_desc'),
      actions: [
        BusyButton(
          key: const Key('fast_start.screen_lock'),
          icon: _deviceLockIcon(),
          label: _deviceLockButtonLabel(),
          busy: _busy,
          onPressed: _createWithDeviceLock,
        ),
      ],
      children: [
        if (ob.isMigrating) ...[
          Callout(
            key: const Key('create.v1_context'),
            icon: Symbols.history_rounded,
            text: t('onboarding_v1_context'),
          ),
          const SizedBox(height: 16),
        ],
        Callout(
          icon: Symbols.verified_user_rounded,
          text: t('fast_start_reassurance'),
        ),
        const SizedBox(height: 24),
        OrDivider(label: t('or')),
        const SizedBox(height: 16),
        ChoiceCard(
          key: const Key('fast_start.password'),
          icon: Symbols.password_rounded,
          title: t('create_master_password_option'),
          description: t('create_master_password_option_desc'),
          onTap: _busy ? null : () => context.push('/onboarding/password'),
        ),
        if (_passkeyAvailable ?? false) ...[
          const SizedBox(height: 12),
          ChoiceCard(
            key: const Key('fast_start.passkey'),
            icon: Symbols.passkey_rounded,
            title: t('use_passkey_option'),
            description: t('use_passkey_option_desc'),
            onTap: _busy ? null : _createWithPasskey,
          ),
        ],
      ],
    );
  }
}

class CreatePasswordScreen extends ConsumerStatefulWidget {
  const CreatePasswordScreen({
    super.key,
    this.offerPasskey = false,
    this.onPasskey,
    this.busy = false,
  });

  final bool offerPasskey;
  final Future<void> Function()? onPasskey;
  final bool busy;

  @override
  ConsumerState<CreatePasswordScreen> createState() =>
      _CreatePasswordScreenState();
}

class _CreatePasswordScreenState extends ConsumerState<CreatePasswordScreen> {
  final _form = GlobalKey<FormState>();
  final _pw = TextEditingController();
  final _confirm = TextEditingController();

  /// Strength of [_pw], scored after typing pauses (zxcvbn is slow on long input).
  bool _strong = false;
  Timer? _debounce;
  bool? _bioAvailable;
  bool _enableBio = true;

  @override
  void initState() {
    super.initState();
    _pw.addListener(_changed);
    _confirm.addListener(_changed);
    unawaited(
      ref.read(lisoProvider).requireValue.biometricAvailable.then((v) {
        if (mounted) setState(() => _bioAvailable = v);
      }),
    );
  }

  void _changed() {
    setState(() {});
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 300), () {
      if (!mounted) return;
      final v = _pw.text;
      setState(() => _strong = v.isNotEmpty && Strength.score(v) >= 2);
    });
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _pw.dispose();
    _confirm.dispose();
    super.dispose();
  }

  bool _busy = false;

  bool get _isBusy => _busy || widget.busy;

  /// Single entry for the button and the keyboard's Done key so a second press cannot start
  /// another `createAccount` while the first runs.
  Future<void> _submit() async {
    if (_isBusy) return;
    setState(() => _busy = true);
    try {
      await _create();
    } on Object catch (e) {
      if (mounted) showError(context, e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _create() async {
    if (!_form.currentState!.validate()) return;
    final liso = ref.read(lisoProvider).requireValue;
    final codes = ref.read(registrationCodesProvider);
    final onboarding = ref.read(onboardingProvider.notifier);
    final pending = ref.read(phraseUnconfirmedProvider.notifier);
    final sessionPhrase = ref.read(sessionBackupPhraseProvider.notifier);
    final migrating = ref.read(onboardingProvider).isMigrating;
    onboarding.begin();
    final String phrase;
    try {
      phrase = await liso.createAccount(
        password: _pw.text,
        setupCode: codes.setupCode,
        inviteCode: codes.inviteCode,
        vaultName: t('personal'),
      );
    } on Object {
      onboarding.abortAttempt();
      rethrow;
    }
    _pw.clear();
    _confirm.clear();
    if (_enableBio && (_bioAvailable ?? false)) {
      try {
        await liso.enableBiometric();
      } on Object {
        // User cancelled biometrics; master password still works.
      }
    }
    // Deferred recovery phrase backup: persisted flag triggers the vault setup/backup prompt
    // and keeps the phrase in RAM during this session so initial backup is instant.
    pending.markPending();
    sessionPhrase.set(phrase);
    unawaited(HapticFeedback.mediumImpact()); // account created
    if (migrating) {
      onboarding.setResumeLocation('/onboarding/migrate');
      if (mounted) context.go('/onboarding/migrate');
    } else {
      onboarding.finish();
    }
  }

  @override
  Widget build(BuildContext context) {
    final ob = ref.watch(onboardingProvider);
    return Form(
      key: _form,
      child: AuthScaffold(
        step: 2,
        steps: ob.totalSteps,
        title: t('create_password_title'),
        subtitle: t('master_password_v2_desc'),
        actions: [
          BusyButton(
            key: const Key('create.submit'),
            label: t('create_your_vault'),
            busy: _isBusy,
            onPressed: _submit,
          ),
        ],
        children: [
          if (ob.isMigrating) ...[
            Callout(
              key: const Key('create.v1_context'),
              icon: Symbols.history_rounded,
              text: t('onboarding_v1_context'),
            ),
            const SizedBox(height: 16),
          ],
          PasswordField(
            fieldKey: const Key('create.password'),
            controller: _pw,
            label: t('master_password'),
            autofocus: isAuthSplit(context),
            showStrength: true,
            textInputAction: TextInputAction.next,
            validator: (v) {
              if (v == null || v.length < minPasswordLength) {
                return t(
                  'password_too_short',
                  args: {'min': '$minPasswordLength'},
                );
              }
              if (Strength.score(v) < 2) return t('password_too_weak');
              return null;
            },
          ),
          const SizedBox(height: 12),
          PasswordField(
            fieldKey: const Key('create.confirm'),
            controller: _confirm,
            label: t('confirm_password'),
            textInputAction: TextInputAction.done,
            onSubmitted: (_) => _submit(),
            validator: (v) =>
                v != _pw.text ? t('passwords_do_not_match') : null,
          ),
          const SizedBox(height: 16),
          _Requirement(
            met: _pw.text.length >= minPasswordLength,
            label: t('req_min_chars', args: {'min': '$minPasswordLength'}),
          ),
          _Requirement(met: _strong, label: t('req_strong')),
          _Requirement(
            met: _confirm.text.isNotEmpty && _confirm.text == _pw.text,
            label: t('req_match'),
          ),
          if (_bioAvailable ?? false) ...[
            const SizedBox(height: 16),
            Material(
              color: Colors.transparent,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(16),
                side: BorderSide(
                  color: Theme.of(context).colorScheme.outlineVariant
                      .withValues(alpha: 0.6),
                ),
              ),
              clipBehavior: Clip.antiAlias,
              child: SwitchListTile(
                key: const Key('create.biometric'),
                value: _enableBio,
                onChanged: (v) => setState(() => _enableBio = v),
                secondary: const Icon(Symbols.fingerprint_rounded),
                title: Text(t('unlock_with_biometrics')),
                subtitle: Text(t('unlock_with_biometrics_desc')),
              ),
            ),
          ],
          const SizedBox(height: 16),
          Callout(
            icon: Symbols.lock_reset_rounded,
            tone: CalloutTone.warning,
            title: t('master_password_no_reset_title'),
            text: t('master_password_no_reset'),
          ),
          const SizedBox(height: 12),
          Callout(icon: Symbols.lightbulb_rounded, text: t('passphrase_tip')),
          if (widget.offerPasskey && widget.onPasskey != null) ...[
            const SizedBox(height: 20),
            OrDivider(label: t('or')),
            const SizedBox(height: 12),
            ChoiceCard(
              key: const Key('fast_start.passkey'),
              icon: Symbols.passkey_rounded,
              title: t('use_passkey_option'),
              description: t('use_passkey_option_desc'),
              onTap: _isBusy ? null : () => widget.onPasskey!(),
            ),
          ],
        ],
      ),
    );
  }
}

/// Shown right after QR pairing or recovery restore when the account has no master password
/// and this device has no local unlock slot yet, preventing lockout on first auto-lock.
class DeviceUnlockSetupScreen extends ConsumerStatefulWidget {
  const DeviceUnlockSetupScreen({super.key});

  @override
  ConsumerState<DeviceUnlockSetupScreen> createState() =>
      _DeviceUnlockSetupScreenState();
}

class _DeviceUnlockSetupScreenState
    extends ConsumerState<DeviceUnlockSetupScreen> {
  bool? _deviceLockAvailable;
  bool? _passkeyAvailable;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    final liso = ref.read(lisoProvider).requireValue;
    unawaited(
      _onboardingDeviceLockAvailable(liso).then((v) {
        if (mounted) setState(() => _deviceLockAvailable = v);
      }),
    );
    unawaited(
      liso.passkeyAvailable.then((v) {
        if (mounted) setState(() => _passkeyAvailable = v);
      }),
    );
  }

  Future<void> _enableDeviceLock() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await ref
          .read(lisoProvider)
          .requireValue
          .enableBiometric(allowDeviceCredential: true);
      if (mounted) context.go('/vault');
    } on Object catch (e) {
      if (mounted) showError(context, e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _enablePasskey() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final info = await ref
          .read(lisoProvider)
          .requireValue
          .addPasskey(label: _defaultPasskeyDeviceLabel());
      if (info != null && mounted) context.go('/vault');
    } on LisoPasskeyPrfUnsupportedException {
      if (mounted) {
        showSnack(context, t('passkey_cannot_unlock'), kind: SnackKind.error);
      }
    } on Object catch (e) {
      if (mounted) showError(context, e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _setPassword() async {
    if (_busy) return;
    final pw = await promptSetMasterPassword(context, ref);
    if (pw && mounted) context.go('/vault');
  }

  Future<void> _signOut() async {
    if (_busy) return;
    final ok = await confirmDialog(
      context,
      title: t('sign_out'),
      message: t('sign_out_warning_v2'),
      confirmLabel: t('sign_out'),
      destructive: true,
    );
    if (!ok || !mounted) return;
    setState(() => _busy = true);
    try {
      await ref.read(lisoProvider).requireValue.devices.signOutThisDevice();
    } on Object catch (e) {
      if (mounted) showError(context, e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final deviceLock = _deviceLockAvailable ?? false;
    final passkey = _passkeyAvailable ?? false;
    return AuthScaffold(
      showBack: false,
      icon: Symbols.shield_lock_rounded,
      title: t('unlock_this_device_title'),
      subtitle: t('unlock_this_device_desc'),
      actions: [
        if (deviceLock)
          BusyButton(
            key: const Key('device_unlock.screen_lock'),
            icon: _deviceLockIcon(),
            label: _deviceLockButtonLabel(),
            busy: _busy,
            onPressed: _enableDeviceLock,
          )
        else
          BusyButton(
            key: const Key('device_unlock.password'),
            icon: Symbols.password_rounded,
            label: t('set_master_password'),
            busy: _busy,
            onPressed: _setPassword,
          ),
      ],
      children: [
        if (deviceLock) ...[
          ChoiceCard(
            key: const Key('device_unlock.password'),
            icon: Symbols.password_rounded,
            title: t('set_master_password'),
            description: t('create_master_password_option_desc'),
            onTap: _busy ? null : _setPassword,
          ),
          if (passkey) const SizedBox(height: 12),
        ],
        if (passkey)
          ChoiceCard(
            key: const Key('device_unlock.passkey'),
            icon: Symbols.passkey_rounded,
            title: t('use_passkey_option'),
            description: t('use_passkey_option_desc'),
            onTap: _busy ? null : _enablePasskey,
          ),
        const SizedBox(height: 16),
        Center(
          child: TextButton(
            key: const Key('device_unlock.sign_out'),
            onPressed: _busy ? null : _signOut,
            child: Text(t('sign_out')),
          ),
        ),
      ],
    );
  }
}

/// Prompts the user to set a new strong master password (two fields, zxcvbn strength check
/// and live requirements in a single dialog) and calls [Liso.changePassword]. Returns true
/// when the password was saved.
Future<bool> promptSetMasterPassword(
  BuildContext context,
  WidgetRef ref,
) async {
  FocusManager.instance.primaryFocus?.unfocus();
  final pw = await showDialog<String>(
    context: context,
    builder: (_) => const _SetMasterPasswordDialog(),
  );
  if (pw == null || !context.mounted) return false;
  final liso = ref.read(lisoProvider).requireValue;
  await runWithProgress(
    context,
    t('setting_master_password'),
    () => liso.changePassword(pw),
  );
  if (context.mounted) {
    ref.read(vaultRevisionProvider.notifier).bump();
    showSnack(context, t('master_password_set'), kind: SnackKind.success);
  }
  return true;
}

class _SetMasterPasswordDialog extends StatefulWidget {
  const _SetMasterPasswordDialog();

  @override
  State<_SetMasterPasswordDialog> createState() =>
      _SetMasterPasswordDialogState();
}

class _SetMasterPasswordDialogState extends State<_SetMasterPasswordDialog> {
  final _form = GlobalKey<FormState>();
  final _pw = TextEditingController();
  final _confirm = TextEditingController();
  bool _strong = false;
  Timer? _debounce;

  @override
  void initState() {
    super.initState();
    _pw.addListener(_changed);
    _confirm.addListener(_changed);
  }

  void _changed() {
    setState(() {});
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 250), () {
      if (!mounted) return;
      final v = _pw.text;
      setState(() => _strong = v.isNotEmpty && Strength.score(v) >= 2);
    });
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _pw.dispose();
    _confirm.dispose();
    super.dispose();
  }

  void _submit() {
    if (!_form.currentState!.validate()) return;
    Navigator.of(context).pop(_pw.text);
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(t('set_master_password')),
    content: SizedBox(
      width: 400,
      child: Form(
        key: _form,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              PasswordField(
                fieldKey: const Key('set_password.password'),
                controller: _pw,
                label: t('master_password'),
                autofocus: true,
                showStrength: true,
                textInputAction: TextInputAction.next,
                validator: (v) {
                  if (v == null || v.length < minPasswordLength) {
                    return t(
                      'password_too_short',
                      args: {'min': '$minPasswordLength'},
                    );
                  }
                  if (Strength.score(v) < 2) return t('password_too_weak');
                  return null;
                },
              ),
              const SizedBox(height: 12),
              PasswordField(
                fieldKey: const Key('set_password.confirm'),
                controller: _confirm,
                label: t('confirm_password'),
                textInputAction: TextInputAction.done,
                onSubmitted: (_) => _submit(),
                validator: (v) =>
                    v != _pw.text ? t('passwords_do_not_match') : null,
              ),
              const SizedBox(height: 12),
              _Requirement(
                met: _pw.text.length >= minPasswordLength,
                label: t('req_min_chars', args: {'min': '$minPasswordLength'}),
              ),
              _Requirement(met: _strong, label: t('req_strong')),
              _Requirement(
                met: _confirm.text.isNotEmpty && _confirm.text == _pw.text,
                label: t('req_match'),
              ),
            ],
          ),
        ),
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.of(context).pop(),
        child: Text(t('cancel')),
      ),
      FilledButton(
        key: const Key('set_password.save'),
        onPressed: _submit,
        child: Text(t('save')),
      ),
    ],
  );
}

/// One live password rule: a check that fills in once it is met.
class _Requirement extends StatelessWidget {
  const _Requirement({required this.met, required this.label});
  final bool met;
  final String label;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final s = theme.colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        children: [
          AnimatedSwitcher(
            duration: const Duration(milliseconds: 200),
            child: Icon(
              met
                  ? Symbols.check_circle_rounded
                  : Symbols.radio_button_unchecked_rounded,
              key: ValueKey(met),
              size: 18,
              fill: met ? 1 : 0,
              color: met ? s.primary : s.outline,
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              label,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: met ? s.onSurface : s.onSurfaceVariant,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Standalone in-app recovery phrase backup flow: shows the 24 words alongside Save/Print
/// Emergency Kit PDF, then confirms 3 words with quick tappable word chips.
/// Returns true when the user confirmed their backup.
class BackupPhraseScreen extends ConsumerStatefulWidget {
  const BackupPhraseScreen({super.key, required this.phrase});
  final String phrase;

  @override
  ConsumerState<BackupPhraseScreen> createState() => _BackupPhraseScreenState();
}

class _BackupPhraseScreenState extends ConsumerState<BackupPhraseScreen> {
  bool _written = false;
  bool _confirming = false;
  late final List<String> _words;
  late final List<int> _positions;
  late final List<List<String>> _choices;
  final List<String?> _picked = [null, null, null];

  @override
  void initState() {
    super.initState();
    _words = widget.phrase.split(' ');
    final rng = Random.secure();
    final all = List.generate(_words.length, (i) => i)..shuffle(rng);
    _positions = all.take(3).toList()..sort();
    _choices = [
      for (final pos in _positions) _choicesFor(pos, rng),
    ];
  }

  List<String> _choicesFor(int pos, Random rng) {
    final correct = _words[pos];
    final decoys = <String>{};
    final pool = _words.where((w) => w != correct).toList()..shuffle(rng);
    for (final w in pool) {
      decoys.add(w);
      if (decoys.length == 3) break;
    }
    return [correct, ...decoys]..shuffle(rng);
  }

  Future<Uint8List?> _pdf() async {
    final liso = ref.read(lisoProvider).requireValue;
    final server = liso.account?.serverUrl ?? t('local_only');
    if (!await loadDeferred(context, kit.loadLibrary)) return null;
    return kit.buildEmergencyKit(
      phrase: widget.phrase,
      lisoId: liso.lisoId,
      server: server,
      createdAt: DateTime.now(),
    );
  }

  Future<void> _savePdf() async {
    final bytes = await _pdf();
    if (bytes == null) return;
    final saved = await saveBytes(
      'Liso-Emergency-Kit.pdf',
      bytes,
      mime: 'application/pdf',
    );
    if (saved && mounted) {
      setState(() => _written = true);
      showSnack(context, t('save_successful'), kind: SnackKind.success);
    }
  }

  Future<void> _printPdf() async {
    final bytes = await _pdf();
    if (bytes == null || !mounted) return;
    if (!await loadDeferred(context, printing.loadLibrary)) return;
    await BackgroundLockSuppressor.run(
      () => printing.Printing.layoutPdf(
        onLayout: (_) async => bytes,
        name: t('emergency_kit'),
      ),
    );
    if (mounted) setState(() => _written = true);
  }

  void _verify() {
    for (var i = 0; i < 3; i++) {
      if (_picked[i] != _words[_positions[i]]) {
        showSnack(context, t('phrase_words_mismatch'), kind: SnackKind.error);
        return;
      }
    }
    ref.read(phraseUnconfirmedProvider.notifier).confirm();
    Navigator.of(context).pop(true);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final s = theme.colorScheme;
    if (_confirming) {
      final allPicked = _picked.every((p) => p != null);
      return PopScope(
        canPop: false,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop && mounted) setState(() => _confirming = false);
        },
        child: AuthScaffold(
          step: 2,
          steps: 2,
          onBack: () => setState(() => _confirming = false),
          title: t('confirm_recovery_phrase'),
          subtitle: t('confirm_recovery_phrase_tap_desc'),
          actions: [
            FilledButton(
              key: const Key('backup.confirm_submit'),
              onPressed: allPicked ? _verify : null,
              child: Text(t('confirm')),
            ),
          ],
          children: [
            for (var i = 0; i < 3; i++) ...[
              Text(
                t('word_number', args: {'n': '${_positions[i] + 1}'}),
                style: theme.textTheme.titleSmall?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final word in _choices[i])
                    ChoiceChip(
                      key: Key('backup.choice.$i.$word'),
                      label: Text(
                        word,
                        style: const TextStyle(
                          fontFamily: 'monospace',
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      selected: _picked[i] == word,
                      onSelected: (_) => setState(() => _picked[i] = word),
                    ),
                ],
              ),
              const SizedBox(height: 18),
            ],
          ],
        ),
      );
    }

    return AuthScaffold(
      step: 1,
      steps: 2,
      onBack: () => Navigator.of(context).pop(false),
      title: t('recovery_phrase'),
      subtitle: t('recovery_phrase_desc'),
      actions: [
        FilledButton(
          key: const Key('backup.next'),
          onPressed: _written ? () => setState(() => _confirming = true) : null,
          child: Text(t('next')),
        ),
      ],
      children: [
        Callout(
          icon: Symbols.visibility_off_rounded,
          tone: CalloutTone.warning,
          text: t(
            'make_sure_youre_in_a_safe_location_and_free_from_prying_eyes',
          ),
        ),
        const SizedBox(height: 16),
        Row(
          children: [
            Expanded(
              child: BusyButton(
                key: const Key('backup.save_pdf'),
                label: t('save_pdf'),
                icon: Symbols.download_rounded,
                outlined: true,
                onPressed: _savePdf,
              ),
            ),
            if (!kIsWeb) ...[
              const SizedBox(width: 12),
              Expanded(
                child: BusyButton(
                  key: const Key('backup.print'),
                  label: t('print'),
                  icon: Symbols.print_rounded,
                  outlined: true,
                  onPressed: _printPdf,
                ),
              ),
            ],
          ],
        ),
        const SizedBox(height: 16),
        PhraseGrid(words: _words),
        const SizedBox(height: 16),
        Material(
          color: _written
              ? s.primary.withValues(alpha: 0.06)
              : Colors.transparent,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
            side: BorderSide(
              color: _written
                  ? s.primary
                  : s.outlineVariant.withValues(alpha: 0.6),
            ),
          ),
          clipBehavior: Clip.antiAlias,
          child: CheckboxListTile(
            key: const Key('backup.written'),
            value: _written,
            onChanged: (v) => setState(() => _written = v ?? false),
            title: Text(t('i_have_written_down_my_seed')),
            controlAffinity: ListTileControlAffinity.leading,
          ),
        ),
      ],
    );
  }
}

/// The recovery phrase, shown once (PLAN §5.1).
class PhraseDisplayScreen extends ConsumerStatefulWidget {
  const PhraseDisplayScreen({super.key});

  @override
  ConsumerState<PhraseDisplayScreen> createState() =>
      _PhraseDisplayScreenState();
}

class _PhraseDisplayScreenState extends ConsumerState<PhraseDisplayScreen> {
  bool _written = false;

  @override
  Widget build(BuildContext context) {
    final ob = ref.watch(onboardingProvider);
    final phrase = ob.phrase ?? '';
    final words = phrase.split(' ');
    final s = Theme.of(context).colorScheme;
    return AuthScaffold(
      step: 3,
      steps: ob.totalSteps,
      showBack: false,
      title: t('recovery_phrase'),
      subtitle: t('recovery_phrase_desc'),
      actions: [
        FilledButton(
          key: const Key('phrase.next'),
          onPressed: _written
              ? () {
                  ref
                      .read(onboardingProvider.notifier)
                      .setResumeLocation('/onboarding/confirm');
                  context.go('/onboarding/confirm');
                }
              : null,
          child: Text(t('next')),
        ),
      ],
      children: [
        Callout(
          icon: Symbols.visibility_off_rounded,
          tone: CalloutTone.warning,
          text: t(
            'make_sure_youre_in_a_safe_location_and_free_from_prying_eyes',
          ),
        ),
        const SizedBox(height: 20),
        PhraseGrid(words: words),
        const SizedBox(height: 16),
        Material(
          color: _written
              ? s.primary.withValues(alpha: 0.06)
              : Colors.transparent,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
            side: BorderSide(
              color: _written
                  ? s.primary
                  : s.outlineVariant.withValues(alpha: 0.6),
            ),
          ),
          clipBehavior: Clip.antiAlias,
          child: CheckboxListTile(
            key: const Key('phrase.written'),
            value: _written,
            onChanged: (v) => setState(() => _written = v ?? false),
            title: Text(t('i_have_written_down_my_seed')),
            controlAffinity: ListTileControlAffinity.leading,
          ),
        ),
      ],
    );
  }
}

/// Columns for the recovery word grid: 24 words fill 8 rows of 3 on a phone (360 px) and 6
/// rows of 4 once there is room; very narrow boxes fall back to 2.
int phraseGridColumns(double width) => width >= 520
    ? 4
    : width >= 270
    ? 3
    : 2;

/// The recovery words in a grid, with "Copy All Words" below (a sensitive copy: hidden from
/// clipboard history, not synced to other devices, cleared after the clipboard timeout).
class PhraseGrid extends ConsumerWidget {
  const PhraseGrid({super.key, required this.words, this.copyable = true});
  final List<String> words;
  final bool copyable;

  @override
  Widget build(BuildContext context, WidgetRef ref) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      _grid(),
      if (copyable) ...[
        const SizedBox(height: 8),
        Align(
          child: TextButton.icon(
            key: const Key('phrase.copy'),
            onPressed: () => copyValue(context, ref, words.join(' ')),
            icon: const Icon(Symbols.content_copy_rounded),
            label: Text(t('copy_all_words')),
          ),
        ),
      ],
    ],
  );

  Widget _grid() => LayoutBuilder(
    builder: (context, c) {
      final theme = Theme.of(context);
      final sc = theme.colorScheme;
      final cols = phraseGridColumns(c.maxWidth);
      final compact = c.maxWidth / cols < 120;
      final gap = compact ? 6.0 : 8.0;
      final w = ((c.maxWidth - (cols - 1) * gap) / cols).floorToDouble();
      return Wrap(
        spacing: gap,
        runSpacing: gap,
        children: [
          for (var i = 0; i < words.length; i++)
            Container(
              key: Key('phrase.word.$i'),
              width: w,
              padding: EdgeInsets.symmetric(
                horizontal: compact ? 8 : 12,
                vertical: compact ? 9 : 12,
              ),
              decoration: BoxDecoration(
                color: softFill(sc).withValues(alpha: softFill(sc).a * 1.6),
                borderRadius: BorderRadius.circular(14),
              ),
              child: Row(
                children: [
                  SizedBox(
                    width: compact ? 20 : 24,
                    child: Text(
                      '${i + 1}',
                      style: theme.textTheme.labelMedium?.copyWith(
                        color: sc.onSurfaceVariant,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  ),
                  Expanded(
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      alignment: AlignmentDirectional.centerStart,
                      child: Text(
                        words[i],
                        style: const TextStyle(
                          fontFamily: 'monospace',
                          fontSize: 16,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
        ],
      );
    },
  );
}

/// Asks for three random words to prove the phrase was written down.
class PhraseConfirmScreen extends ConsumerStatefulWidget {
  const PhraseConfirmScreen({super.key});

  @override
  ConsumerState<PhraseConfirmScreen> createState() =>
      _PhraseConfirmScreenState();
}

class _PhraseConfirmScreenState extends ConsumerState<PhraseConfirmScreen> {
  late final List<int> _positions;
  late final List<TextEditingController> _ctl;

  @override
  void initState() {
    super.initState();
    final n = (ref.read(onboardingProvider).phrase ?? '').split(' ').length;
    final all = List.generate(n, (i) => i)..shuffle(Random.secure());
    _positions = (all.take(3).toList()..sort());
    _ctl = List.generate(3, (_) => TextEditingController());
  }

  @override
  void dispose() {
    for (final c in _ctl) {
      c.dispose();
    }
    super.dispose();
  }

  void _verify() {
    final words = (ref.read(onboardingProvider).phrase ?? '').split(' ');
    for (var i = 0; i < 3; i++) {
      if (_ctl[i].text.trim().toLowerCase() != words[_positions[i]]) {
        showSnack(context, t('phrase_words_mismatch'), kind: SnackKind.error);
        return;
      }
    }
    ref.read(phraseUnconfirmedProvider.notifier).confirm();
    ref.read(onboardingProvider.notifier).setResumeLocation('/onboarding/kit');
    context.go('/onboarding/kit');
  }

  @override
  Widget build(BuildContext context) => AuthScaffold(
    step: 4,
    steps: ref.watch(onboardingProvider).totalSteps,
    onBack: () {
      ref
          .read(onboardingProvider.notifier)
          .setResumeLocation('/onboarding/phrase');
      context.go('/onboarding/phrase');
    },
    title: t('confirm_recovery_phrase'),
    subtitle: t('confirm_recovery_phrase_desc'),
    actions: [
      FilledButton(
        key: const Key('confirm.submit'),
        onPressed: _verify,
        child: Text(t('confirm')),
      ),
    ],
    children: [
      for (var i = 0; i < 3; i++) ...[
        TextField(
          key: Key('confirm.word.$i'),
          controller: _ctl[i],
          autofocus: i == 0 && isAuthSplit(context),
          autocorrect: false,
          enableSuggestions: false,
          enableIMEPersonalizedLearning: false,
          textCapitalization: TextCapitalization.none,
          textInputAction: i < 2 ? TextInputAction.next : TextInputAction.done,
          onSubmitted: i < 2 ? null : (_) => _verify(),
          style: const TextStyle(fontFamily: 'monospace', fontSize: 16),
          decoration: InputDecoration(
            labelText: t('word_number', args: {'n': '${_positions[i] + 1}'}),
          ),
        ),
        const SizedBox(height: 12),
      ],
    ],
  );
}

/// Emergency Kit (print or save) and the biometric opt-in, then into the vault.
class EmergencyKitScreen extends ConsumerStatefulWidget {
  const EmergencyKitScreen({super.key});

  @override
  ConsumerState<EmergencyKitScreen> createState() => _EmergencyKitScreenState();
}

class _EmergencyKitScreenState extends ConsumerState<EmergencyKitScreen> {
  bool? _bioAvailable;
  bool _bio = false;

  @override
  void initState() {
    super.initState();
    unawaited(
      ref.read(lisoProvider).requireValue.biometricAvailable.then((v) {
        if (mounted) setState(() => _bioAvailable = v);
      }),
    );
  }

  Future<Uint8List?> _pdf() async {
    final liso = ref.read(lisoProvider).requireValue;
    final phrase = ref.read(onboardingProvider).phrase ?? '';
    final server = liso.account?.serverUrl ?? t('local_only');
    // The pdf package is a deferred library (web download on demand).
    if (!await loadDeferred(context, kit.loadLibrary)) return null;
    return kit.buildEmergencyKit(
      phrase: phrase,
      lisoId: liso.lisoId,
      server: server,
      createdAt: DateTime.now(),
    );
  }

  Future<void> _print() async {
    final bytes = await _pdf();
    if (bytes == null || !mounted) return;
    if (!await loadDeferred(context, printing.loadLibrary)) return;
    await BackgroundLockSuppressor.run(
      () => printing.Printing.layoutPdf(
        onLayout: (_) async => bytes,
        name: t('emergency_kit'),
      ),
    );
  }

  Future<void> _save() async {
    final bytes = await _pdf();
    if (bytes == null) return;
    final saved = await saveBytes(
      'Liso-Emergency-Kit.pdf',
      bytes,
      mime: 'application/pdf',
    );
    if (saved && mounted) {
      showSnack(context, t('save_successful'), kind: SnackKind.success);
    }
  }

  Future<void> _finish() async {
    final liso = ref.read(lisoProvider).requireValue;
    final onboarding = ref.read(onboardingProvider.notifier);
    final migrating = ref.read(onboardingProvider).isMigrating;
    if (_bio) await liso.enableBiometric();
    if (migrating) {
      onboarding.setResumeLocation('/onboarding/migrate');
      if (mounted) context.go('/onboarding/migrate');
      return;
    }
    onboarding.finish();
  }

  @override
  Widget build(BuildContext context) {
    final ob = ref.watch(onboardingProvider);
    return AuthScaffold(
      step: 5,
      steps: ob.totalSteps,
      showBack: false,
      icon: Symbols.health_and_safety_rounded,
      title: t('emergency_kit'),
      subtitle: t('emergency_kit_desc'),
      actions: [
        BusyButton(
          key: const Key('kit.done'),
          label: ob.isMigrating
              ? t('continue_to_import_v1')
              : t('open_my_vault'),
          onPressed: _finish,
        ),
      ],
      children: [
        // The printing plugin's web path runs eval and loads pdf.js from a CDN, which the
        // web app's CSP blocks: on the web the kit is saved and printed from the browser.
        Row(
          children: [
            Expanded(
              child: BusyButton(
                label: t('save_pdf'),
                icon: Symbols.download_rounded,
                outlined: true,
                onPressed: _save,
              ),
            ),
            if (!kIsWeb) ...[
              const SizedBox(width: 12),
              Expanded(
                child: BusyButton(
                  label: t('print'),
                  icon: Symbols.print_rounded,
                  outlined: true,
                  onPressed: _print,
                ),
              ),
            ],
          ],
        ),
        if (_bioAvailable ?? false) ...[
          const SizedBox(height: 20),
          Material(
            color: Colors.transparent,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(16),
              side: BorderSide(
                color: Theme.of(context).colorScheme.outlineVariant
                    .withValues(alpha: 0.6),
              ),
            ),
            clipBehavior: Clip.antiAlias,
            child: SwitchListTile(
              value: _bio,
              onChanged: (v) => setState(() => _bio = v),
              secondary: const Icon(Symbols.fingerprint_rounded),
              title: Text(t('unlock_with_biometrics')),
              subtitle: Text(t('unlock_with_biometrics_desc')),
            ),
          ),
        ],
      ],
    );
  }
}
