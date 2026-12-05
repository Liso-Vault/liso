// SPDX-License-Identifier: AGPL-3.0-only
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:liso_sdk/liso_sdk.dart';
import 'package:material_ui/material_ui.dart';
import 'package:material_symbols_icons/symbols.dart';

import '../../l10n/l10n.dart';
import '../../state/providers.dart';
import '../../ui/snack.dart';
import '../../ui/widgets.dart';
import 'create_account_screens.dart';
import 'onboarding_layout.dart';

/// Recovery login on a new device (PLAN §5.2); optionally sets a new master password.
class RestoreScreen extends ConsumerStatefulWidget {
  const RestoreScreen({super.key});

  @override
  ConsumerState<RestoreScreen> createState() => _RestoreScreenState();
}

class _RestoreScreenState extends ConsumerState<RestoreScreen> {
  final _phrase = TextEditingController();
  final _pw = TextEditingController();
  bool _newPassword = false;
  bool _notFoundHint = false;

  @override
  void dispose() {
    _phrase.dispose();
    _pw.dispose();
    super.dispose();
  }

  static String normalize(String s) => s
      .trim()
      .toLowerCase()
      .split(RegExp(r'\s+'))
      .where((w) => w.isNotEmpty)
      .join(' ');

  void _upgradeFromV1() {
    final hint = normalize(_phrase.text);
    ref
        .read(onboardingProvider.notifier)
        .startMigration(
          OnboardingLegacyMode.cloudOrFile,
          v1PhraseHint: hint.isEmpty ? null : hint,
        );
    context.push('/onboarding/server?next=create');
  }

  Future<void> _restore() async {
    final phrase = normalize(_phrase.text);
    if (!Liso.validateRecoveryPhrase(phrase)) {
      showSnack(context, t('invalid_seed_phrase'), kind: SnackKind.error);
      return;
    }
    if (_newPassword && _pw.text.length < minPasswordLength) {
      showSnack(
        context,
        t('password_too_short', args: {'min': '$minPasswordLength'}),
        kind: SnackKind.error,
      );
      return;
    }
    if (_notFoundHint) setState(() => _notFoundHint = false);
    try {
      await ref
          .read(lisoProvider)
          .requireValue
          .recoveryLogin(
            recoveryPhrase: phrase,
            newPassword: _newPassword ? _pw.text : null,
          );
      _phrase.clear();
      _pw.clear();
    } on LisoAuthException {
      if (mounted) setState(() => _notFoundHint = true);
    }
  }

  bool _busy = false;

  /// Single entry for the button and the keyboard's Done key (no concurrent recovery logins,
  /// and errors surface instead of being dropped).
  Future<void> _submit() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await _restore();
    } on Object catch (e) {
      if (mounted) showError(context, e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => AuthScaffold(
    step: 2,
    steps: 2,
    title: t('restore_your_vault'),
    subtitle: t('restore_desc'),
    actions: [
      BusyButton(
        key: const Key('restore.submit'),
        label: t('restore'),
        busy: _busy,
        onPressed: _submit,
      ),
    ],
    children: [
      TextField(
        key: const Key('restore.phrase'),
        controller: _phrase,
        autofocus: true,
        minLines: 3,
        maxLines: 4,
        keyboardType: TextInputType.multiline,
        textCapitalization: TextCapitalization.none,
        autocorrect: false,
        enableSuggestions: false,
        enableIMEPersonalizedLearning: false,
        style: const TextStyle(fontFamily: 'monospace', fontSize: 16),
        decoration: InputDecoration(
          labelText: t('recovery_phrase'),
          alignLabelWithHint: true,
        ),
      ),
      if (_notFoundHint) ...[
        const SizedBox(height: 16),
        Callout(
          key: const Key('restore.v1_hint'),
          icon: Symbols.history_rounded,
          tone: CalloutTone.warning,
          title: t('restore_v1_hint_title'),
          text: t('restore_v1_hint_desc'),
        ),
        const SizedBox(height: 8),
        OutlinedButton.icon(
          key: const Key('restore.upgrade_v1'),
          icon: const Icon(Symbols.upgrade_rounded),
          onPressed: _upgradeFromV1,
          label: Text(t('upgrade_from_v1')),
        ),
      ],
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
          value: _newPassword,
          onChanged: (v) => setState(() => _newPassword = v),
          title: Text(t('set_new_master_password')),
          subtitle: Text(t('set_new_master_password_desc')),
        ),
      ),
      if (_newPassword) ...[
        const SizedBox(height: 16),
        PasswordField(
          controller: _pw,
          label: t('master_password'),
          showStrength: true,
          textInputAction: TextInputAction.done,
          onSubmitted: (_) => _submit(),
        ),
      ],
      if (!_notFoundHint) ...[
        const SizedBox(height: 12),
        Center(
          child: TextButton.icon(
            key: const Key('restore.v1_link'),
            icon: const Icon(Symbols.history_rounded, size: 18),
            onPressed: _upgradeFromV1,
            label: Text(t('have_v1_recovery_phrase')),
          ),
        ),
      ],
    ],
  );
}
