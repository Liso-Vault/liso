// SPDX-License-Identifier: AGPL-3.0-only
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:liso_contracts/liso_contracts.dart';
import 'package:liso_sdk/liso_sdk.dart';
import 'package:material_ui/material_ui.dart';
import 'package:material_symbols_icons/symbols.dart';

import '../../l10n/l10n.dart';
import '../../ui/segmented.dart';
import '../../ui/adaptive_sheet.dart';
import '../../ui/snack.dart';
import '../../ui/widgets.dart';
import '../cloud/cloud_plan.dart' show premiumProvider;
import '../vault/field_views.dart';
import 'qr_scan_screen.dart';
import '../../ui/insets.dart';

/// Which kinds of code a setup may produce: a login's 2FA field is time-based only.
enum OtpKinds { any, timeOnly, counterOnly }

String _cleanOtpInput(String input) =>
    input.replaceAll(RegExp(r'[\uFEFF\u200B-\u200D\u2060]'), '').trim();

/// Parses what a user scanned or pasted: an `otpauth://` link, or the bare setup key that sites
/// show under "Can't scan the code?" (a time-based, 6-digit, 30-second code).
OtpAuth parseOtpInput(String input) {
  final s = _cleanOtpInput(input);
  if (s.toLowerCase().startsWith('otpauth:')) return Otp.parseUri(s);
  final secret = Otp.normalizeSecret(s);
  if (secret.isEmpty) throw const FormatException('empty secret');
  return Otp.parseUri('otpauth://totp/?secret=$secret');
}

/// Parses either a single `otpauth://` / bare secret OR a Google Authenticator bulk export QR
/// (`otpauth-migration://offline?data=...`) into one or more [OtpAuth] entries.
List<OtpAuth> parseOtpInputMany(String input) {
  final s = _cleanOtpInput(input);
  if (s.toLowerCase().startsWith('otpauth-migration:')) {
    return Otp.parseMigrationUri(s);
  }
  return [parseOtpInput(s)];
}

/// Sets up one or more 2FA codes (supports Google Authenticator bulk `otpauth-migration://` QR
/// codes in addition to standard single `otpauth://` QR codes and manual entry).
Future<List<OtpAuth>> showOtpSetupMany(
  BuildContext context, {
  bool askNames = true,
  OtpKinds kinds = OtpKinds.any,
  String? issuer,
  String? account,
}) async {
  final camera = await cameraScanSupported();
  if (!context.mounted) return const [];
  Future<List<OtpAuth>> manual() async {
    final res = await Navigator.of(context, rootNavigator: true).push<Object?>(
      MaterialPageRoute<Object?>(
        fullscreenDialog: true,
        builder: (_) => OtpEntryScreen(
          askNames: askNames,
          kinds: kinds,
          issuer: issuer,
          account: account,
          allowMigrationBatch: true,
        ),
      ),
    );
    if (res is List<OtpAuth>) return res;
    if (res is OtpAuth) return [res];
    return const [];
  }

  if (!camera) return manual();
  final choice = await showAdaptiveSheet<String>(
    context,
    title: t('add_2fa'),
    builder: (c) => Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          _ChoiceTile(
            key: const Key('otp.choice.scan'),
            icon: Symbols.qr_code_scanner_rounded,
            title: t('scan_qr_code'),
            subtitle: t('otp_scan_desc'),
            onTap: () => Navigator.pop(c, 'scan'),
          ),
          const SizedBox(height: 10),
          _ChoiceTile(
            key: const Key('otp.choice.key'),
            icon: Symbols.keyboard_rounded,
            title: t('enter_setup_key'),
            subtitle: t('otp_key_desc'),
            onTap: () => Navigator.pop(c, 'key'),
          ),
        ],
      ),
    ),
  );
  if (choice == null || !context.mounted) return const [];
  if (choice == 'key') return manual();
  bool accepts(String value) {
    try {
      final list = parseOtpInputMany(value);
      return list.any(
        (a) =>
            (kinds != OtpKinds.timeOnly || a.isTotp) &&
            (kinds != OtpKinds.counterOnly || !a.isTotp),
      );
    } on Object {
      return false;
    }
  }

  final text = await scanQrCode(
    context,
    validator: accepts,
    invalidMessage: t('invalid_otp_qr'),
  );
  if (text == null || !context.mounted) return const [];
  try {
    final list = parseOtpInputMany(text);
    final filtered = [
      for (final a in list)
        if ((kinds != OtpKinds.timeOnly || a.isTotp) &&
            (kinds != OtpKinds.counterOnly || !a.isTotp))
          a,
    ];
    if (filtered.isEmpty) throw const FormatException('wrong kind');
    return filtered;
  } on Object {
    showSnack(context, t('invalid_otp_qr'), kind: SnackKind.error);
    return const [];
  }
}

/// Sets up a single 2FA code (used inside login item editing).
Future<OtpAuth?> showOtpSetup(
  BuildContext context, {
  bool askNames = true,
  OtpKinds kinds = OtpKinds.any,
  String? issuer,
  String? account,
}) async {
  final list = await showOtpSetupMany(
    context,
    askNames: askNames,
    kinds: kinds,
    issuer: issuer,
    account: account,
  );
  return list.isEmpty ? null : list.first;
}

class _ChoiceTile extends StatelessWidget {
  const _ChoiceTile({
    super.key,
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.onTap,
  });
  final IconData icon;
  final String title;
  final String subtitle;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Material(
      color: scheme.surfaceContainerHighest.withValues(alpha: 0.5),
      borderRadius: BorderRadius.circular(20),
      clipBehavior: Clip.antiAlias,
      child: ListTile(
        contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        leading: ItemIcon(icon),
        title: Text(title),
        subtitle: Text(subtitle),
        trailing: const Icon(Symbols.chevron_right_rounded),
        onTap: onTap,
      ),
    );
  }
}

/// Typing a setup key: service and account names, the key (an `otpauth://` link also works), a
/// live preview of the code to compare with the website, and the rarely needed settings under
/// "Advanced Options".
class OtpEntryScreen extends StatefulWidget {
  const OtpEntryScreen({
    super.key,
    this.askNames = true,
    this.kinds = OtpKinds.any,
    this.issuer,
    this.account,
    this.allowMigrationBatch = false,
  });

  final bool askNames;
  final OtpKinds kinds;
  final String? issuer;
  final String? account;
  final bool allowMigrationBatch;

  @override
  State<OtpEntryScreen> createState() => _OtpEntryScreenState();
}

class _OtpEntryScreenState extends State<OtpEntryScreen> {
  final _form = GlobalKey<FormState>();
  late final _issuer = TextEditingController(text: widget.issuer ?? '');
  late final _account = TextEditingController(text: widget.account ?? '');
  final _secret = TextEditingController();
  final _counter = TextEditingController(text: '0');
  late bool _counterBased = widget.kinds == OtpKinds.counterOnly;
  int _digits = 6;
  int _period = 30;
  OtpAlgorithm _algorithm = OtpAlgorithm.sha1;
  bool _advanced = false;

  @override
  void dispose() {
    for (final c in [_issuer, _account, _secret, _counter]) {
      c.dispose();
    }
    super.dispose();
  }

  String? _normalized() {
    try {
      final s = Otp.normalizeSecret(_secret.text);
      return s.isEmpty || base32Decode(s).isEmpty ? null : s;
    } on Object {
      return null;
    }
  }

  /// A pasted `otpauth://` link fills in everything it carries; `otpauth-migration://` bulk-imports.
  void _onSecretChanged(String v) {
    final trimmed = _cleanOtpInput(v);
    final lower = trimmed.toLowerCase();
    if (lower.startsWith('otpauth-migration:')) {
      if (widget.allowMigrationBatch) {
        try {
          final list = parseOtpInputMany(trimmed);
          final filtered = [
            for (final a in list)
              if ((widget.kinds != OtpKinds.timeOnly || a.isTotp) &&
                  (widget.kinds != OtpKinds.counterOnly || !a.isTotp))
                a,
          ];
          if (filtered.isNotEmpty) {
            Navigator.of(context).pop(filtered);
            return;
          }
        } on Object {
          // Wait for complete paste or invalid URI.
        }
      }
      setState(() {});
      return;
    }
    if (!lower.startsWith('otpauth:')) {
      setState(() {});
      return;
    }
    try {
      final a = Otp.parseUri(v.trim());
      // A login's 2FA field takes time-based codes only (and vice versa): reject the wrong
      // kind instead of switching to a mode the form cannot submit here.
      if ((widget.kinds == OtpKinds.timeOnly && a.totp == null) ||
          (widget.kinds == OtpKinds.counterOnly && a.hotp == null)) {
        showSnack(context, t('invalid_otp_qr'), kind: SnackKind.error);
        setState(() {});
        return;
      }
      setState(() {
        if (a.issuer != null && _issuer.text.isEmpty) _issuer.text = a.issuer!;
        if (a.label != null && _account.text.isEmpty) _account.text = a.label!;
        if (a.totp case final totp?) {
          _counterBased = false;
          _secret.text = totp.secret;
          _digits = totp.digits;
          _period = totp.period;
          _algorithm = totp.algorithm;
        } else if (a.hotp case final hotp?) {
          _counterBased = true;
          _secret.text = hotp.secret;
          _digits = hotp.digits;
          _counter.text = '${hotp.counter}';
          _algorithm = hotp.algorithm;
        }
        _advanced =
            _advanced ||
            _digits != 6 ||
            _period != 30 ||
            _counterBased ||
            _algorithm != OtpAlgorithm.sha1;
      });
    } on Object {
      setState(() {});
    }
  }

  TotpValue? _previewTotp() {
    final s = _normalized();
    if (s == null || _counterBased) return null;
    return TotpValue(
      secret: s,
      algorithm: _algorithm,
      digits: _digits,
      period: _period,
    );
  }

  void _submit() {
    if (!_form.currentState!.validate()) return;
    final secret = _normalized()!;
    final issuer = _issuer.text.trim().isEmpty ? null : _issuer.text.trim();
    final account = _account.text.trim().isEmpty ? null : _account.text.trim();
    final auth = _counterBased
        ? OtpAuth(
            hotp: HotpValue(
              secret: secret,
              algorithm: _algorithm,
              digits: _digits,
              counter: int.tryParse(_counter.text.trim()) ?? 0,
            ),
            issuer: issuer,
            label: account,
          )
        : OtpAuth(
            totp: TotpValue(
              secret: secret,
              algorithm: _algorithm,
              digits: _digits,
              period: _period,
              issuer: issuer,
              label: account,
            ),
            issuer: issuer,
            label: account,
          );
    Navigator.pop(context, auth);
  }

  Widget _option<T extends Object>(
    String label,
    T value,
    List<(T, String)> options,
    ValueChanged<T> onChanged,
  ) => Padding(
    padding: const EdgeInsets.only(bottom: 14),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label, style: Theme.of(context).textTheme.labelLarge),
        const SizedBox(height: 8),
        SizedBox(
          width: double.infinity,
          child: Segmented<T>(
            segments: {for (final (v, l) in options) v: l},
            value: value,
            onChanged: (v) => setState(() => onChanged(v)),
          ),
        ),
      ],
    ),
  );

  @override
  Widget build(BuildContext context) {
    final preview = _previewTotp();
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(
        title: Text(t('enter_setup_key')),
        leading: const CloseButton(),
      ),
      // Always reachable, also with the advanced options open and the keyboard up.
      bottomNavigationBar: SafeArea(
        child: Padding(
          padding: EdgeInsets.fromLTRB(
            20,
            8,
            20,
            12 + MediaQuery.viewInsetsOf(context).bottom,
          ),
          child: FilledButton(
            key: const Key('otp.save'),
            onPressed: _submit,
            child: Text(widget.askNames ? t('add_2fa') : t('done')),
          ),
        ),
      ),
      body: Form(
        key: _form,
        child: PageBody(
          maxWidth: 560,
          child: ListView(
            padding: EdgeInsets.fromLTRB(
              20,
              4,
              20,
              bottomInset(context, extra: 32),
            ),
            children: [
              Text(
                t('otp_key_intro'),
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 20),
              if (widget.askNames) ...[
                TextFormField(
                  key: const Key('otp.issuer'),
                  controller: _issuer,
                  textCapitalization: TextCapitalization.words,
                  textInputAction: TextInputAction.next,
                  decoration: InputDecoration(
                    labelText: t('otp_service'),
                    hintText: 'GitHub',
                  ),
                  validator: (v) =>
                      (v == null || v.trim().isEmpty) ? t('required') : null,
                ),
                const SizedBox(height: 12),
                TextFormField(
                  key: const Key('otp.account'),
                  controller: _account,
                  autocorrect: false,
                  enableSuggestions: false,
                  textCapitalization: TextCapitalization.none,
                  keyboardType: TextInputType.emailAddress,
                  textInputAction: TextInputAction.next,
                  decoration: InputDecoration(
                    labelText: t('otp_account_optional'),
                    hintText: 'you@example.com',
                  ),
                ),
                const SizedBox(height: 12),
              ],
              TextFormField(
                key: const Key('otp.secret'),
                controller: _secret,
                autocorrect: false,
                enableSuggestions: false,
                enableIMEPersonalizedLearning: false,
                textCapitalization: TextCapitalization.characters,
                textInputAction: TextInputAction.done,
                onFieldSubmitted: (_) => _submit(),
                autofocus: !widget.askNames,
                style: const TextStyle(
                  fontFamily: 'monospace',
                  letterSpacing: 1,
                ),
                decoration: InputDecoration(
                  labelText: t('setup_key'),
                  hintText: 'JBSW Y3DP EHPK 3PXP',
                  suffixIcon: IconButton(
                    tooltip: t('paste'),
                    icon: const Icon(Symbols.content_paste_rounded),
                    onPressed: () async {
                      final d = await Clipboard.getData(Clipboard.kTextPlain);
                      final text = d?.text?.trim();
                      if (text == null || text.isEmpty) return;
                      _secret.text = text;
                      _onSecretChanged(text);
                    },
                  ),
                ),
                onChanged: _onSecretChanged,
                validator: (_) =>
                    _normalized() == null ? t('invalid_otp_secret') : null,
              ),
              if (preview != null) ...[
                const SizedBox(height: 12),
                _CodePreview(value: preview),
              ],
              const SizedBox(height: 8),
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: TextButton.icon(
                  key: const Key('otp.advanced'),
                  onPressed: () => setState(() => _advanced = !_advanced),
                  icon: Icon(
                    _advanced
                        ? Symbols.expand_less_rounded
                        : Symbols.expand_more_rounded,
                  ),
                  label: Text(t('advanced_options')),
                ),
              ),
              AnimatedSize(
                duration: const Duration(milliseconds: 200),
                curve: Curves.easeOutCubic,
                alignment: Alignment.topCenter,
                child: !_advanced
                    ? const SizedBox(width: double.infinity)
                    : Padding(
                        padding: const EdgeInsets.only(top: 8),
                        child: Column(
                          children: [
                            if (widget.kinds == OtpKinds.any)
                              _option<bool>(t('otp_type'), _counterBased, [
                                (false, t('otp_time_based')),
                                (true, t('otp_counter_based')),
                              ], (v) => _counterBased = v),
                            _option<int>(t('otp_digits'), _digits, [
                              (6, '6'),
                              (8, '8'),
                            ], (v) => _digits = v),
                            if (!_counterBased)
                              _option<int>(t('otp_interval'), _period, [
                                (30, tp('seconds_n', 30)),
                                (60, tp('seconds_n', 60)),
                              ], (v) => _period = v)
                            else
                              Padding(
                                padding: const EdgeInsets.only(bottom: 14),
                                child: TextField(
                                  controller: _counter,
                                  keyboardType: TextInputType.number,
                                  inputFormatters: [
                                    FilteringTextInputFormatter.digitsOnly,
                                  ],
                                  textInputAction: TextInputAction.done,
                                  onTapOutside: dismissKeyboard,
                                  decoration: InputDecoration(
                                    labelText: t('otp_counter'),
                                  ),
                                ),
                              ),
                            _option<OtpAlgorithm>(
                              t('otp_algorithm'),
                              _algorithm,
                              const [
                                (OtpAlgorithm.sha1, 'SHA-1'),
                                (OtpAlgorithm.sha256, 'SHA-256'),
                                (OtpAlgorithm.sha512, 'SHA-512'),
                              ],
                              (v) => _algorithm = v,
                            ),
                          ],
                        ),
                      ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The code the typed key produces right now, to compare with the website before saving.
/// Hidden on Liso Cloud Free, where codes are Premium (saving the key still works).
class _CodePreview extends ConsumerWidget {
  const _CodePreview({required this.value});
  final TotpValue value;

  @override
  Widget build(BuildContext context, WidgetRef ref) =>
      ref.watch(premiumProvider) ? _preview(context) : const SizedBox.shrink();

  Widget _preview(BuildContext context) => Ticker(
    builder: (context) {
      final theme = Theme.of(context);
      String code;
      try {
        code = TotpTile.group(Otp.totp(value));
      } on Object {
        return const SizedBox.shrink();
      }
      final left = Otp.secondsRemaining(value);
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        decoration: BoxDecoration(
          color: theme.colorScheme.primary.withValues(alpha: 0.08),
          borderRadius: BorderRadius.circular(18),
        ),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(t('otp_preview'), style: theme.textTheme.labelMedium),
                  const SizedBox(height: 2),
                  Text(code, style: otpCodeStyle(theme, urgent: left <= 5)),
                ],
              ),
            ),
            OtpCountdown(left: left, period: value.period),
          ],
        ),
      );
    },
  );
}
