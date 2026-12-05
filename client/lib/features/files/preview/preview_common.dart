// SPDX-License-Identifier: AGPL-3.0-only
// Shared pieces of the file previewers: the scope that carries Save and nested-open actions,
// text decoding with caps, a monospace style, the mode strip, notices and the fallback card.
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show compute;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../core/file_types.dart';
import '../../../l10n/l10n.dart';
import '../../../state/providers.dart';
import '../../../ui/dialogs.dart';
import '../../../ui/segmented.dart';
import '../../../ui/snack.dart';
import '../../../ui/theme.dart';
import '../../../ui/widgets.dart';
import 'file_icons.dart';

/// Actions and layout hints the previewers read from above.
class PreviewScope extends InheritedWidget {
  const PreviewScope({
    super.key,
    required super.child,
    this.compact = false,
    this.onSave,
    this.onOpenNested,
  });

  /// The narrow side panel: fewer toolbars, smaller paddings.
  final bool compact;

  /// Saves the previewed file (shown on fallback cards).
  final VoidCallback? onSave;

  /// Opens a file found inside this one (an archive entry, an email attachment).
  final void Function(String name, Uint8List bytes)? onOpenNested;

  static PreviewScope? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<PreviewScope>();

  static bool compactOf(BuildContext context) =>
      maybeOf(context)?.compact ?? false;

  @override
  bool updateShouldNotify(PreviewScope old) =>
      compact != old.compact ||
      onSave != old.onSave ||
      onOpenNested != old.onOpenNested;
}

/// Text shown in code and text views is capped so huge logs never freeze layout.
const int kTextPreviewCap = 1024 * 1024;

/// Syntax highlighting runs on at most this much text.
const int kHighlightCap = 256 * 1024;

/// Decodes [bytes] as text (UTF-8, or UTF-16 with a BOM), keeping at most [cap] bytes.
({String text, bool truncated}) decodePreviewText(
  Uint8List bytes, {
  int cap = kTextPreviewCap,
}) {
  final truncated = bytes.length > cap;
  var b = truncated ? Uint8List.sublistView(bytes, 0, cap) : bytes;
  if (b.length >= 2 &&
      ((b[0] == 0xFF && b[1] == 0xFE) || (b[0] == 0xFE && b[1] == 0xFF))) {
    final le = b[0] == 0xFF;
    final units = <int>[];
    for (var i = 2; i + 1 < b.length; i += 2) {
      units.add(le ? b[i] | (b[i + 1] << 8) : (b[i] << 8) | b[i + 1]);
    }
    return (text: String.fromCharCodes(units), truncated: truncated);
  }
  if (b.length >= 3 && b[0] == 0xEF && b[1] == 0xBB && b[2] == 0xBF) {
    b = Uint8List.sublistView(b, 3);
  }
  return (text: utf8.decode(b, allowMalformed: true), truncated: truncated);
}

/// True when [bytes] look like text (no NUL bytes in the first 8 KB, mostly printable).
bool looksLikeText(Uint8List bytes) {
  final n = bytes.length < 8192 ? bytes.length : 8192;
  if (n == 0) return true;
  var odd = 0;
  for (var i = 0; i < n; i++) {
    final c = bytes[i];
    if (c == 0) return false;
    if (c < 9 || (c > 13 && c < 32)) odd++;
  }
  return odd / n < 0.05;
}

TextStyle monoStyle(BuildContext context, {double size = 12.5, Color? color}) =>
    TextStyle(
      fontFamily: 'monospace',
      fontFamilyFallback: const [
        'SF Mono',
        'Menlo',
        'Consolas',
        'Roboto Mono',
        'Courier New',
      ],
      fontSize: size,
      height: 1.45,
      color: color ?? Theme.of(context).colorScheme.onSurface,
    );

/// Copies preview text through the app's secure clipboard (auto-clear and cleared on lock).
Future<void> copyPreviewText(BuildContext context, String text) async {
  final clip = ProviderScope.containerOf(
    context,
    listen: false,
  ).read(clipboardProvider);
  await clip.copy(text);
  if (context.mounted) {
    showSnack(context, t('copied_to_clipboard'), kind: SnackKind.success);
  }
}

/// Links inside previewed content open only after the user taps them and confirms.
Future<void> confirmOpenLink(BuildContext context, String url) async {
  final uri = Uri.tryParse(url.trim());
  if (uri == null || !{'http', 'https', 'mailto'}.contains(uri.scheme)) {
    showSnack(context, t('preview_link_blocked'), kind: SnackKind.error);
    return;
  }
  final ok = await confirmDialog(
    context,
    title: t('preview_open_link_title'),
    message: t('preview_open_link_desc', args: {'url': uri.toString()}),
    confirmLabel: t('open'),
  );
  if (ok) await launchUrl(uri, mode: LaunchMode.externalApplication);
}

/// A strip above a viewer: an optional mode switch and trailing actions.
class PreviewStrip extends StatelessWidget {
  const PreviewStrip({super.key, this.modes, this.trailing = const []});

  final Widget? modes;
  final List<Widget> trailing;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: scheme.outlineVariant)),
      ),
      child: Row(
        children: [
          if (modes != null) Flexible(child: modes!),
          const Spacer(),
          ...trailing,
        ],
      ),
    );
  }
}

/// A two-option switch for a preview mode strip (Rendered / Source and the like).
class PreviewModeSwitch extends StatelessWidget {
  const PreviewModeSwitch({
    super.key,
    required this.left,
    required this.right,
    required this.rightSelected,
    required this.onChanged,
  });
  final String left;
  final String right;
  final bool rightSelected;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) => SizedBox(
    width: 240,
    child: Segmented<bool>(
      segments: {false: left, true: right},
      value: rightSelected,
      onChanged: onChanged,
    ),
  );
}

/// A small icon button for preview strips.
class StripButton extends StatelessWidget {
  const StripButton({
    super.key,
    required this.icon,
    required this.tooltip,
    required this.onPressed,
    this.active = false,
  });
  final IconData icon;
  final String tooltip;
  final VoidCallback? onPressed;
  final bool active;

  @override
  Widget build(BuildContext context) => IconButton(
    visualDensity: VisualDensity.compact,
    iconSize: 18,
    tooltip: tooltip,
    color: active ? Theme.of(context).colorScheme.primary : null,
    onPressed: onPressed,
    icon: Icon(icon),
  );
}

/// "Showing the first N rows" and similar notes under a capped view.
class PreviewNotice extends StatelessWidget {
  const PreviewNotice(this.text, {super.key});
  final String text;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      child: Text(
        text,
        textAlign: TextAlign.center,
        style: theme.textTheme.labelSmall?.copyWith(
          color: theme.colorScheme.onSurfaceVariant,
        ),
      ),
    );
  }
}

/// A search field sized for preview strips.
class PreviewSearchField extends StatelessWidget {
  const PreviewSearchField({
    super.key,
    required this.hint,
    required this.onChanged,
    this.controller,
    this.autofocus = false,
  });
  final String hint;
  final ValueChanged<String> onChanged;
  final TextEditingController? controller;
  final bool autofocus;

  @override
  Widget build(BuildContext context) => SizedBox(
    height: 40,
    child: TextField(
      controller: controller,
      autofocus: autofocus,
      autocorrect: false,
      textInputAction: TextInputAction.search,
      style: Theme.of(context).textTheme.bodySmall,
      decoration: InputDecoration(
        isDense: true,
        prefixIcon: const Icon(Symbols.search_rounded, size: 18),
        hintText: hint,
        contentPadding: const EdgeInsets.symmetric(vertical: 8),
      ).pill(context),
      onChanged: onChanged,
    ),
  );
}

/// The fallback when a file has no on-device viewer, is too large, or fails to parse: the
/// file's details and a Save action. Nothing is ever sent anywhere to render it.
class NoPreviewCard extends StatelessWidget {
  const NoPreviewCard({
    super.key,
    required this.name,
    required this.size,
    this.mime,
    this.message,
  });
  final String name;
  final int size;
  final String? mime;
  final String? message;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final scope = PreviewScope.maybeOf(context);
    final compact = scope?.compact ?? false;
    final type = (mime == null || mime!.isEmpty) ? mimeForName(name) : mime!;
    return Center(
      key: const Key('preview.none'),
      child: SingleChildScrollView(
        padding: EdgeInsets.all(compact ? 12 : 24),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 380),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                fileIconFor(type, name),
                size: compact ? 48 : 64,
                color: scheme.onSurfaceVariant,
              ),
              const SizedBox(height: 12),
              if (!compact)
                Text(
                  name,
                  textAlign: TextAlign.center,
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
              const SizedBox(height: 6),
              Text(
                message ?? t('no_preview'),
                textAlign: TextAlign.center,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
              if (!compact) ...[
                const SizedBox(height: 12),
                Text(
                  '$type · ${formatBytes(size)}',
                  textAlign: TextAlign.center,
                  style: theme.textTheme.labelMedium?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
                if (scope?.onSave != null) ...[
                  const SizedBox(height: 20),
                  FilledButton.icon(
                    key: const Key('preview.save'),
                    onPressed: scope!.onSave,
                    icon: const Icon(Symbols.download_rounded),
                    label: Text(t('download')),
                  ),
                ],
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// A rounded panel for cards inside previews (calendar events, contacts, headers).
class PreviewCard extends StatelessWidget {
  const PreviewCard({super.key, required this.child, this.padding});
  final Widget child;
  final EdgeInsetsGeometry? padding;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: padding ?? const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: softFill(scheme),
        borderRadius: BorderRadius.circular(16),
      ),
      child: child,
    );
  }
}

/// Label/value row used by the card views.
class MetaRow extends StatelessWidget {
  const MetaRow({
    super.key,
    required this.label,
    required this.value,
    this.copyable = false,
  });
  final String label;
  final String value;
  final bool copyable;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          SizedBox(
            width: 88,
            child: Text(
              label,
              style: theme.textTheme.labelSmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ),
          Expanded(
            child: SelectableText(value, style: theme.textTheme.bodySmall),
          ),
          if (copyable)
            StripButton(
              icon: Symbols.content_copy_rounded,
              tooltip: t('copy'),
              onPressed: () => copyPreviewText(context, value),
            ),
        ],
      ),
    );
  }
}

/// Runs [parse] on [input] in a background isolate when [size] is large (on the web, compute
/// runs on the same thread). Small inputs parse inline so short files render at once.
Future<R> parseOffThread<Q, R>(
  R Function(Q input) parse,
  Q input, {
  required int size,
  int inlineBelow = 128 * 1024,
}) async {
  if (size < inlineBelow) return parse(input);
  return compute(parse, input);
}
