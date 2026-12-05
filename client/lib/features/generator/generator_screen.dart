// SPDX-License-Identifier: AGPL-3.0-only
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:liso_contracts/liso_contracts.dart';
import 'package:liso_sdk/liso_sdk.dart';
import 'package:material_ui/material_ui.dart';
import 'package:material_symbols_icons/symbols.dart';

import '../settings/settings_tiles.dart';
import '../shell/adaptive_shell.dart';
import '../../l10n/l10n.dart';
import '../../state/providers.dart';
import '../../ui/segmented.dart';
import '../../ui/adaptive_sheet.dart';
import '../../ui/snack.dart';
import '../../ui/widgets.dart';
import '../../ui/humane_time.dart';
import '../../ui/insets.dart';

/// Generator with history (PLAN §9.1).
class GeneratorScreen extends ConsumerWidget {
  const GeneratorScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.watch(vaultRevisionProvider);
    final liso = ref.watch(lisoOrNullProvider);
    final history = liso != null && liso.isUnlocked
        ? liso.generator.history()
        : const <GeneratorHistoryEntry>[];
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Scaffold(
      appBar: SettingsAppBar(
        title: t('password_generator'),
        actions: [if (!isPhoneLayout(context)) const ShellActions()],
      ),
      body: PageBody(
        child: ListView(
          padding: EdgeInsets.only(bottom: bottomInset(context, extra: 40)),
          children: [
            const SettingsBlock(top: 12, child: GeneratorPanel()),
            Padding(
              padding: const EdgeInsets.only(right: 12),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Expanded(child: SettingsSectionHeader(t('history'))),
                  if (history.isNotEmpty)
                    TextButton(
                      onPressed: () => liso!.generator.clearHistory(),
                      child: Text(t('clear')),
                    ),
                ],
              ),
            ),
            if (history.isEmpty)
              SettingsNote(t('no_history'))
            else
              SettingsSection(
                topPadding: 0,
                children: [
                  for (final h in history)
                    // A SettingsRow with a monospace title (SettingsRow fixes its title style).
                    ListTile(
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 20,
                        vertical: 6,
                      ),
                      horizontalTitleGap: 14,
                      minVerticalPadding: 8,
                      leading: SettingsIconBadge(
                        icon: Symbols.password_rounded,
                        color: SettingsAccent.slate(context),
                      ),
                      title: Text(
                        h.value,
                        style: theme.textTheme.titleMedium?.copyWith(
                          fontFamily: 'monospace',
                          fontSize: 15,
                          fontWeight: FontWeight.w600,
                          color: scheme.onSurface,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      subtitle: Padding(
                        padding: const EdgeInsets.only(top: 2),
                        child: Text(
                          [
                            humaneDateTime(h.createdAt),
                            h.usedFor ?? '',
                          ].where((s) => s.isNotEmpty).join(' · '),
                          style: theme.textTheme.bodySmall?.copyWith(
                            fontSize: 13.5,
                            color: scheme.onSurfaceVariant,
                            height: 1.3,
                          ),
                        ),
                      ),
                      trailing: CopyButton(value: h.value),
                    ),
                ],
              ),
          ],
        ),
      ),
    );
  }
}

/// Picks a generated value for a field; recorded in the history with [usedFor].
Future<String?> showGeneratorSheet(BuildContext context, {String? usedFor}) =>
    showAdaptiveSheet<String>(
      context,
      title: t('password_generator'),
      builder: (_) => SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: GeneratorPanel(usedFor: usedFor, pickMode: true),
      ),
    );

class GeneratorPanel extends ConsumerStatefulWidget {
  const GeneratorPanel({super.key, this.usedFor, this.pickMode = false});
  final String? usedFor;
  final bool pickMode;

  @override
  ConsumerState<GeneratorPanel> createState() => _GeneratorPanelState();
}

class _GeneratorPanelState extends ConsumerState<GeneratorPanel> {
  GeneratorOptions _o = const GeneratorOptions();
  GeneratedSecret? _secret;

  @override
  void initState() {
    super.initState();
    _regen();
  }

  void _regen() {
    final liso = ref.read(lisoProvider).requireValue;
    try {
      setState(() => _secret = liso.generator.generate(_o));
    } on LisoSdkException catch (e) {
      showError(context, e);
    }
  }

  void _set(GeneratorOptions o) {
    _o = o;
    _regen();
  }

  Future<void> _use() async {
    final s = _secret;
    if (s == null) return;
    await ref
        .read(lisoProvider)
        .requireValue
        .generator
        .addToHistory(s, usedFor: widget.usedFor);
    if (!mounted) return;
    if (widget.pickMode) {
      Navigator.pop(context, s.value);
    } else {
      await copyValue(context, ref, s.value);
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = _secret;
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: theme.colorScheme.surfaceContainerHighest.withValues(
              alpha: 0.5,
            ),
            borderRadius: BorderRadius.circular(16),
            border: Border.all(
              color: theme.colorScheme.outlineVariant.withValues(alpha: 0.5),
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SelectableText(
                s?.value ?? '',
                key: const Key('generator.value'),
                style: theme.textTheme.titleLarge?.copyWith(
                  fontFamily: 'monospace',
                ),
              ),
              const SizedBox(height: 8),
              if (s != null)
                Text(
                  t(
                    'entropy_bits',
                    args: {'bits': s.entropyBits.toStringAsFixed(0)},
                  ),
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        Segmented<GeneratorMode>(
          segments: {
            GeneratorMode.password: t('password'),
            GeneratorMode.passphrase: t('passphrase'),
            GeneratorMode.pin: t('pin'),
          },
          value: _o.mode,
          onChanged: (m) => _set(
            _o.copyWith(
              mode: m,
              length: m == GeneratorMode.pin
                  ? 6
                  : (_o.mode == GeneratorMode.pin ? 20 : null),
            ),
          ),
        ),
        const SizedBox(height: 12),
        if (_o.mode == GeneratorMode.passphrase) ...[
          Text(t('words_count', args: {'n': '${_o.words}'})),
          Slider(
            value: _o.words.toDouble(),
            min: 3,
            max: 12,
            divisions: 9,
            onChanged: (v) => _set(_o.copyWith(words: v.round())),
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(t('capitalize')),
            value: _o.capitalize,
            onChanged: (v) => _set(_o.copyWith(capitalize: v)),
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(t('include_number')),
            value: _o.includeNumber,
            onChanged: (v) => _set(_o.copyWith(includeNumber: v)),
          ),
        ] else ...[
          Text(t('length_n', args: {'n': '${_o.length}'})),
          Slider(
            value: _o.length.toDouble(),
            min: _o.mode == GeneratorMode.pin ? 4 : 8,
            max: _o.mode == GeneratorMode.pin ? 12 : 64,
            onChanged: (v) => _set(_o.copyWith(length: v.round())),
          ),
          if (_o.mode == GeneratorMode.password) ...[
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(t('uppercase')),
              value: _o.upper,
              onChanged: (v) => _set(_o.copyWith(upper: v)),
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(t('numbers')),
              value: _o.digits,
              onChanged: (v) => _set(_o.copyWith(digits: v)),
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(t('symbols')),
              value: _o.symbols,
              onChanged: (v) => _set(_o.copyWith(symbols: v)),
            ),
          ],
        ],
        const SizedBox(height: 12),
        Row(
          children: [
            Expanded(
              child: OutlinedButton.icon(
                key: const Key('generator.regenerate'),
                onPressed: _regen,
                icon: const Icon(Symbols.refresh_rounded),
                label: Text(t('generate')),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: FilledButton.icon(
                key: const Key('generator.use'),
                onPressed: _use,
                icon: Icon(
                  widget.pickMode
                      ? Symbols.check_rounded
                      : Symbols.content_copy_rounded,
                ),
                label: Text(widget.pickMode ? t('use') : t('copy')),
              ),
            ),
          ],
        ),
      ],
    );
  }
}
