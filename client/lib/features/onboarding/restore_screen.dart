// SPDX-License-Identifier: AGPL-3.0-only
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:liso_sdk/liso_sdk.dart';
import 'package:material_ui/material_ui.dart';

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
    await ref
        .read(lisoProvider)
        .requireValue
        .recoveryLogin(
          recoveryPhrase: phrase,
          newPassword: _newPassword ? _pw.text : null,
        );
    _phrase.clear();
    _pw.clear();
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
        onPressed: _restore,
      ),
    ],
    children: [
      TextField(
        key: const Key('restore.phrase'),
        controller: _phrase,
        autofocus: isAuthSplit(context),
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
          onSubmitted: (_) => _restore(),
        ),
      ],
    ],
  );
}
