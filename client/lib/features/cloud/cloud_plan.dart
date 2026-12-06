// SPDX-License-Identifier: AGPL-3.0-only
// The Liso Cloud plan as the server reports it (Free, trial, Premium, Lifetime: limits and
// usage), the Premium gate (`premiumProvider`) and the reasons the app sends someone to the
// paywall. Small and eagerly loaded: the vault list (trial banner), 2FA, Health and error
// toasts (quota errors) use it; the paywall itself is a deferred library.
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:liso_sdk/liso_sdk.dart';
import 'package:material_ui/material_ui.dart';

import '../../state/providers.dart';
import '../../state/vault_repository.dart';
import '../../ui/adaptive_sheet.dart';
import 'billing.dart';

/// Liso's own Terms of Use (web app, Windows, Linux, Android, extension).
final Uri lisoTermsUrl = Uri.parse('https://lisovault.com/terms');

/// Apple's Licensed Application End User License Agreement, used as the app's terms on the
/// App Store (no custom EULA is set in App Store Connect).
final Uri appleStandardEulaUrl = Uri.parse(
  'https://www.apple.com/legal/internet-services/itunes/dev/stdeula/',
);

/// The Terms of Use link: Apple's standard EULA on iOS and macOS, Liso's terms elsewhere.
Uri get termsUrl =>
    !kIsWeb &&
        (defaultTargetPlatform == TargetPlatform.iOS ||
            defaultTargetPlatform == TargetPlatform.macOS)
    ? appleStandardEulaUrl
    : lisoTermsUrl;
final Uri privacyUrl = Uri.parse('https://lisovault.com/privacy');

/// Why the paywall was opened; shown as a short line above the plans.
enum PaywallReason {
  /// Storage limit reached.
  storage,

  /// A single file is over the plan's upload size.
  fileSize,

  /// Vault limit reached.
  vaults,

  /// Free has no file storage: files are a Premium feature.
  files,

  /// More vault members than the plan allows (Free: one other person per vault).
  sharing,

  /// Free stores 2FA secrets but shows codes only on Premium.
  totp,

  /// Password Health and the exposed-password check are Premium.
  health,

  /// Naming emergency access contacts is Premium.
  emergency,

  /// No plan or trial: the account can't add data.
  needsPlan,

  /// Opened from the trial-ending banner.
  trialEnding,

  /// Opened from the one-time "trial ended" sheet.
  trialEnded,

  /// Opened from an always-visible upgrade entry (sidebar), not a locked feature.
  upgradeButton;

  static PaywallReason? parse(String? s) =>
      values.where((r) => r.name == s).firstOrNull;
}

/// The one-line explanation shown with a paywall reason (toast and paywall pill).
String paywallReasonKey(PaywallReason reason) => switch (reason) {
  PaywallReason.storage => 'paywall_reason_storage',
  PaywallReason.fileSize => 'paywall_reason_file_size',
  PaywallReason.vaults => 'paywall_reason_vaults',
  PaywallReason.files => 'paywall_reason_files',
  PaywallReason.sharing => 'paywall_reason_sharing',
  PaywallReason.totp => 'paywall_reason_totp',
  PaywallReason.health => 'paywall_reason_health',
  PaywallReason.emergency => 'paywall_reason_emergency',
  PaywallReason.needsPlan ||
  PaywallReason.trialEnding ||
  PaywallReason.trialEnded ||
  PaywallReason.upgradeButton => 'paywall_reason_needs_plan',
};

/// Reasons that explain themselves elsewhere, so the paywall shows no reason pill.
bool paywallReasonSilent(PaywallReason reason) => switch (reason) {
  PaywallReason.trialEnding ||
  PaywallReason.trialEnded ||
  PaywallReason.upgradeButton => true,
  _ => false,
};

/// The server's `error.details.reason` on a `quota_exceeded` error, if any.
String? quotaReasonOf(Object error) {
  if (error is! LisoApiException || error.wireCode != 'quota_exceeded') {
    return null;
  }
  final d = error.details;
  return d is Map && d['reason'] is String ? d['reason'] as String : null;
}

/// The paywall reason for a Liso Cloud `quota_exceeded` error, or null when the error is not
/// the caller's plan limit: the daily abuse limit resets on its own, and a limit on someone
/// else's vault is theirs to lift, so neither leads to the paywall.
PaywallReason? paywallReasonFor(Object error) {
  if (error is! LisoApiException || error.wireCode != 'quota_exceeded') {
    return null;
  }
  switch (quotaReasonOf(error)) {
    case 'storage_limit':
      return PaywallReason.storage;
    case 'file_too_large':
      return PaywallReason.fileSize;
    case 'needs_plan_files':
      return PaywallReason.files;
    case 'vault_limit':
      return PaywallReason.vaults;
    case 'needs_plan_sharing':
      return PaywallReason.sharing;
    case 'needs_plan_emergency':
      return PaywallReason.emergency;
    case 'needs_plan':
      return PaywallReason.needsPlan;
    case 'daily_limit' || 'owner_needs_plan_sharing' || 'owner_plan_inactive':
      return null;
  }
  // Older servers: no details, only the message.
  final m = error.message.toLowerCase();
  if (m.contains('daily')) return null;
  if (m.contains('storage limit')) return PaywallReason.storage;
  if (m.contains('files on the')) return PaywallReason.fileSize;
  if (m.contains('vaults')) return PaywallReason.vaults;
  return PaywallReason.needsPlan;
}

/// Where the paywall lives: under Settings on phones, under Account on wider screens (the
/// Settings route redirects there but drops the query, so go straight to it). [families]
/// opens it on the Liso Families plans.
String paywallLocation(
  BuildContext context, {
  PaywallReason? reason,
  bool families = false,
}) {
  final base = MediaQuery.sizeOf(context).width < mediumBreakpoint
      ? '/settings/paywall'
      : '/account/paywall';
  final query = [
    if (reason != null) 'reason=${reason.name}',
    if (families) 'plan=families',
  ];
  return query.isEmpty ? base : '$base?${query.join('&')}';
}

/// The Liso Families page (members, invites, join with a code).
String familyLocation(BuildContext context) =>
    MediaQuery.sizeOf(context).width < mediumBreakpoint
    ? '/settings/family'
    : '/account/family';

String cloudAccountLocation(BuildContext context) =>
    MediaQuery.sizeOf(context).width < mediumBreakpoint
    ? '/settings/cloud'
    : '/account/cloud';

/// Plans whose accounts get Premium features (2FA codes, Password Health, breach check).
bool planIsPremium(String plan) =>
    plan == 'trial' ||
    plan == 'pro' ||
    plan == 'lifetime' ||
    plan == 'families';

/// The `family` block of `GET /cloud/v1/entitlements`: this account's Liso Families
/// membership. The server has no names or emails, so the organizer is shown by Liso ID.
class CloudFamilyInfo {
  const CloudFamilyInfo({
    required this.role,
    required this.active,
    this.organizerLisoId,
    this.seatsUsed,
    this.members,
    this.maxAccounts,
  });

  static CloudFamilyInfo? fromJson(Object? j) {
    if (j is! Map) return null;
    int? n(String k) => j[k] is num ? (j[k] as num).toInt() : null;
    return CloudFamilyInfo(
      role: j['role'] == 'organizer' ? 'organizer' : 'member',
      active: j['active'] == true,
      organizerLisoId: j['organizer_liso_id'] is String
          ? j['organizer_liso_id'] as String
          : null,
      seatsUsed: n('seats_used'),
      members: n('members'),
      maxAccounts: n('max_accounts'),
    );
  }

  /// `organizer` or `member`.
  final String role;

  /// The organizer's Liso Families subscription is active.
  final bool active;
  final String? organizerLisoId;

  /// Members (organizer included) plus pending invites.
  final int? seatsUsed;
  final int? members;
  final int? maxAccounts;

  bool get isOrganizer => role == 'organizer';
}

/// `GET /cloud/v1/entitlements`: the server's view of the plan (the source of truth).
class CloudPlanInfo {
  const CloudPlanInfo({
    required this.plan,
    this.premium,
    this.trialEndsAt,
    this.expiresAt,
    this.storageLimitBytes,
    this.maxUploadBytes,
    this.maxVaults,
    this.maxMembersPerVault,
    this.storageUsedBytes,
    this.ownedVaults,
    this.source,
    this.family,
    this.familyInvites = 0,
    this.gift = false,
  });

  factory CloudPlanInfo.fromJson(Map<String, Object?> j) {
    DateTime? at(Object? v) =>
        v is num ? DateTime.fromMillisecondsSinceEpoch(v.toInt()) : null;
    final limits = j['limits'];
    final usage = j['usage'];
    int? limit(String k) {
      final v = limits is Map ? limits[k] : null;
      return v is num ? v.toInt() : null;
    }

    int? used(String k) {
      final v = usage is Map ? usage[k] : null;
      return v is num ? v.toInt() : null;
    }

    final plan = j['plan'] is String ? j['plan']! as String : 'none';
    final premium = j['premium'];
    return CloudPlanInfo(
      plan: plan,
      premium: premium is bool ? premium : planIsPremium(plan),
      trialEndsAt: at(j['trial_ends_at']),
      expiresAt: at(j['expires_at']),
      storageLimitBytes: limit('storageBytes'),
      maxUploadBytes: limit('maxUploadBytes'),
      maxVaults: limit('maxVaults'),
      maxMembersPerVault: limit('maxMembersPerVault'),
      storageUsedBytes: used('storage_used_bytes'),
      ownedVaults: used('owned_vaults'),
      source: j['source'] is String ? j['source']! as String : null,
      family: CloudFamilyInfo.fromJson(j['family']),
      familyInvites: j['family_invites'] is num
          ? (j['family_invites']! as num).toInt()
          : 0,
      gift: j['gift'] == true,
    );
  }

  /// `free`, `trial`, `pro` (shown as Premium), `lifetime` or `families`; `none` only
  /// defensively.
  final String plan;

  /// Where the plan comes from: `revenuecat`, `dodo`, `legacy`, `admin`, `trial`, or `family`
  /// (a Liso Families member, through the organizer).
  final String? source;

  /// Liso Families membership, or null.
  final CloudFamilyInfo? family;

  /// Liso Families invites sent to this account's Liso ID and waiting for an answer.
  final int familyInvites;

  /// The winning entitlement is a gift code (ends at [expiresAt]; null for lifetime). Nothing
  /// to manage or renew.
  final bool gift;

  /// Premium features unlocked (the server's `premium`, else derived from [plan]).
  final bool? premium;
  final DateTime? trialEndsAt;
  final DateTime? expiresAt;

  /// Encrypted file storage the plan allows (0 on Free: no files).
  final int? storageLimitBytes;
  final int? maxUploadBytes;
  final int? maxVaults;

  /// Members besides the owner in each owned vault.
  final int? maxMembersPerVault;

  /// The server's measured file total for vaults this account owns.
  final int? storageUsedBytes;
  final int? ownedVaults;

  bool get inTrial => plan == 'trial';
  bool get paid => plan == 'pro' || plan == 'lifetime' || plan == 'families';

  /// Premium through someone else's Liso Families plan (nothing to manage or renew here).
  bool get viaFamily => source == 'family';
  bool get isFree => plan == 'free';
  bool get isPremium => premium ?? planIsPremium(plan);

  /// Whether an owner with [otherMembers] people besides themselves in a vault (active or
  /// invited) is at the plan's member limit. False when the plan or limit is unknown: the
  /// server still enforces it, this only lets the app offer the plans before the invite form.
  bool memberLimitReached(int otherMembers) {
    final max = maxMembersPerVault;
    return max != null && otherMembers >= max;
  }

  /// Whether owning [owned] vaults is at the plan's vault limit (same caveats).
  bool vaultLimitReached(int owned) {
    final max = maxVaults;
    return max != null && owned >= max;
  }

  /// Days left in the server trial, counting a started day as a day (1 on its last day), or
  /// null outside the trial.
  int? trialDaysLeft(DateTime now) {
    final end = trialEndsAt;
    if (!inTrial || end == null || !end.isAfter(now)) return null;
    return (end.difference(now).inMinutes / Duration.minutesPerDay).ceil();
  }
}

/// Device pref holding the last plan the server reported, as `<account_id>:<plan>`, so an
/// offline Free account stays Free (and a paid one stays Premium) until the next check.
const String cloudPlanCachePref = 'cloud_plan_last';

/// Device pref holding the account id whose trial this device just saw end (`trial` cached,
/// `free` reported); the vault list shows the one-time "trial ended" sheet and clears it.
const String trialEndedPendingPref = 'cloud_trial_ended_pending';

/// Whether the cached plan ([cachedBefore], `<account_id>:<plan>`) was this account's trial
/// and the server now reports Free.
bool trialJustEnded(String cachedBefore, String accountId, String planNow) =>
    planNow == 'free' && cachedBefore == '$accountId:trial';

/// Null when billing is hidden (self-hosted, This Device Only, unofficial builds) or the
/// device has no server connection. Not retried automatically.
/// Asks the server to re-read this account's RevenueCat purchases and record them.
const String revenueCatSyncPath = '/cloud/v1/billing/revenuecat/sync';

/// Last sync attempt per account, so a plan the server still won't grant (for example a
/// sandbox purchase on a server that refuses them) is not re-requested on every rebuild.
final Map<String, DateTime> _lastStoreSync = {};

/// How long after a sync attempt the plan loader waits before trying again.
const Duration storeSyncInterval = Duration(minutes: 1);

@visibleForTesting
void resetStoreSyncThrottle() => _lastStoreSync.clear();

/// Returns the entitlements JSON to show: [server] as is, unless the server reports no paid
/// plan while [store] (RevenueCat billing; null elsewhere) reports an active purchase. Then it calls [sync]
/// (`POST` [revenueCatSyncPath]) and uses the server's updated entitlements.
///
/// That mismatch happens when RevenueCat sends no webhook: a purchase made while signed out
/// (an anonymous RevenueCat user, e.g. in v1) and merged into this account at sign-in or on
/// restore. Any failure keeps [server]: the server stays the source of truth.
Future<Map<String, dynamic>> reconcileStorePurchase({
  required Map<String, dynamic> server,
  required String accountId,
  required BillingService? store,
  required Future<Map<String, dynamic>> Function() sync,
  DateTime Function() now = DateTime.now,
}) async {
  final plan = server['plan'];
  final unpaid = plan == 'free' || plan == 'trial' || plan == 'none';
  if (!unpaid || store == null) return server;
  final last = _lastStoreSync[accountId];
  if (last != null && now().difference(last) < storeSyncInterval) {
    return server;
  }
  try {
    if (!(await store.status()).active) return server;
    _lastStoreSync[accountId] = now();
    final r = await sync();
    final e = r['entitlements'];
    return e is Map<String, dynamic> ? e : server;
  } on Object catch (_) {
    return server;
  }
}

final cloudPlanProvider = FutureProvider.autoDispose<CloudPlanInfo?>((
  ref,
) async {
  if (ref.watch(billingProvider) == null) return null;
  final liso = ref.watch(lisoOrNullProvider);
  final api = liso?.api;
  if (liso == null || api == null) return null;
  final info = CloudPlanInfo.fromJson(
    await reconcileStorePurchase(
      server: await api.extensionJson(
        'GET',
        WebCheckoutBilling.entitlementsPath,
      ),
      accountId: liso.accountId,
      store: switch (ref.read(billingProvider)) {
        final RevenueCatBilling b => b,
        _ => null,
      },
      sync: () => api.extensionJson('POST', revenueCatSyncPath),
    ),
  );
  final prefs = ref.read(prefsProvider);
  if (trialJustEnded(
    prefs.viewPref(cloudPlanCachePref, ''),
    liso.accountId,
    info.plan,
  )) {
    prefs.setViewPref(trialEndedPendingPref, liso.accountId);
  }
  prefs.setViewPref(cloudPlanCachePref, '${liso.accountId}:${info.plan}');
  return info;
}, retry: (_, _) => null);

/// Whether Premium features (2FA codes, Password Health, the breach check) are unlocked.
///
/// Only Liso Cloud accounts are gated: This Device Only, self-hosted servers and builds that
/// don't show billing get everything (there is no entitlement source there; Liso's
/// open-source stance). On Liso Cloud: the server's plan, else the last plan cached on this
/// device, else true. Failing open matters most for 2FA codes: nobody gets locked out of a
/// login because the plan couldn't be checked offline.
///
/// This is a client-side gate in an open-source app, so a modified build can remove it (the
/// same is true of Bitwarden's clients). The server enforces what it stores: files, vaults
/// and members.
final premiumProvider = Provider.autoDispose<bool>((ref) {
  if (ref.watch(billingProvider) == null) return true;
  final info = ref.watch(cloudPlanProvider).value;
  if (info != null) return info.isPremium;
  final liso = ref.watch(lisoOrNullProvider);
  if (liso == null) return true;
  return premiumFromCache(
    ref.read(prefsProvider).viewPref(cloudPlanCachePref, ''),
    liso.accountId,
  );
});

/// Reads the cached `<account_id>:<plan>` pref: false only for a cached Free plan of this
/// account; anything else (no cache, another account, a paid plan) allows Premium features.
bool premiumFromCache(String cached, String accountId) {
  final prefix = '$accountId:';
  if (!cached.startsWith(prefix)) return true;
  return cached.substring(prefix.length) != 'free';
}

/// Opens the paywall for a Premium feature the user just tried to use.
void openPremiumPaywall(BuildContext context, PaywallReason reason) =>
    GoRouter.of(context).go(paywallLocation(context, reason: reason));

/// File bytes in the vaults this account owns (storage is charged to the vault owner), from
/// the synced file list. Plaintext sizes, so it slightly undercounts the encrypted total.
final cloudStorageUsedProvider = Provider.autoDispose<int>((ref) {
  final liso = ref.watch(lisoOrNullProvider);
  final vaults = ref.watch(vaultsProvider);
  if (liso == null || !liso.isUnlocked) return 0;
  var total = 0;
  for (final (v, _) in vaults) {
    if (v.ownerAccountId != liso.accountId) continue;
    for (final f in liso.files.list(v.vaultId)) {
      total += f.size;
    }
  }
  return total;
});
