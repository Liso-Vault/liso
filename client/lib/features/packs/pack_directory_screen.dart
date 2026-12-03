// SPDX-License-Identifier: AGPL-3.0-only
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:liso_packs/liso_packs.dart';
import 'package:material_ui/material_ui.dart';
import 'package:material_symbols_icons/symbols.dart';

import '../../core/file_io.dart';
import '../../core/packs_loader.dart';
import '../../l10n/l10n.dart';
import '../../state/providers.dart';
import '../../ui/adaptive_sheet.dart';
import '../../ui/snack.dart';
import '../../ui/widgets.dart';

/// Loaded content packs ("everything you add is a pack"): turn optional first-party packs on or
/// off and check a pack bundle with the same rules as `pack-check`.
class PackDirectoryScreen extends ConsumerStatefulWidget {
  const PackDirectoryScreen({super.key});

  @override
  ConsumerState<PackDirectoryScreen> createState() =>
      _PackDirectoryScreenState();
}

class _PackDirectoryScreenState extends ConsumerState<PackDirectoryScreen> {
  late Set<String> _disabled = ref.read(prefsProvider).disabledPacks;

  void _toggle(String id, bool on) {
    setState(
      () => _disabled = on ? ({..._disabled}..remove(id)) : {..._disabled, id},
    );
    ref.read(prefsProvider).disabledPacks = _disabled;
    showSnack(context, t('pack_change_next_launch'));
  }

  Future<void> _check() async {
    final f = await pickFileBytes(extensions: const ['json']);
    if (f == null || !mounted) return;
    PackCheckResult r;
    try {
      r = PackValidator.check(decodePackBundle(utf8.decode(f.bytes)));
    } on Object {
      showSnack(context, t('incorrect_file_format'), kind: SnackKind.error);
      return;
    }
    if (!mounted) return;
    await showAdaptiveSheet<void>(
      context,
      title: r.ok ? t('pack_check_passed') : t('pack_check_failed'),
      builder: (_) => ListView(
        shrinkWrap: true,
        children: [
          ListTile(
            title: Text(r.packTitle ?? r.packId ?? '-'),
            subtitle: Text(r.packId ?? ''),
          ),
          for (final i in [...r.errors, ...r.warnings])
            ListTile(
              leading: Icon(
                r.errors.contains(i)
                    ? Symbols.error_rounded
                    : Symbols.warning_rounded,
              ),
              title: Text(i.code),
              subtitle: Text(
                [i.message, if (i.file != null) i.file!].join('\n'),
              ),
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final packs = ref.watch(packsProvider).packs;
    final loaded = {for (final p in packs) p.id};
    return Scaffold(
      appBar: AppBar(title: Text(t('pack_directory'))),
      floatingActionButton: GradientFab(
        onPressed: _check,
        icon: const Icon(Symbols.fact_check_rounded),
        label: Text(t('check_pack')),
      ),
      body: PageBody(
        child: FutureBuilder<List<String>>(
          future: bundledPackNames(),
          builder: (context, snap) {
            final names = snap.data ?? const <String>[];
            return ListView(
              padding: const EdgeInsets.only(bottom: 88),
              children: [
                Padding(
                  padding: const EdgeInsets.all(16),
                  child: Text(t('pack_directory_desc')),
                ),
                for (final p in packs)
                  ListTile(
                    leading: const Icon(Symbols.extension_rounded),
                    title: Text(p.title),
                    subtitle: Text(
                      '${p.summary}\n${p.id} · ${p.version} · ${t('trust_${p.trust.name}')}',
                    ),
                    isThreeLine: true,
                    trailing: corePackIds.contains(p.id)
                        ? Tooltip(
                            message: t('core_pack'),
                            child: const Icon(Symbols.lock_rounded),
                          )
                        : Switch(
                            value: !_disabled.contains(p.id),
                            onChanged: (v) => _toggle(p.id, v),
                          ),
                  ),
                for (final n in names)
                  if (!loaded.contains('dev.liso.$n'))
                    ListTile(
                      leading: const Icon(Symbols.extension_off_rounded),
                      title: Text(n),
                      subtitle: Text(t('pack_disabled')),
                      trailing: Switch(
                        value: !_disabled.contains('dev.liso.$n'),
                        onChanged: (v) => _toggle('dev.liso.$n', v),
                      ),
                    ),
              ],
            );
          },
        ),
      ),
    );
  }
}
