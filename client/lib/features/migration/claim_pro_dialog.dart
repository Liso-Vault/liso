// SPDX-License-Identifier: AGPL-3.0-only
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../../l10n/l10n.dart';

/// Dialog for Path 4 (v1 Pro / Lifetime carry-over): v1 recovery phrase + optional Gumroad key.
/// Whether the dialog offers the Gumroad license key field. Not on iOS or macOS: App Store
/// rule 3.1.1 forbids unlocking features with license keys. Gumroad keys can be claimed in the
/// web app or on other platforms.
bool get showGumroadKeyField =>
    kIsWeb ||
    (defaultTargetPlatform != TargetPlatform.iOS &&
        defaultTargetPlatform != TargetPlatform.macOS);

class ClaimProDialog extends StatefulWidget {
  const ClaimProDialog({super.key, this.initialPhrase = ''});

  final String initialPhrase;

  @override
  State<ClaimProDialog> createState() => _ClaimProDialogState();
}

class _ClaimProDialogState extends State<ClaimProDialog> {
  late final TextEditingController _phrase;
  final TextEditingController _gumroad = TextEditingController();

  @override
  void initState() {
    super.initState();
    _phrase = TextEditingController(text: widget.initialPhrase);
  }

  @override
  void dispose() {
    _phrase.dispose();
    _gumroad.dispose();
    super.dispose();
  }

  void _submit() {
    Navigator.pop(context, (phrase: _phrase.text, gumroadKey: _gumroad.text));
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(t('v1_pro_claim')),
    content: SingleChildScrollView(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextField(
            key: const Key('migration.pro_claim.phrase'),
            controller: _phrase,
            autofocus: true,
            maxLines: 3,
            keyboardType: TextInputType.multiline,
            textCapitalization: TextCapitalization.none,
            autocorrect: false,
            enableSuggestions: false,
            enableIMEPersonalizedLearning: false,
            textInputAction: TextInputAction.next,
            style: const TextStyle(fontFamily: 'monospace'),
            decoration: InputDecoration(
              labelText: t('v1_recovery_phrase'),
              helperText: t('v1_phrase_needed'),
            ),
          ),
          if (showGumroadKeyField) const SizedBox(height: 16),
          if (showGumroadKeyField)
            TextField(
              key: const Key('migration.pro_claim.gumroad'),
              controller: _gumroad,
              textCapitalization: TextCapitalization.characters,
              autocorrect: false,
              enableSuggestions: false,
              enableIMEPersonalizedLearning: false,
              textInputAction: TextInputAction.done,
              style: const TextStyle(fontFamily: 'monospace'),
              decoration: InputDecoration(
                labelText: t('v1_pro_gumroad_key'),
                helperText: t('v1_pro_gumroad_hint'),
              ),
              onSubmitted: (_) => _submit(),
            ),
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: Text(t('cancel')),
      ),
      FilledButton(
        key: const Key('migration.pro_claim.submit'),
        onPressed: _submit,
        child: Text(t('v1_pro_claim_action')),
      ),
    ],
  );
}
