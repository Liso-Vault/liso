// SPDX-License-Identifier: AGPL-3.0-only
import 'package:liso_contracts/liso_contracts.dart';
import 'package:liso_sdk/liso_sdk.dart';

import '../../state/vault_repository.dart';
import '../support/secret_guard.dart';
import '../vault/smart_cleanup.dart';

final _token = RegExp(r'[A-Za-z0-9_/+=@.\-]{18,}');
final _email = RegExp(r'[^\s<>]+@[^\s<>]+\.[^\s<>]+');
final _controls = RegExp(r'[\x00-\x1f\x7f\u202a-\u202e\u2066-\u2069]');

bool unsafeText(String text, Set<String> secrets, {bool allowEmail = false}) =>
    containsSecret(text, known: secrets) ||
    _controls.hasMatch(text) ||
    (!allowEmail && _email.hasMatch(text)) ||
    _token.allMatches(text).any((m) {
      final token = m[0]!;
      return !token.contains('.') && token.codeUnits.toSet().length >= 10;
    });

/// The item references are synthetic and valid only for this request. The raw
/// records stay with the local planner and are never passed to a model adapter.
class OrganizerSelection {
  OrganizerSelection._(this.records, this.metadata, this.secrets);
  final Map<int, VaultItem> records;
  final List<Map<String, Object?>> metadata;
  final Set<String> secrets;

  factory OrganizerSelection.capture(
    VaultRepository repo, {
    required String vaultId,
    required bool includeUsernames,
    required HealthReport? health,
    required int page,
  }) {
    final secrets = knownVaultSecrets(repo.liso).toSet();
    String scrub(String value, {bool allowEmail = false}) =>
        unsafeText(value, secrets, allowEmail: allowEmail)
        ? '[REDACTED]'
        : String.fromCharCodes(value.runes.take(120));
    final folders = {for (final f in repo.folders(vaultId)) f.id: f.nameValue};
    final flags = <String, Set<String>>{};
    for (final issue in health?.issues ?? const <HealthIssue>[]) {
      if (issue.vaultId == vaultId) {
        flags.putIfAbsent(issue.itemId, () => {}).add(issue.kind.name);
      }
    }
    final entries = repo
        .items(ItemFilter(vaultId: vaultId))
        .where((v) => !v.item.protected)
        .skip(page * 50)
        .take(50);
    final records = {for (final (i, entry) in entries.indexed) i + 1: entry};
    final metadata = [
      for (final MapEntry(key: ref, value: VaultItem(:item)) in records.entries)
        <String, Object?>{
          'ref': ref,
          'title': scrub(item.title),
          'template': scrub(item.template.templateId),
          if (folders[item.folderId] case final folder?)
            'folder': scrub(folder),
          'tags': item.tags.take(20).map(scrub).toList(),
          'domains': itemDomains(item)
              .take(8)
              .where((d) => !containsSecret(d, known: secrets))
              .toList(),
          'hasTotp': item.fields.any(
            (f) => f is ItemFieldTotp && f.value != null,
          ),
          'hasPasskey': item.fields.any(
            (f) => f is ItemFieldPasskey && f.value != null,
          ),
          'healthFlags': flags[item.id]?.toList() ?? const [],
          'createdAt': item.createdAt,
          'updatedAt': item.updatedAt,
          if (includeUsernames && itemUsername(item).isNotEmpty)
            'username': scrub(itemUsername(item), allowEmail: true),
        },
    ];
    return OrganizerSelection._(records, metadata, secrets);
  }
}
