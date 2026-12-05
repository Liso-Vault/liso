// SPDX-License-Identifier: AGPL-3.0-only
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:liso_contracts/liso_contracts.dart';
import 'package:liso_packs/liso_packs.dart';
import 'package:liso_sdk/liso_sdk.dart';
import 'package:material_ui/material_ui.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../l10n/l10n.dart';
import '../cloud/cloud_plan.dart';
import '../cloud/upsell.dart' show noteTrialOtpUse;
import '../../ui/humane_time.dart';
import '../../ui/phone_format.dart';
import '../../ui/theme.dart';
import '../../ui/widgets.dart';
import 'item_extras.dart' show showLargeTypeDialog;

/// Label for a field: its own label, else the template field's, else the type name.
String fieldLabel(ItemField f, Template? tmpl) =>
    f.label ?? tmpl?.field(f.id)?.label ?? t('field_${f.type}');

/// Text form of a value for display and copying. Dates read "12 March 2026" and card expiry
/// dates "03/27"; values in other formats (older imports) are shown as stored.
String fieldText(ItemField f) {
  final v = fieldValue(f);
  return switch (v) {
    null => '',
    final String s when f.type == 'date' => displayDateValue(s),
    final String s when f.type == 'monthYear' => displayMonthYear(s),
    final String s => s,
    final bool b => b ? t('yes') : t('no'),
    final num n => n % 1 == 0 ? n.toInt().toString() : n.toString(),
    final List<Object?> l => l.join(', '),
    final Map<String, Object?> m when f.type == 'address' => [
      m['street1'],
      m['street2'],
      [
        m['city'],
        m['state'],
        m['zip'],
      ].where((x) => x != null && '$x'.isNotEmpty).join(' '),
      m['country'],
    ].where((x) => x != null && '$x'.isNotEmpty).join('\n'),
    final Map<String, Object?> m when f.type == 'coordinates' =>
      '${m['lat']}, ${m['lng']}',
    final Map<String, Object?> m when f.type == 'sshKey' =>
      '${m['public_key'] ?? ''}',
    final Map<String, Object?> m when f.type == 'passkey' =>
      '${m['rp_id'] ?? ''}',
    _ => '',
  };
}

bool fieldIsEmpty(ItemField f) {
  if (layoutFieldTypes.contains(f.type)) return false;
  final v = fieldValue(f);
  return v == null || (v is String && v.isEmpty) || (v is List && v.isEmpty);
}

/// An http(s) link worth opening from a field, or null.
Uri? openableUrl(String text) {
  final s = text.trim();
  if (s.isEmpty || s.contains(' ')) return null;
  final u = Uri.tryParse(s.contains('://') ? s : 'https://$s');
  if (u == null ||
      !(u.scheme == 'https' || u.scheme == 'http') ||
      !u.host.contains('.')) {
    return null;
  }
  return u;
}

/// A label above its value, like a printed card: the row the item details are made of. Tapping
/// a copyable row copies its value.
class FieldRow extends StatelessWidget {
  const FieldRow({
    super.key,
    required this.label,
    required this.value,
    this.onTap,
    this.trailing = const [],
    this.valueStyle,
  });

  final String label;
  final Widget value;
  final VoidCallback? onTap;
  final List<Widget> trailing;
  final TextStyle? valueStyle;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsetsDirectional.fromSTEB(16, 10, 8, 10),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    label,
                    style: theme.textTheme.labelMedium?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 3),
                  DefaultTextStyle.merge(
                    style: valueStyle ?? theme.textTheme.bodyLarge,
                    child: value,
                  ),
                ],
              ),
            ),
            ...trailing,
          ],
        ),
      ),
    );
  }
}

/// A rounded card of field rows with hairlines between them.
class FieldGroup extends StatelessWidget {
  const FieldGroup({super.key, required this.children});
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final dark = Theme.of(context).brightness == Brightness.dark;
    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: dark ? scheme.surfaceContainerHigh : scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(20),
      ),
      child: Material(
        type: MaterialType.transparency,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (final (i, c) in children.indexed) ...[
              if (i > 0)
                Divider(
                  height: 1,
                  indent: 16,
                  endIndent: 16,
                  color: scheme.outlineVariant.withValues(alpha: 0.4),
                ),
              c,
            ],
          ],
        ),
      ),
    );
  }
}

class FieldView extends ConsumerWidget {
  const FieldView({
    super.key,
    required this.field,
    required this.template,
    this.onNextHotp,
  });
  final ItemField field;
  final Template? template;
  final Future<String> Function()? onNextHotp;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final f = field;
    final label = fieldLabel(f, template);
    switch (f) {
      case ItemFieldSection():
        return SectionTitle(label);
      case ItemFieldDivider():
        return const Divider();
      case ItemFieldSpacer():
        return const SizedBox(height: 16);
      case ItemFieldTotp(:final value?):
        return TotpTile(label: label, value: value);
      case ItemFieldHotp():
        if (!ref.watch(premiumProvider)) return LockedOtpRow(label: label);
        return FieldRow(
          label: label,
          value: Text(t('hotp_desc')),
          valueStyle: Theme.of(context).textTheme.bodyMedium,
          trailing: [if (onNextHotp != null) _HotpButton(onNext: onNextHotp!)],
        );
      case ItemFieldTags(:final value):
        return FieldRow(
          label: label,
          value: Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [for (final tag in value) Chip(label: Text(tag))],
          ),
        );
      case ItemFieldSshKey(:final value?):
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (value.publicKey.isNotEmpty)
              FieldRow(
                label:
                    template?.field('public_key')?.label ??
                    t('copy_public_key'),
                value: Text(
                  value.publicKey,
                  style: const TextStyle(fontFamily: 'monospace'),
                ),
                onTap: () =>
                    copyValue(context, ref, value.publicKey, sensitive: false),
                trailing: [
                  CopyButton(value: value.publicKey, sensitive: false),
                ],
              ),
            if (value.fingerprint.isNotEmpty)
              FieldRow(
                label: t('ssh_fingerprint'),
                value: Text(
                  value.fingerprint,
                  style: const TextStyle(fontFamily: 'monospace'),
                ),
                onTap: () => copyValue(
                  context,
                  ref,
                  value.fingerprint,
                  sensitive: false,
                ),
                trailing: [
                  CopyButton(value: value.fingerprint, sensitive: false),
                ],
              ),
            if (value.privateKey.isNotEmpty)
              SecretTile(
                key: ValueKey('${f.id}:${f.type}:private'),
                label: label,
                value: value.privateKey,
                monospace: true,
              ),
          ],
        );
      case ItemFieldPasskey(:final value?):
        final summary = [
          value.rpId,
          if (value.userName.isNotEmpty) value.userName,
        ].join(' · ');
        return FieldRow(
          label: label,
          value: Text(summary),
          onTap: value.rpId.isEmpty
              ? null
              : () => copyValue(context, ref, value.rpId, sensitive: false),
          trailing: [
            if (value.rpId.isNotEmpty)
              CopyButton(value: value.rpId, sensitive: false),
          ],
        );
      default:
        final text = fieldText(f);
        if (f.sensitive) {
          return SecretTile(
            key: ValueKey('${f.id}:${f.type}'),
            label: label,
            value: text,
            monospace: true,
          );
        }
        final link = f.type == 'url' ? openableUrl(text) : null;
        return FieldRow(
          label: label,
          // Phone numbers are grouped for reading only; tap and Copy use the stored text.
          value: Text(f.type == 'phone' ? formatPhoneForDisplay(text) : text),
          onTap: text.isEmpty
              ? null
              : () => copyValue(context, ref, text, sensitive: false),
          trailing: [
            if (link != null)
              IconButton(
                tooltip: t('open'),
                icon: const Icon(Symbols.open_in_new_rounded),
                onPressed: () =>
                    launchUrl(link, mode: LaunchMode.externalApplication),
              ),
            CopyButton(value: text, sensitive: false),
          ],
        );
    }
  }
}

class SecretTile extends ConsumerStatefulWidget {
  const SecretTile({
    super.key,
    required this.label,
    required this.value,
    this.monospace = false,
  });
  final String label;
  final String value;
  final bool monospace;

  @override
  ConsumerState<SecretTile> createState() => _SecretTileState();
}

class _SecretTileState extends ConsumerState<SecretTile> {
  bool _shown = false;

  @override
  void didUpdateWidget(covariant SecretTile oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.value != widget.value || oldWidget.label != widget.label) {
      _shown = false;
    }
  }

  @override
  Widget build(BuildContext context) => FieldRow(
    label: widget.label,
    onTap: widget.value.isEmpty
        ? null
        : () => copyValue(context, ref, widget.value),
    value: Text(
      _shown
          ? widget.value
          : (widget.value.isEmpty
                ? ''
                : '•' * widget.value.length.clamp(8, 12)),
      style: widget.monospace && _shown
          ? const TextStyle(
              fontFamily: kIsWeb ? uiFontFamily : 'monospace',
              fontFamilyFallback: [
                'ui-monospace',
                'SFMono-Regular',
                'Menlo',
                'Consolas',
                uiFontFamily,
              ],
              fontFeatures: [FontFeature.tabularFigures()],
            )
          : (_shown ? null : const TextStyle(letterSpacing: 2)),
    ),
    trailing: [
      if (widget.value.isNotEmpty)
        IconButton(
          tooltip: t('large_type'),
          icon: const Icon(Symbols.text_increase_rounded),
          onPressed: () => showLargeTypeDialog(
            context,
            label: widget.label,
            value: widget.value,
          ),
        ),
      IconButton(
        tooltip: _shown ? t('hide') : t('show'),
        icon: Icon(
          _shown ? Symbols.visibility_off_rounded : Symbols.visibility_rounded,
        ),
        onPressed: () => setState(() => _shown = !_shown),
      ),
      CopyButton(value: widget.value),
    ],
  );
}

/// The look of a one-time code: large, evenly spaced digits; red in the last seconds.
TextStyle? otpCodeStyle(
  ThemeData theme, {
  bool urgent = false,
  double? fontSize,
}) => theme.textTheme.headlineSmall?.copyWith(
  fontSize: fontSize,
  fontWeight: FontWeight.w600,
  letterSpacing: 1.5,
  fontFeatures: const [FontFeature.tabularFigures()],
  color: urgent ? theme.colorScheme.error : theme.colorScheme.primary,
);

/// Seconds left on a time-based code, as a ring that empties.
class OtpCountdown extends StatelessWidget {
  const OtpCountdown({
    super.key,
    required this.left,
    required this.period,
    this.size = 32,
  });
  final int left;
  final int period;
  final double size;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final urgent = left <= 5;
    final color = urgent ? theme.colorScheme.error : theme.colorScheme.primary;
    return SizedBox.square(
      dimension: size,
      child: Stack(
        alignment: Alignment.center,
        children: [
          CircularProgressIndicator(
            value: period == 0 ? 0 : left / period,
            strokeWidth: 3,
            color: color,
            backgroundColor: color.withValues(alpha: 0.15),
          ),
          Text(
            '$left',
            style: theme.textTheme.labelSmall?.copyWith(
              color: color,
              fontWeight: FontWeight.w700,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ],
      ),
    );
  }
}

/// A blurred stand-in for a 2FA code on Liso Cloud Free, so the locked row reads as a code.
/// Never the real code: the digits are a fixed placeholder.
class BlurredCodePreview extends StatelessWidget {
  const BlurredCodePreview({super.key});

  static const String _placeholder = '482 913';

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final style = theme.textTheme.titleMedium;
    // A blur mask on the glyph paint, not an ImageFiltered layer: no offscreen layer per row,
    // which kept long free-plan 2FA lists janky on phones and the web.
    return ExcludeSemantics(
      child: Text(
        _placeholder,
        key: const Key('otp.blurred'),
        style: style?.copyWith(
          fontWeight: FontWeight.w700,
          letterSpacing: 1.5,
          fontFeatures: const [FontFeature.tabularFigures()],
          foreground: Paint()
            ..color = style.color ?? theme.colorScheme.onSurface
            ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 4.5),
        ),
      ),
    );
  }
}

/// [BlurredCodePreview] followed by the "Upgrade to see codes" line.
class LockedCodeValue extends StatelessWidget {
  const LockedCodeValue({super.key, this.textKey});
  final Key? textKey;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        const BlurredCodePreview(),
        const SizedBox(width: 12),
        Flexible(
          child: Text(
            t('otp_locked_code'),
            key: textKey,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.bodyMedium?.copyWith(
              color: theme.colorScheme.primary,
            ),
          ),
        ),
      ],
    );
  }
}

/// A 2FA field on Liso Cloud Free: the secret stays stored (and exportable) but the code is
/// Premium, so the row shows a blurred placeholder and a lock and opens the paywall. See
/// [premiumProvider].
class LockedOtpRow extends StatelessWidget {
  const LockedOtpRow({super.key, required this.label});
  final String label;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return FieldRow(
      key: const Key('otp.locked'),
      label: label,
      onTap: () => openPremiumPaywall(context, PaywallReason.totp),
      value: const LockedCodeValue(),
      trailing: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8),
          child: Icon(
            Symbols.lock_rounded,
            color: theme.colorScheme.onSurfaceVariant,
            semanticLabel: t('premium_feature'),
          ),
        ),
      ],
    );
  }
}

/// Live TOTP code with a countdown; tap to copy. Locked on Liso Cloud Free ([LockedOtpRow]).
class TotpTile extends ConsumerWidget {
  const TotpTile({
    super.key,
    required this.label,
    required this.value,
    this.subtitle,
  });
  final String label;
  final TotpValue value;
  final String? subtitle;

  static String group(String code) => code.length == 6
      ? '${code.substring(0, 3)} ${code.substring(3)}'
      : code.length == 8
      ? '${code.substring(0, 4)} ${code.substring(4)}'
      : code;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (!ref.watch(premiumProvider)) {
      return LockedOtpRow(
        label: subtitle == null ? label : '$label · $subtitle',
      );
    }
    return _liveCode(context, ref);
  }

  Widget _liveCode(BuildContext context, WidgetRef ref) => Ticker(
    builder: (context) {
      String code;
      try {
        code = Otp.totp(value);
      } on Object {
        code = '';
      }
      final left = code.isEmpty ? 0 : Otp.secondsRemaining(value);
      final nextCode = code.isNotEmpty && left <= 5
          ? Otp.nextTotp(value)
          : null;
      final theme = Theme.of(context);
      return FieldRow(
        label: subtitle == null ? label : '$label · $subtitle',
        onTap: code.isEmpty
            ? null
            : () {
                noteTrialOtpUse(ref);
                copyValue(context, ref, code);
              },
        value: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(code.isEmpty ? t('invalid_otp_secret') : group(code)),
            if (nextCode != null)
              Text(
                t('next_code_preview', args: {'code': group(nextCode)}),
                style: theme.textTheme.labelSmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
          ],
        ),
        valueStyle: code.isEmpty
            ? theme.textTheme.bodyLarge?.copyWith(
                color: theme.colorScheme.error,
              )
            : otpCodeStyle(theme, urgent: left <= 5),
        trailing: [
          if (code.isNotEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8),
              child: OtpCountdown(left: left, period: value.period),
            ),
        ],
      );
    },
  );
}

class _HotpButton extends ConsumerStatefulWidget {
  const _HotpButton({required this.onNext});
  final Future<String> Function() onNext;

  @override
  ConsumerState<_HotpButton> createState() => _HotpButtonState();
}

class _HotpButtonState extends ConsumerState<_HotpButton> {
  String? _code;

  @override
  Widget build(BuildContext context) => _code == null
      ? TextButton(
          onPressed: () async {
            final c = await widget.onNext();
            if (mounted) setState(() => _code = c);
          },
          child: Text(t('show_next_code')),
        )
      : TextButton(
          onPressed: () => copyValue(context, ref, _code!),
          child: Text(
            TotpTile.group(_code!),
            style: otpCodeStyle(Theme.of(context), fontSize: 18),
          ),
        );
}
