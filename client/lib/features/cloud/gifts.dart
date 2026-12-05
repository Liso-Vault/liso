// SPDX-License-Identifier: AGPL-3.0-only
// Liso Cloud gift codes (docs plan 2026-12-04-gift-codes §7): where a code may be typed, code
// normalization, the public `/cloud/v1/gifts/*` routes, error messages, and the gift shown on
// the plan everywhere. Only HTTP calls: the open client never imports the closed cloud code.
//
// Store rules (§3): a code may be typed only on the web app, Windows and Linux. On iOS, Android
// and macOS there is no field, no `/redeem` route and no redemption string; those builds only
// show the passive "Gift" label of a plan redeemed elsewhere.
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:liso_sdk/liso_sdk.dart';

import '../../core/build_flavor.dart';
import '../../l10n/l10n.dart';
import '../../state/providers.dart';
import '../../ui/snack.dart' show describeError;
import 'billing.dart';
import 'cloud_plan.dart';

/// The route of the redeem screen (`/redeem?code=…`). Registered only where
/// [giftRedeemSurface] is non-null.
const String giftRedeemPath = '/redeem';

/// The gift surface this build reports to `GET /cloud/v1/gifts/availability`: `web`, `windows`,
/// `linux` or `android-foss` (the open source Android APK, which has no Google Play and so no
/// store rules), or null where a code must never be typed (iOS, macOS and the Google Play app:
/// store rules). [web], [platform] and [foss] exist for tests.
String? giftRedeemSurface({
  bool web = kIsWeb,
  TargetPlatform? platform,
  bool? foss,
}) {
  if (web) return 'web';
  return switch (platform ?? defaultTargetPlatform) {
    TargetPlatform.windows => 'windows',
    TargetPlatform.linux => 'linux',
    TargetPlatform.android when foss ?? isFossAndroid => 'android-foss',
    _ => null,
  };
}

/// Crockford base32 without `I L O U` (Appendix A).
const String giftCodeAlphabet = '0123456789ABCDEFGHJKMNPQRSTVWXYZ';

String _mapLookalikes(String s) => s
    .replaceAll('O', '0')
    .replaceAll('I', '1')
    .replaceAll('L', '1')
    .replaceAll('U', 'V');

/// The 10 code characters of anything a person may type or paste (`LISO-XXXXX-XXXXX`, lower
/// case, spaces, a `lisovault.com/g/…` or `/redeem?code=…` link), or null (Appendix A):
/// 1. the `code` query parameter of a link, else its last path segment;
/// 2. upper case, keeping only `0-9A-Z`;
/// 3. `O→0`, `I→1`, `L→1`, `U→V`;
/// 4. a leading `LISO` dropped when 14 characters remain;
/// 5. exactly 10 alphabet characters left.
String? normalizeGiftCode(String input) {
  var s = input.trim();
  if (s.contains('/') || s.contains('?')) {
    final uri = Uri.tryParse(s);
    if (uri != null) {
      final q = uri.queryParameters['code'];
      if (q != null && q.trim().isNotEmpty) {
        s = q;
      } else {
        final segs = uri.pathSegments.where((p) => p.isNotEmpty);
        if (segs.isNotEmpty) s = segs.last;
      }
    }
  }
  s = s.toUpperCase().replaceAll(RegExp('[^0-9A-Z]'), '');
  // Step 4 after step 3: `LISO` itself maps to `11S0`.
  if (s.length == 14 && _mapLookalikes(s.substring(0, 4)) == '11S0') {
    s = s.substring(4);
  }
  s = _mapLookalikes(s);
  if (s.length != 10) return null;
  for (final c in s.split('')) {
    if (!giftCodeAlphabet.contains(c)) return null;
  }
  return s;
}

/// `LISO-XXXXX-XXXXX` for normalized code characters.
String formatGiftCode(String code) =>
    'LISO-${code.substring(0, 5)}-${code.substring(5)}';

/// [from] plus [months] UTC calendar months, rolling over like JavaScript `setUTCMonth` (31
/// January + 1 month is early March), the server's rule for `ends_at`.
DateTime addCalendarMonths(DateTime from, int months) {
  final u = from.toUtc();
  return DateTime.utc(
    u.year,
    u.month + months,
    u.day,
    u.hour,
    u.minute,
    u.second,
    u.millisecond,
  ).toLocal();
}

/// `GET /cloud/v1/gifts/preview`: what a code gives. [plan] is `pro`, `families` or
/// `lifetime`; [months] is null for lifetime.
class GiftPreview {
  const GiftPreview({required this.valid, this.plan, this.months});

  static const GiftPreview invalid = GiftPreview(valid: false);

  factory GiftPreview.fromJson(Map<String, Object?> j) {
    final plan = j['plan'];
    if (j['valid'] != true || plan is! String) return invalid;
    final m = j['months'];
    return GiftPreview(
      valid: true,
      plan: plan,
      months: m is num ? m.toInt() : null,
    );
  }

  final bool valid;
  final String? plan;
  final int? months;
}

/// `POST /cloud/v1/gifts/redeem`: the redeemed plan.
class GiftRedemption {
  const GiftRedemption({
    required this.plan,
    this.months,
    this.startsAt,
    this.endsAt,
    this.alsoSubscribed,
  });

  factory GiftRedemption.fromJson(Map<String, Object?> j) {
    DateTime? at(Object? v) =>
        v is num ? DateTime.fromMillisecondsSinceEpoch(v.toInt()) : null;
    final m = j['months'];
    final also = j['also_subscribed'];
    return GiftRedemption(
      plan: j['plan'] is String ? j['plan']! as String : 'pro',
      months: m is num ? m.toInt() : null,
      startsAt: at(j['starts_at']),
      endsAt: at(j['ends_at']),
      alsoSubscribed: also == 'dodo' || also == 'revenuecat'
          ? also as String
          : null,
    );
  }

  final String plan;
  final int? months;
  final DateTime? startsAt;

  /// Null for lifetime.
  final DateTime? endsAt;

  /// `dodo` or `revenuecat` when the account also has a renewing subscription to cancel.
  final String? alsoSubscribed;
}

/// The public gift routes (Appendix A).
abstract interface class GiftService {
  Future<bool> availability(String surface);
  Future<GiftPreview> preview(String code);
  Future<GiftRedemption> redeem(String code);
}

/// [GiftService] over the Liso API client, the way [WebCheckoutBilling] calls `/cloud/v1`.
class HttpGiftService implements GiftService {
  HttpGiftService(this.api);

  static const String availabilityPath = '/cloud/v1/gifts/availability';
  static const String previewPath = '/cloud/v1/gifts/preview';
  static const String redeemPath = '/cloud/v1/gifts/redeem';

  final ApiClient api;

  @override
  Future<bool> availability(String surface) async {
    final r = await api.extensionJson(
      'GET',
      '$availabilityPath?surface=${Uri.encodeQueryComponent(surface)}',
    );
    return r['enabled'] == true;
  }

  /// [code] is normalized code characters (sent formatted).
  @override
  Future<GiftPreview> preview(String code) async => GiftPreview.fromJson(
    await api.extensionJson(
      'GET',
      '$previewPath?code=${Uri.encodeQueryComponent(formatGiftCode(code))}',
    ),
  );

  @override
  Future<GiftRedemption> redeem(String code) async => GiftRedemption.fromJson(
    await api.extensionJson(
      'POST',
      redeemPath,
      body: {'code': formatGiftCode(code)},
    ),
  );
}

/// Null without a server connection.
final giftServiceProvider = Provider.autoDispose<GiftService?>((ref) {
  ref.watch(lisoStateProvider);
  final api = ref.watch(lisoOrNullProvider)?.api;
  return api == null ? null : HttpGiftService(api);
});

/// Availability answers kept in memory for 6 hours (§5.3), per surface.
class GiftAvailabilityCache {
  static const Duration ttl = Duration(hours: 6);
  final Map<String, (DateTime, bool)> _entries = {};

  bool? get(String key, DateTime now) {
    final e = _entries[key];
    if (e == null || now.difference(e.$1) >= ttl) return null;
    return e.$2;
  }

  void put(String key, bool value, DateTime now) =>
      _entries[key] = (now, value);
}

final giftAvailabilityCacheProvider = Provider<GiftAvailabilityCache>(
  (_) => GiftAvailabilityCache(),
);

/// Whether this build may show the gift code field now: a gift surface, Liso Cloud billing
/// visible (official build, Liso Cloud, unlocked), and the server says yes for the surface.
/// False on any error. Not retried automatically.
final giftAvailabilityProvider = FutureProvider.autoDispose<bool>((ref) async {
  final surface = giftRedeemSurface();
  if (surface == null) return false;
  ref.watch(lisoStateProvider);
  final liso = ref.watch(lisoOrNullProvider);
  if (!cloudBillingVisible(
        ref.watch(appConfigProvider),
        ref.watch(serverModeProvider),
        liso,
      ) ||
      !liso!.isUnlocked) {
    return false;
  }
  final service = ref.watch(giftServiceProvider);
  if (service == null) return false;
  final cache = ref.watch(giftAvailabilityCacheProvider);
  final key = '${liso.api?.serverOrigin ?? ''}|$surface';
  if (cache.get(key, DateTime.now()) case final hit?) return hit;
  try {
    final enabled = await service.availability(surface);
    cache.put(key, enabled, DateTime.now());
    return enabled;
  } on Object catch (_) {
    return false;
  }
}, retry: (_, _) => null);

/// Whether the "Have a Code?" entry points show: never on iOS, Android or macOS, whatever the
/// availability says; elsewhere only when [giftAvailabilityProvider] is true.
bool giftEntryVisible(WidgetRef ref) =>
    giftRedeemSurface() != null &&
    ref.watch(giftAvailabilityProvider).value == true;

/// A code from `/redeem?code=` that arrived while the vault was locked or before an account
/// existed. Memory only (never written to disk); the router opens the redeem screen with it
/// once the vault is unlocked.
class PendingGiftCode extends Notifier<String?> {
  @override
  String? build() => null;

  void hold(String code) => state = code;

  /// The held code, if any (without forgetting it).
  String? get held => state;

  /// Returns the held code and forgets it.
  String? take() {
    final c = state;
    state = null;
    return c;
  }
}

final pendingGiftCodeProvider = NotifierProvider<PendingGiftCode, String?>(
  PendingGiftCode.new,
);

// ------------------------------------------------------------------ text

/// "3 months of Liso Premium", "1 year of Liso Families (you and 5 others)", "Liso Lifetime".
String giftPreviewText(String plan, int? months) {
  if (plan == 'lifetime' || months == null) return t('gift_preview_lifetime');
  final family = plan == 'families';
  if (months % 12 == 0) {
    return tp(
      family ? 'gift_preview_families_years' : 'gift_preview_pro_years',
      months ~/ 12,
    );
  }
  return tp(
    family ? 'gift_preview_families_months' : 'gift_preview_pro_months',
    months,
  );
}

/// The confirm button: "Redeem 3 Months of Premium".
String giftRedeemButtonText(String plan, int? months) {
  if (plan == 'lifetime' || months == null) return t('gift_redeem_lifetime');
  final family = plan == 'families';
  if (months % 12 == 0) {
    return tp(
      family ? 'gift_redeem_families_years' : 'gift_redeem_pro_years',
      months ~/ 12,
    );
  }
  return tp(
    family ? 'gift_redeem_families_months' : 'gift_redeem_pro_months',
    months,
  );
}

/// The plan's display name for a gift plan id.
String giftPlanName(String plan) => switch (plan) {
  'families' => t('plan_families'),
  'lifetime' => t('plan_lifetime'),
  _ => t('plan_premium'),
};

/// One friendly line for a failed preview or redeem, keyed on the server's
/// `error.details.reason`, then on the error code. [formatDate] formats `expires_at`.
String giftErrorMessage(Object error, {String Function(DateTime)? formatDate}) {
  if (error is LisoApiException) {
    final d = error.details;
    final reason = d is Map ? d['reason'] : null;
    switch (reason) {
      case 'gift_invalid':
        return t('gift_error_invalid');
      case 'gift_already_redeemed':
        return t('gift_error_already_redeemed');
      case 'gift_not_needed':
        final plan = giftPlanName(
          d is Map && d['plan'] is String ? d['plan'] as String : 'pro',
        );
        final exp = d is Map ? d['expires_at'] : null;
        if (exp is num) {
          final at = DateTime.fromMillisecondsSinceEpoch(exp.toInt());
          return t(
            'gift_error_not_needed',
            args: {
              'plan': plan,
              'date':
                  formatDate?.call(at) ?? at.toIso8601String().split('T').first,
            },
          );
        }
        return t('gift_error_not_needed_forever', args: {'plan': plan});
      case 'gift_unavailable':
        return t('gift_error_unavailable');
    }
    switch (error.wireCode) {
      case 'rate_limited':
        return t('gift_error_rate_limited');
      case 'forbidden':
        return t('gift_error_forbidden');
      case 'device_revoked':
        return t('gift_error_device_revoked');
      // A server without gift routes.
      case 'not_found':
        return t('gift_error_unavailable');
    }
  }
  return describeError(error);
}

/// Days left on an active gift, counting a started day as a day, when it ends within 7 days;
/// null otherwise (no gift, lifetime, or more than 7 days left).
int? giftDaysLeft(CloudPlanInfo? info, DateTime now) {
  final end = info?.expiresAt;
  if (info == null || !info.gift || end == null || !end.isAfter(now)) {
    return null;
  }
  final days = (end.difference(now).inMinutes / Duration.minutesPerDay).ceil();
  return days <= 7 ? days : null;
}
