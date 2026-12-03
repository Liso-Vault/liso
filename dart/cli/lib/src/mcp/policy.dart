// SPDX-License-Identifier: Apache-2.0
import '../config.dart';
import 'approval.dart';

/// What kind of decision a tool call needs (PLAN §9.3 approval modes).
enum ApprovalCategory {
  /// Reading secret values of items or file contents (also `run_with_secrets`).
  read,

  /// Changing existing items, folders or files.
  write,

  /// Creating items, folders or files.
  create,

  /// Trash, permanent delete, folder delete, member removal.
  destructive,

  /// Inviting members and changing roles.
  share,

  /// The password health report (strength and reuse of secrets, no values).
  report,

  /// Sending data derived from a secret outside (Have I Been Pwned range query).
  external,
}

/// Decides, per profile [ApprovalMode], whether a call must ask the user, and remembers
/// first-use grants for one server session (memory only).
class ApprovalPolicy {
  ApprovalPolicy(this.mode);

  final ApprovalMode mode;
  final Set<String> _granted = {};

  static String _key(ApprovalCategory c, String id) => '${c.name}|$id';

  /// Whether a call of [category] touching [itemIds] must be approved.
  bool needsPrompt(
    ApprovalCategory category, {
    Iterable<String> itemIds = const [],
  }) {
    switch (mode) {
      case ApprovalMode.none:
        return false;
      case ApprovalMode.each:
        return true;
      case ApprovalMode.writes:
        return category != ApprovalCategory.read &&
            category != ApprovalCategory.report;
      case ApprovalMode.firstUse:
        switch (category) {
          case ApprovalCategory.read:
          case ApprovalCategory.write:
            final ids = itemIds.toList();
            return ids.isEmpty ||
                !ids.every((id) => _granted.contains(_key(category, id)));
          case ApprovalCategory.report:
            return !_granted.contains(_key(category, '*'));
          case ApprovalCategory.create:
          case ApprovalCategory.destructive:
          case ApprovalCategory.share:
          case ApprovalCategory.external:
            return true;
        }
    }
  }

  /// Records an approval so later first-use calls on the same items skip the prompt.
  void approved(
    ApprovalCategory category, {
    Iterable<String> itemIds = const [],
  }) {
    if (mode != ApprovalMode.firstUse) return;
    if (category == ApprovalCategory.report) {
      _granted.add(_key(category, '*'));
      return;
    }
    if (category != ApprovalCategory.read &&
        category != ApprovalCategory.write) {
      return;
    }
    for (final id in itemIds) {
      _granted.add(_key(category, id));
    }
  }

  /// Whether reads of secret values need no prompt at all (search over non-secret field values
  /// and full `get_item` output are allowed then).
  bool get readsFree =>
      mode == ApprovalMode.none || mode == ApprovalMode.writes;

  /// The dialog action for [category].
  static ApprovalAction actionFor(ApprovalCategory category) =>
      switch (category) {
        ApprovalCategory.read || ApprovalCategory.report => ApprovalAction.read,
        ApprovalCategory.write => ApprovalAction.write,
        ApprovalCategory.create => ApprovalAction.create,
        ApprovalCategory.destructive => ApprovalAction.delete,
        ApprovalCategory.share => ApprovalAction.share,
        ApprovalCategory.external => ApprovalAction.external,
      };
}
