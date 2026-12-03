// SPDX-License-Identifier: Apache-2.0
import 'dart:async';

import 'package:liso_sdk/liso_sdk.dart';

/// Shown when a Liso Cloud Free account asks for a TOTP code.
const String totpPremiumMessage =
    '2FA codes need Liso Premium (lisovault.com/pricing)';

/// Shown when a Liso Cloud Free account asks for Password Health or a breach check.
const String healthPremiumMessage =
    'Password Health and exposed-password checks need Liso Premium (lisovault.com/pricing)';

/// The Liso Cloud plan as far as gating is concerned.
enum PlanStatus {
  /// Device-only or self-hosted (no Cloud entitlements endpoint): never gated.
  notGated,

  /// `trial`, `pro`, `lifetime` or `families` (Liso Families: every member has Premium).
  premium,

  /// `free` (or `none`: no plan).
  free,

  /// Could not be fetched (offline, unexpected answer): fail open.
  unknown,
}

/// A Premium feature on a Free account.
class PremiumRequired implements Exception {
  const PremiumRequired(this.message);
  final String message;
  @override
  String toString() => message;
}

/// Plan gating like Bitwarden's: on Liso Cloud Free, storing TOTP seeds works but generating
/// codes, Password Health and exposed-password checks are Premium. Self-hosted and device-only
/// accounts are never gated; when the plan cannot be fetched, everything is allowed.
class PlanGate {
  PlanGate(
    this._liso, {
    this.fetch,
    DateTime Function()? now,
    this.cacheFor = const Duration(minutes: 5),
  }) : _now = now ?? DateTime.now;

  /// `GET` path of the Liso Cloud entitlements (not part of the open protocol).
  static const String entitlementsPath = '/cloud/v1/entitlements';

  final Liso? Function() _liso;

  /// Replaces the HTTP call (tests).
  final Future<Map<String, Object?>?> Function()? fetch;
  final DateTime Function() _now;
  final Duration cacheFor;
  PlanStatus? _cached;
  DateTime? _cachedAt;

  /// Reads a plan id defensively: `{"plan": "free"}`, `{"plan": {"id": "free"}}` or
  /// `{"plan_id": "free"}`.
  static PlanStatus parse(Map<String, Object?>? j) {
    if (j == null) return PlanStatus.unknown;
    Object? plan = j['plan'] ?? j['plan_id'];
    if (plan is Map) plan = plan['id'] ?? plan['plan'];
    if (plan is! String) return PlanStatus.unknown;
    return switch (plan.toLowerCase()) {
      'free' || 'none' => PlanStatus.free,
      'trial' ||
      'pro' ||
      'premium' ||
      'lifetime' ||
      'families' => PlanStatus.premium,
      _ => PlanStatus.unknown,
    };
  }

  Future<PlanStatus> status() async {
    final at = _cachedAt;
    if (_cached != null && at != null && _now().difference(at) < cacheFor) {
      return _cached!;
    }
    final s = await _load();
    _cached = s;
    _cachedAt = _now();
    return s;
  }

  Future<PlanStatus> _load() async {
    try {
      if (fetch case final f?) return parse(await f());
      final l = _liso();
      final api = l?.api;
      if (l == null || api == null) return PlanStatus.notGated; // device-only
      final j = await api
          .extensionJson('GET', entitlementsPath)
          .timeout(const Duration(seconds: 8));
      return parse(j);
    } on LisoApiException catch (e) {
      // a self-hosted server has no Cloud endpoints
      return e.status == 404 || e.status == 405 || e.status == 501
          ? PlanStatus.notGated
          : PlanStatus.unknown;
    } on Object {
      return PlanStatus.unknown;
    }
  }

  /// Throws [PremiumRequired] for a known Free plan.
  Future<void> requireTotp() async {
    if (await status() == PlanStatus.free) {
      throw const PremiumRequired(totpPremiumMessage);
    }
  }

  /// Throws [PremiumRequired] for a known Free plan.
  Future<void> requireHealth() async {
    if (await status() == PlanStatus.free) {
      throw const PremiumRequired(healthPremiumMessage);
    }
  }

  /// Whether TOTP codes may be generated (false only for a known Free plan).
  Future<bool> totpAllowed() async => await status() != PlanStatus.free;
}
