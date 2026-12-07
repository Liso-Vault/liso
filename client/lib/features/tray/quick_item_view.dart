// SPDX-License-Identifier: AGPL-3.0-only
import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:liso_contracts/liso_contracts.dart';
import 'package:liso_packs/liso_packs.dart';
import 'package:liso_sdk/liso_sdk.dart';
import 'package:material_ui/material_ui.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../l10n/l10n.dart';
import '../../state/vault_repository.dart';
import '../../ui/icons.dart';
import '../../ui/widgets.dart';
import '../vault/field_views.dart';
import 'quick_panel_entries.dart';

/// One copyable line of an item in the quick panel.
class QuickField {
  const QuickField({
    required this.id,
    required this.label,
    required this.text,
    this.sensitive = false,
    this.totp,
    this.hotp,
    this.link,
  });

  final String id;
  final String label;

  /// What shows and copies (empty for a TOTP or HOTP line: the code is made on demand).
  final String text;
  final bool sensitive;
  final TotpValue? totp;
  final OtpEntry? hotp;
  final Uri? link;

  bool get isCode => totp != null || hotp != null;
}

/// The lines the quick panel shows for [vi]: every field with a value, in the item's order.
/// Layout fields, tags and attachments stay in the main window.
List<QuickField> quickFields(VaultItem vi, Template? tmpl) {
  final out = <QuickField>[];
  for (final f in vi.item.fields) {
    if (layoutFieldTypes.contains(f.type)) continue;
    final label = fieldLabel(f, tmpl);
    switch (f) {
      case ItemFieldTags():
        continue;
      case ItemFieldTotp(:final value?):
        out.add(QuickField(id: f.id, label: label, text: '', totp: value));
      case ItemFieldHotp(:final value?):
        out.add(
          QuickField(
            id: f.id,
            label: label,
            text: '',
            hotp: OtpEntry(
              vaultId: vi.vaultId,
              item: vi.item,
              fieldId: f.id,
              hotp: value,
            ),
          ),
        );
      case ItemFieldSshKey(:final value?):
        if (value.publicKey.isNotEmpty) {
          out.add(
            QuickField(
              id: '${f.id}.public',
              label: label,
              text: value.publicKey,
            ),
          );
        }
        if (value.privateKey.isNotEmpty) {
          out.add(
            QuickField(
              id: '${f.id}.private',
              label: label,
              text: value.privateKey,
              sensitive: true,
            ),
          );
        }
      default:
        final text = fieldText(f);
        if (text.trim().isEmpty) continue;
        out.add(
          QuickField(
            id: f.id,
            label: label,
            text: text,
            sensitive: f.sensitive,
            link: f.type == 'url' ? openableUrl(text) : null,
          ),
        );
    }
  }
  return out;
}

/// An item opened in the quick panel: its fields with copy buttons, hidden values with a
/// reveal button, live codes, and Open Liso for everything else. A protected item shows only
/// its title until the user authenticates; [onAuthenticate] asks.
class QuickItemView extends ConsumerStatefulWidget {
  const QuickItemView({
    super.key,
    required this.entry,
    required this.authenticated,
    required this.onBack,
    required this.onOpen,
    required this.onAuthenticate,
    required this.onCopy,
    required this.onRevealAuth,
    required this.onUpgrade,
  });

  final QuickEntry entry;

  /// The user authenticated for this item while it is open (protected items).
  final bool authenticated;
  final VoidCallback onBack;
  final VoidCallback onOpen;
  final Future<void> Function() onAuthenticate;

  /// Copies [field] (the panel then closes).
  final void Function(QuickField field) onCopy;

  /// Before a hidden value is shown: false keeps it hidden (the "Touch ID before a password"
  /// setting).
  final Future<bool> Function() onRevealAuth;
  final VoidCallback onUpgrade;

  @override
  ConsumerState<QuickItemView> createState() => _QuickItemViewState();
}

class _QuickItemViewState extends ConsumerState<QuickItemView> {
  final Set<String> _shown = {};
  bool _revealed = false;

  @override
  void initState() {
    super.initState();
    // A protected item asks right away: opening it is the request to see it.
    if (widget.entry.protected && !widget.authenticated) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) unawaited(widget.onAuthenticate());
      });
    }
  }

  Future<void> _toggle(QuickField f) async {
    if (_shown.contains(f.id)) {
      setState(() => _shown.remove(f.id));
      return;
    }
    if (!_revealed && !widget.authenticated) {
      if (!await widget.onRevealAuth()) return;
      _revealed = true;
    }
    if (mounted) setState(() => _shown.add(f.id));
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final e = widget.entry;
    final repo = ref.watch(vaultRepositoryProvider);
    final locked = e.protected && !widget.authenticated;
    final fields = locked
        ? const <QuickField>[]
        : quickFields(e.vi, repo?.templateFor(e.item));
    return Column(
      key: Key('quick.item.${e.itemKey}'),
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(4, 6, 4, 6),
          child: Row(
            children: [
              IconButton(
                key: const Key('quick.item.back'),
                tooltip: MaterialLocalizations.of(context).backButtonTooltip,
                onPressed: widget.onBack,
                icon: const Icon(Symbols.arrow_back_rounded),
              ),
              ItemAvatar(
                template: repo?.templateFor(e.item),
                title: e.item.title,
                item: e.item,
                vaultId: e.vi.vaultId,
                issuer: e.otp?.totp?.issuer,
                size: 32,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  e.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.titleMedium,
                ),
              ),
              TextButton.icon(
                key: const Key('quick.item.open'),
                onPressed: widget.onOpen,
                icon: const Icon(Symbols.open_in_new_rounded, size: 18),
                label: Text(t('open')),
              ),
            ],
          ),
        ),
        const Divider(height: 1),
        Expanded(
          child: locked
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Symbols.shield_lock_rounded,
                          size: 40,
                          color: scheme.onSurfaceVariant,
                        ),
                        const SizedBox(height: 12),
                        Text(t('protected'), style: theme.textTheme.titleSmall),
                        const SizedBox(height: 12),
                        FilledButton(
                          key: const Key('quick.item.authenticate'),
                          onPressed: widget.onAuthenticate,
                          child: Text(t('authenticate_to_view')),
                        ),
                      ],
                    ),
                  ),
                )
              : fields.isEmpty
              ? Center(
                  child: Text(
                    t('quick_panel_empty'),
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                )
              : ListView(
                  key: const Key('quick.item.fields'),
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  children: [
                    for (final f in fields)
                      _QuickFieldRow(
                        key: Key('quick.field.${f.id}'),
                        field: f,
                        shown: _shown.contains(f.id),
                        codesAllowed: e.codesAllowed,
                        onCopy: () => widget.onCopy(f),
                        onToggle: () => unawaited(_toggle(f)),
                        onUpgrade: widget.onUpgrade,
                      ),
                  ],
                ),
        ),
      ],
    );
  }
}

class _QuickFieldRow extends StatelessWidget {
  const _QuickFieldRow({
    super.key,
    required this.field,
    required this.shown,
    required this.codesAllowed,
    required this.onCopy,
    required this.onToggle,
    required this.onUpgrade,
  });

  final QuickField field;
  final bool shown;
  final bool codesAllowed;
  final VoidCallback onCopy;
  final VoidCallback onToggle;
  final VoidCallback onUpgrade;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final f = field;
    final codeLocked = f.isCode && !codesAllowed;
    Widget value;
    if (codeLocked) {
      value = Icon(
        Symbols.lock_rounded,
        size: 18,
        color: scheme.onSurfaceVariant,
      );
    } else if (f.totp != null) {
      value = _QuickCode(value: f.totp!);
    } else if (f.hotp != null) {
      value = Text(
        t('hotp_desc'),
        style: theme.textTheme.bodySmall?.copyWith(
          color: scheme.onSurfaceVariant,
        ),
      );
    } else {
      value = Text(
        f.sensitive && !shown ? '•' * f.text.length.clamp(8, 12) : f.text,
        maxLines: shown ? 6 : 2,
        overflow: TextOverflow.ellipsis,
        style: theme.textTheme.bodyMedium?.copyWith(
          letterSpacing: f.sensitive && !shown ? 2 : null,
        ),
      );
    }
    return InkWell(
      onTap: codeLocked ? onUpgrade : onCopy,
      child: Padding(
        padding: const EdgeInsetsDirectional.fromSTEB(16, 8, 8, 8),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    f.label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.labelMedium?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 2),
                  value,
                ],
              ),
            ),
            if (codeLocked)
              TextButton(onPressed: onUpgrade, child: Text(t('upgrade')))
            else ...[
              if (f.link != null)
                IconButton(
                  tooltip: t('open'),
                  visualDensity: VisualDensity.compact,
                  iconSize: 20,
                  icon: const Icon(Symbols.open_in_browser_rounded),
                  onPressed: () => unawaited(
                    launchUrl(f.link!, mode: LaunchMode.externalApplication),
                  ),
                ),
              if (f.sensitive)
                IconButton(
                  key: Key('quick.field.reveal.${f.id}'),
                  tooltip: shown ? t('hide') : t('show'),
                  visualDensity: VisualDensity.compact,
                  iconSize: 20,
                  icon: Icon(
                    shown
                        ? Symbols.visibility_off_rounded
                        : Symbols.visibility_rounded,
                  ),
                  onPressed: onToggle,
                ),
              IconButton(
                key: Key('quick.field.copy.${f.id}'),
                tooltip: t('copy'),
                visualDensity: VisualDensity.compact,
                iconSize: 20,
                icon: const Icon(Symbols.content_copy_rounded),
                onPressed: onCopy,
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _QuickCode extends StatelessWidget {
  const _QuickCode({required this.value});
  final TotpValue value;

  @override
  Widget build(BuildContext context) => Ticker(
    builder: (context) {
      String code;
      try {
        code = Otp.totp(value);
      } on Object {
        return const SizedBox();
      }
      final left = Otp.secondsRemaining(value);
      final theme = Theme.of(context);
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            TotpTile.group(code),
            style: otpCodeStyle(theme, urgent: left <= 5, fontSize: 18),
          ),
          const SizedBox(width: 8),
          OtpCountdown(left: left, period: value.period, size: 20),
        ],
      );
    },
  );
}
