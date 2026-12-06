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
import '../../ui/pin_entry.dart';
import '../../ui/snack.dart';
import '../../ui/widgets.dart';
import 'quick_panel_controller.dart';

/// The locked quick panel: the unlock methods of the unlock screen, in the same order
/// (biometrics or passcode, passkey, PIN, master password), compact. Lists nothing.
/// Biometric and passkey prompts keep the panel open while the OS dialog has focus.
class QuickUnlockView extends ConsumerStatefulWidget {
  const QuickUnlockView({super.key, this.autoPrompt = true});

  /// Whether to trigger the OS biometric prompt automatically on open. Disabled when the
  /// vault auto-locks while the quick panel is already open so the panel rests on its locked
  /// state until the user chooses to unlock.
  final bool autoPrompt;

  @override
  ConsumerState<QuickUnlockView> createState() => _QuickUnlockViewState();
}

class _QuickUnlockViewState extends ConsumerState<QuickUnlockView> {
  final _pw = TextEditingController();
  final _pin = TextEditingController();
  final _focus = FocusNode(debugLabel: 'quick.unlock.password');
  bool _busy = false;
  bool _usePin = false;
  String? _error;

  QuickPanelController get _ctl => ref.read(quickPanelProvider.notifier);

  @override
  void initState() {
    super.initState();
    // Read now: the unlock may take this widget away before it can mark.
    _recentAuth = ref.read(recentAuthProvider);
    final liso = ref.read(lisoProvider).requireValue;
    _usePin = !liso.passkeyUsable && liso.pinUsable;
    if (widget.autoPrompt && liso.biometricUsable) {
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => unawaited(_biometric()),
      );
    }
  }

  @override
  void dispose() {
    _pw.dispose();
    _pin.dispose();
    _focus.dispose();
    super.dispose();
  }

  Future<void> _run(Future<void> Function(Liso liso) f) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await f(ref.read(lisoProvider).requireValue);
    } on LisoPinException catch (e) {
      _error = e.slotDeleted
          ? t('pin_disabled_too_many_attempts')
          : t('wrong_pin_attempts_left', args: {'n': '${e.attemptsLeft}'});
      if (e.slotDeleted) _usePin = false;
    } on LisoInvalidPinException catch (e) {
      _error = pinProblemText(e.problem);
    } on LisoPasskeyPrfUnsupportedException {
      _error = t('passkey_cannot_unlock');
    } on Object catch (e) {
      _error = describeError(e);
    } finally {
      _pw.clear();
      _pin.clear();
      if (mounted) {
        setState(() => _busy = false);
        if (!_usePin) _focus.requestFocus();
      }
    }
  }

  /// Remembers the unlock for a few seconds (see recent_auth.dart).
  void _unlocked() => _recentAuth.mark();

  late final RecentAuth _recentAuth;

  Future<void> _biometric() => _run((liso) async {
    final ok = await _ctl.holdOpen(
      () => liso.unlockWithBiometric(reason: t('unlock_your_vault')),
    );
    if (ok) {
      _unlocked();
    } else {
      _error = t('biometric_unlock_failed');
    }
  });

  Future<void> _passkey() => _run((liso) async {
    await _ctl.holdOpen(liso.unlockWithPasskey);
    _unlocked();
  });

  Future<void> _password() async {
    if (_pw.text.isEmpty) return;
    final pw = _pw.text;
    await _run((liso) async {
      await liso.unlockWithPassword(pw);
      _unlocked();
    });
  }

  Future<void> _unlockPin(String pin) => _run((liso) async {
    if (await liso.unlockWithPin(pin)) {
      _unlocked();
    } else {
      _usePin = false;
    }
  });

  KeyEventResult _onKey(FocusNode _, KeyEvent e) {
    if (e is KeyDownEvent && e.logicalKey == LogicalKeyboardKey.escape) {
      unawaited(_ctl.hide());
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final liso = ref.watch(lisoOrNullProvider);
    final theme = Theme.of(context);
    final usePin = _usePin && (liso?.pinUsable ?? false);
    return Focus(
      onKeyEvent: _onKey,
      child: Center(
        child: SingleChildScrollView(
          key: const Key('quick.unlock'),
          padding: const EdgeInsets.all(24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Center(child: LisoLogo(size: 52)),
              const SizedBox(height: 14),
              Text(
                t('unlock_your_vault'),
                textAlign: TextAlign.center,
                style: theme.textTheme.titleMedium,
              ),
              const SizedBox(height: 18),
              if (usePin)
                PinPad(
                  key: const Key('quick.unlock.pin'),
                  controller: _pin,
                  busy: _busy,
                  error: _error,
                  onSubmitted: _unlockPin,
                )
              else if (liso != null && !liso.hasPassword) ...[
                if (liso.biometricUsable)
                  FilledButton.icon(
                    key: const Key('quick.unlock.biometric'),
                    onPressed: _busy ? null : _biometric,
                    icon: const Icon(Symbols.fingerprint_rounded),
                    label: Text(
                      liso.biometricAllowsDeviceCredential
                          ? t(SecurePlatform.screenLockKey)
                          : t('unlock_with_biometrics'),
                    ),
                  )
                else if (liso.passkeyUsable)
                  FilledButton.icon(
                    key: const Key('quick.unlock.passkey'),
                    onPressed: _busy ? null : _passkey,
                    icon: const Icon(Symbols.passkey_rounded),
                    label: Text(t('unlock_with_passkey')),
                  )
                else
                  Text(
                    t('cant_unlock_desc'),
                    key: const Key('quick.unlock.no_method'),
                    textAlign: TextAlign.center,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
              ] else ...[
                PasswordField(
                  fieldKey: const Key('quick.unlock.password'),
                  controller: _pw,
                  focusNode: _focus,
                  label: t('master_password'),
                  autofocus: widget.autoPrompt,
                  textInputAction: TextInputAction.done,
                  onSubmitted: (_) => _password(),
                ),
                const SizedBox(height: 12),
                FilledButton(
                  key: const Key('quick.unlock.submit'),
                  onPressed: _busy ? null : _password,
                  child: Text(t('unlock')),
                ),
              ],
              if (_error != null && !usePin) ...[
                const SizedBox(height: 8),
                Text(
                  _error!,
                  key: const Key('quick.unlock.error'),
                  textAlign: TextAlign.center,
                  style: TextStyle(color: theme.colorScheme.error),
                ),
              ],
              if (liso != null &&
                  liso.biometricUsable &&
                  (liso.hasPassword || usePin))
                TextButton.icon(
                  key: const Key('quick.unlock.biometric'),
                  onPressed: _busy ? null : _biometric,
                  icon: const Icon(Symbols.fingerprint_rounded),
                  label: Text(
                    liso.biometricAllowsDeviceCredential
                        ? t(SecurePlatform.screenLockKey)
                        : t('unlock_with_biometrics'),
                  ),
                ),
              if (liso != null &&
                  liso.passkeyUsable &&
                  (liso.hasPassword || usePin || liso.biometricUsable))
                TextButton.icon(
                  key: const Key('quick.unlock.passkey'),
                  onPressed: _busy ? null : _passkey,
                  icon: const Icon(Symbols.passkey_rounded),
                  label: Text(t('unlock_with_passkey')),
                ),
              if (liso != null &&
                  liso.pinUsable &&
                  (liso.hasPassword || !usePin))
                TextButton(
                  key: const Key('quick.unlock.switch'),
                  onPressed: _busy
                      ? null
                      : () => setState(() {
                          _usePin = !usePin;
                          _error = null;
                        }),
                  child: Text(usePin ? t('use_master_password') : t('use_pin')),
                ),
              TextButton(
                key: const Key('quick.unlock.open_liso'),
                onPressed: () => _ctl.openMain(),
                child: Text(t('open_liso')),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// No account on this device yet: setting up happens in the main window.
class QuickSetUpView extends ConsumerWidget {
  const QuickSetUpView({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) => Center(
    child: Padding(
      padding: const EdgeInsets.all(24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const LisoLogo(size: 52),
          const SizedBox(height: 14),
          Text(t('quick_panel_set_up'), textAlign: TextAlign.center),
          const SizedBox(height: 14),
          FilledButton(
            key: const Key('quick.setup.open_liso'),
            onPressed: () => ref.read(quickPanelProvider.notifier).openMain(),
            child: Text(t('open_liso')),
          ),
        ],
      ),
    ),
  );
}
