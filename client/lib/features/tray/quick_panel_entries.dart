// SPDX-License-Identifier: AGPL-3.0-only
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:liso_contracts/liso_contracts.dart';
import 'package:liso_sdk/liso_sdk.dart';

import '../../l10n/l10n.dart';
import '../../state/vault_repository.dart';
import '../cloud/cloud_plan.dart' show premiumProvider;
import 'quick_panel_controller.dart';

/// Tabs of the quick panel.
enum QuickTab { favorites, recent, all, otp }

/// What a quick panel row can copy.
enum QuickCopy { username, password, code }

/// One row of the quick panel: an item, or on the 2FA tab one OTP field of an item.
class QuickEntry {
  QuickEntry(
    this.vi, {
    this.otp,
    this.otpRow = false,
    this.codesAllowed = true,
  });

  /// False on Liso Cloud Free: 2FA codes are Premium ([quickCodesAllowedProvider]).
  final bool codesAllowed;

  final VaultItem vi;

  /// The OTP field the row's code comes from (the 2FA entry, or the item's first one).
  final OtpEntry? otp;

  /// A 2FA-tab row: Enter copies the code.
  final bool otpRow;

  ItemRecord get item => vi.item;
  String get itemKey => '${vi.vaultId}/${item.id}';
  String get key => otpRow ? '$itemKey/${otp!.fieldId}' : itemKey;
  bool get protected => item.protected;
  String get title => item.title.isEmpty ? t('untitled') : item.title;

  /// The account name (never a secret field).
  String? get username {
    for (final id in const ['username', 'email', 'account']) {
      for (final f in item.fields) {
        if (f.id != id || f.sensitive) continue;
        final v = fieldValue(f);
        if (v is String && v.isNotEmpty) return v;
      }
    }
    final label = otp?.totp?.label;
    if (label != null && label.isNotEmpty) return label;
    return null;
  }

  /// The login password: the `password` field, else the first password-type field.
  String? get password {
    String? first;
    for (final f in item.fields) {
      if (f is! ItemFieldPassword) continue;
      final v = f.value;
      if (v.isEmpty) continue;
      if (f.id == 'password') return v;
      first ??= v;
    }
    return first;
  }

  bool get hasCode => otp != null;

  /// Has a code the plan does not show (Free): a lock and "Upgrade" instead.
  bool get codeLocked => hasCode && !codesAllowed;

  /// Enter: the code on the 2FA tab, else the password, else the code, else the username.
  QuickCopy? get primary {
    if (otpRow && hasCode) return QuickCopy.code;
    if (password != null) return QuickCopy.password;
    if (hasCode && codesAllowed) return QuickCopy.code;
    if (username != null) return QuickCopy.username;
    return null;
  }

  bool can(QuickCopy c) => switch (c) {
    QuickCopy.username => username != null,
    QuickCopy.password => password != null,
    QuickCopy.code => hasCode && codesAllowed,
  };
}

OtpEntry? _firstOtp(VaultItem vi) {
  for (final f in vi.item.fields) {
    if (f case ItemFieldTotp(:final value?)) {
      return OtpEntry(
        vaultId: vi.vaultId,
        item: vi.item,
        fieldId: f.id,
        totp: value,
      );
    }
    if (f case ItemFieldHotp(:final value?)) {
      return OtpEntry(
        vaultId: vi.vaultId,
        item: vi.item,
        fieldId: f.id,
        hotp: value,
      );
    }
  }
  return null;
}

int _byTitle(QuickEntry a, QuickEntry b) =>
    a.title.toLowerCase().compareTo(b.title.toLowerCase());

/// Rows for [tab] and [query]. A search looks through every item (on the 2FA tab, every
/// code), not only the tab's rows.
List<QuickEntry> quickEntries(Ref ref, QuickTab tab, String query) {
  final q = query.trim().toLowerCase();
  final codes = ref.watch(quickCodesAllowedProvider);
  if (tab == QuickTab.otp) {
    final out = [
      for (final e in ref.watch(otpEntriesProvider))
        QuickEntry(
          VaultItem(e.vaultId, e.item),
          otp: e,
          otpRow: true,
          codesAllowed: codes,
        ),
    ];
    if (q.isEmpty) return out;
    return out
        .where(
          (e) =>
              e.title.toLowerCase().contains(q) ||
              (!e.protected &&
                  (e.username?.toLowerCase().contains(q) ?? false)),
        )
        .toList();
  }
  QuickEntry entry(VaultItem vi) =>
      QuickEntry(vi, otp: _firstOtp(vi), codesAllowed: codes);
  if (q.isNotEmpty) {
    return [
      for (final vi in ref.watch(itemsProvider(ItemFilter(query: query))))
        entry(vi),
    ]..sort(_byTitle);
  }
  switch (tab) {
    case QuickTab.favorites:
      return [
        for (final vi in ref.watch(
          itemsProvider(const ItemFilter(favorites: true)),
        ))
          entry(vi),
      ]..sort(_byTitle);
    case QuickTab.all:
      return [
        for (final vi in ref.watch(itemsProvider(const ItemFilter())))
          entry(vi),
      ]..sort(_byTitle);
    case QuickTab.recent:
      final all = ref.watch(itemsProvider(const ItemFilter()));
      final byKey = {for (final vi in all) '${vi.vaultId}/${vi.item.id}': vi};
      final out = <QuickEntry>[];
      final seen = <String>{};
      // Copied from the panel in this session first, then the most recently changed.
      for (final k in ref.watch(quickRecentProvider)) {
        final vi = byKey[k];
        if (vi != null && seen.add(k)) out.add(entry(vi));
      }
      final changed = [...all]
        ..sort((a, b) => b.item.updatedAt.compareTo(a.item.updatedAt));
      for (final vi in changed) {
        if (out.length >= 25) break;
        if (seen.add('${vi.vaultId}/${vi.item.id}')) out.add(entry(vi));
      }
      return out;
    case QuickTab.otp:
      return const [];
  }
}

/// Whether this account may generate and show 2FA codes. Owner decision: on Liso Cloud Free,
/// codes are Premium (copying usernames and passwords stays free). Follows [premiumProvider]:
/// always true off Liso Cloud, and true when the plan is unknown offline (fails open).
final quickCodesAllowedProvider = Provider<bool>(
  (ref) => ref.watch(premiumProvider),
);

/// Where the paywall opens for 2FA codes (main window, wide layout).
const String quickCodesPaywallLocation = '/account/paywall?reason=totp';

/// Rows for the panel; rebuilds with the vault.
final quickEntriesProvider =
    Provider.family<List<QuickEntry>, (QuickTab, String)>(
      (ref, args) => quickEntries(ref, args.$1, args.$2),
    );
