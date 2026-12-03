// SPDX-License-Identifier: AGPL-3.0-only
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../state/providers.dart';
import '../../state/vault_repository.dart';

/// The vault list's filter (search, vault, folder, tag, favorites).
final vaultFilterProvider = NotifierProvider<VaultFilterNotifier, ItemFilter>(
  VaultFilterNotifier.new,
);

class VaultFilterNotifier extends Notifier<ItemFilter> {
  @override
  ItemFilter build() {
    ref.watch(lisoStateProvider);
    return const ItemFilter();
  }

  void set(ItemFilter f) => state = f;
}

/// Selected item in the tablet/desktop split view: (vaultId, itemId).
final selectedItemProvider =
    NotifierProvider<SelectedItemNotifier, (String, String)?>(
      SelectedItemNotifier.new,
    );

class SelectedItemNotifier extends Notifier<(String, String)?> {
  @override
  (String, String)? build() {
    ref.watch(lisoStateProvider);
    return null;
  }

  void select((String, String)? id) => state = id;
}

/// Protected items revealed after a fresh re-authentication. An item stays revealed only while
/// the screen that asked is open ([ForgetRevealOnClose]); everything is forgotten on lock.
final revealedProtectedProvider =
    NotifierProvider<RevealedProtected, Set<String>>(RevealedProtected.new);

class RevealedProtected extends Notifier<Set<String>> {
  @override
  Set<String> build() {
    ref.watch(lisoStateProvider);
    return const {};
  }

  void reveal(String itemId) => state = {...state, itemId};

  void forget(String itemId) {
    if (state.contains(itemId)) state = {...state}..remove(itemId);
  }
}

/// Forgets a revealed protected item when this subtree closes, so the next visit asks again.
class ForgetRevealOnClose extends ConsumerStatefulWidget {
  const ForgetRevealOnClose({
    super.key,
    required this.itemId,
    required this.child,
    this.onlyIf,
  });
  final String itemId;
  final Widget child;

  /// When set, forget only if this returns true at close (the editor forgets only what it
  /// revealed itself, not what the item screen under it revealed).
  final bool Function()? onlyIf;

  @override
  ConsumerState<ForgetRevealOnClose> createState() =>
      _ForgetRevealOnCloseState();
}

class _ForgetRevealOnCloseState extends ConsumerState<ForgetRevealOnClose> {
  // The container, not the notifier: the notifier is rebuilt on lock and an old one is unusable.
  late final ProviderContainer _container = ProviderScope.containerOf(
    context,
    listen: false,
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _container; // resolve now: context is unusable in dispose
  }

  @override
  void dispose() {
    final id = widget.itemId;
    if (widget.onlyIf?.call() ?? true) {
      // Not during the tree teardown itself: providers cannot change while widgets unmount.
      Future.microtask(() {
        try {
          _container.read(revealedProtectedProvider.notifier).forget(id);
        } on StateError {
          // the app closed meanwhile
        }
      });
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
