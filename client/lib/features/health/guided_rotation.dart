// SPDX-License-Identifier: AGPL-3.0-only
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:liso_contracts/liso_contracts.dart';
import 'package:liso_sdk/liso_sdk.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../l10n/l10n.dart';
import '../../state/providers.dart';
import '../../state/vault_repository.dart';
import '../cloud/cloud_plan.dart';
import '../vault/item_extras.dart';
import '../vault/smart_cleanup.dart' show itemWebUrls, itemUsername;

typedef RotationTarget = (String vaultId, String itemId, String? fieldId);

bool canRotate(VaultRepository repo, RotationTarget target) {
  final (vault, id, fieldId) = target;
  final item = repo.find(vault, id)?.item;
  return item != null &&
      item.trashedAt == null &&
      !item.protected &&
      repo.canWrite(vault) &&
      rotationField(item, fieldId) != null;
}

ItemFieldPassword? rotationField(ItemRecord item, String? id) => item.fields
    .whereType<ItemFieldPassword>()
    .where((field) => (id == null || id == field.id) && field.value.isNotEmpty)
    .firstOrNull;

Future<void> showGuidedRotation(
  BuildContext context,
  List<RotationTarget> targets,
) => Navigator.of(
  context,
  rootNavigator: true,
).push<void>(MaterialPageRoute(builder: (_) => _RotationScreen(targets)));

class _RotationScreen extends ConsumerStatefulWidget {
  const _RotationScreen(this.targets);
  final List<RotationTarget> targets;

  @override
  ConsumerState<_RotationScreen> createState() => _RotationScreenState();
}

class _RotationScreenState extends ConsumerState<_RotationScreen> {
  int _step = 0;
  int _index = 0;
  int _length = 24;
  bool _symbols = true;
  bool _copied = false;
  bool _busy = false;
  bool _confirming = false;
  String? _pending;
  String? _error;
  ItemRecord? _original;

  void _advance() => setState(() {
    _step = 0;
    _index++;
    _pending = null;
    _original = null;
    _copied = false;
    _error = null;
  });

  Future<void> _save() async {
    final repo = ref.read(vaultRepositoryProvider);
    final original = _original;
    final pending = _pending;
    if (_busy ||
        !_copied ||
        original == null ||
        pending == null ||
        repo == null ||
        !ref.read(premiumProvider)) {
      return;
    }
    final target = widget.targets[_index];
    final field = rotationField(original, target.$3);
    if (field == null || !canRotate(repo, target)) return;
    setState(() => _busy = true);
    try {
      await repo.liso.items.save(
        target.$1,
        patchItem(original, {
          'fields': [
            for (final f in original.fields)
              (f.id == field.id ? withFieldValue(f, pending) : f).toJson(),
          ],
        }),
        expected: original,
      );
      if (mounted) _advance();
    } on Object {
      if (mounted) setState(() => _error = 'vault_review_conflict');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _exit() async {
    if (_busy || _confirming) return;
    if (!_copied) {
      Navigator.of(context).pop();
      return;
    }
    _confirming = true;
    final choice = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(t('rotation_confirm')),
        actions: [
          for (final key in ['cancel', 'discard', 'save'])
            TextButton(
              onPressed: () => Navigator.pop(context, key),
              child: Text(t(key)),
            ),
        ],
      ),
    );
    if (!mounted) return;
    _confirming = false;
    if (choice == 'save') await _save();
    if (mounted && (choice == 'discard' || (choice == 'save' && !_copied))) {
      Navigator.of(context).pop();
    }
  }

  @override
  Widget build(BuildContext context) {
    final route = ModalRoute.of(context);
    ref.listen(lisoStateProvider, (_, next) {
      if (next != LisoState.unlocked && route != null && route.isActive) {
        route.navigator?.removeRoute(route);
      }
    });
    if (ref.watch(lisoStateProvider) != LisoState.unlocked) {
      return const Scaffold();
    }
    ref.watch(vaultRevisionProvider);
    final repo = ref.watch(vaultRepositoryProvider);
    final entitled = ref.watch(premiumProvider);
    final target = _index < widget.targets.length
        ? widget.targets[_index]
        : null;
    final current = repo == null || target == null
        ? null
        : repo.find(target.$1, target.$2)?.item;
    final available =
        entitled &&
        target != null &&
        repo != null &&
        canRotate(repo, target) &&
        (_original == null || identical(_original, current));
    final item = available ? current : null;
    final field = item == null ? null : rotationField(item, target!.$3);
    final changeUrl = item == null
        ? null
        : bestPasswordChangeUrl(item, ref.watch(packsProvider)) ??
              itemWebUrls(item).where((u) => u.scheme == 'https').firstOrNull;
    return PopScope(
      canPop: !_copied && !_busy,
      onPopInvokedWithResult: (popped, _) {
        if (!popped) _exit();
      },
      child: Scaffold(
        appBar: AppBar(title: Text(t('guided_rotation'))),
        body: SafeArea(
          child: ListView(
            padding: const EdgeInsets.all(24),
            children: [
              if (target != null)
                Text('${_index + 1} / ${widget.targets.length}'),
              if (item != null && field != null) ...[
                Text(item.title, style: Theme.of(context).textTheme.titleLarge),
                if (_step == 0) ...[
                  if (itemUsername(item).isNotEmpty) Text(itemUsername(item)),
                  OutlinedButton(
                    onPressed: () =>
                        ref.read(clipboardProvider).copy(field.value),
                    child: Text(t('copy_password')),
                  ),
                  if (changeUrl != null &&
                      changeUrl.scheme == 'https' &&
                      changeUrl.userInfo.isEmpty)
                    OutlinedButton(
                      onPressed: () => launchUrl(
                        changeUrl,
                        mode: LaunchMode.externalApplication,
                      ),
                      child: Text(t('change_password_site')),
                    ),
                  FilledButton(
                    onPressed: () => setState(() {
                      _original = item;
                      _step = 1;
                    }),
                    child: Text(t('continue')),
                  ),
                ] else ...[
                  Text(t('rotation_site_first')),
                  if (!_copied) ...[
                    Text(t('length_n', args: {'n': '$_length'})),
                    Slider(
                      value: _length.toDouble(),
                      min: 12,
                      max: 64,
                      divisions: 52,
                      onChanged: (v) => setState(() {
                        _length = v.round();
                        _pending = null;
                      }),
                    ),
                    SwitchListTile(
                      title: Text(t('symbols')),
                      value: _symbols,
                      onChanged: (v) => setState(() {
                        _symbols = v;
                        _pending = null;
                      }),
                    ),
                    OutlinedButton(
                      onPressed: () => setState(
                        () => _pending = SecretGenerator.generate(
                          GeneratorOptions(length: _length, symbols: _symbols),
                        ).value,
                      ),
                      child: Text(t('password_generator')),
                    ),
                  ],
                  if (_pending case final pending?) ...[
                    OutlinedButton(
                      onPressed: _busy
                          ? null
                          : () async {
                              setState(() => _copied = true);
                              await ref.read(clipboardProvider).copy(pending);
                            },
                      child: Text(t('rotation_copy_new')),
                    ),
                    FilledButton(
                      onPressed: _copied && !_busy ? _save : null,
                      child: Text(t('rotation_save')),
                    ),
                  ],
                ],
                if (!_copied)
                  TextButton(
                    onPressed: _advance,
                    child: Text(t('rotation_skip')),
                  ),
              ] else ...[
                Text(
                  t(target == null ? 'rotation_done' : 'vault_review_conflict'),
                ),
                if (target != null && !_copied)
                  TextButton(
                    onPressed: _advance,
                    child: Text(t('rotation_skip')),
                  ),
              ],
              if (_error case final error?) Text(t(error)),
            ],
          ),
        ),
      ),
    );
  }
}
