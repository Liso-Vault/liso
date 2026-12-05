// SPDX-License-Identifier: Apache-2.0
import 'dart:typed_data';

import 'package:liso_contracts/liso_contracts.dart';
import 'package:liso_crypto/liso_crypto.dart' as cr;

import '../core/errors.dart';
import '../core/ids.dart';
import '../liso.dart';
import 'approvals.dart';

/// How this device joined the account.
enum DeviceAddedVia {
  /// The account was created on this device.
  created('created'),

  /// Approved by another device with a QR code.
  pairing('pairing'),

  /// Signed in with the recovery phrase.
  recovery('recovery');

  const DeviceAddedVia(this.wire);
  final String wire;

  static DeviceAddedVia? fromWire(Object? s) {
    for (final v in values) {
      if (v.wire == s) return v;
    }
    return null;
  }
}

/// The outcome of checking a [DeviceInfo] against the account's identity keys (SPEC §10.1).
class DeviceEnrollmentCheck {
  const DeviceEnrollmentCheck({
    required this.bound,
    required this.ed25519,
    required this.mldsa65,
  });

  /// The statement names this account, this device id and the device's listed keys.
  final bool bound;

  /// The Ed25519 identity signature (`device_enroll`) over the statement verifies.
  final bool ed25519;

  /// The ML-DSA-65 identity signature verifies (checked only after Ed25519 passed).
  final bool mldsa65;

  /// Bound and both identity signatures verify.
  bool get ok => bound && ed25519 && mldsa65;
}

/// Checks that device [d] was enrolled by the account: its statement is bound to [accountId],
/// its id and keys, and the hybrid identity signature (purpose `device_enroll`) verifies with
/// the account's identity public keys. Never throws.
DeviceEnrollmentCheck verifyDeviceEnrollment(
  DeviceInfo d, {
  required String accountId,
  required Uint8List identityPublicKey,
  required Uint8List pqIdentityPublicKey,
}) {
  final bound =
      d.statement.accountId == accountId &&
      d.statement.deviceId == d.deviceId &&
      d.statement.devicePubkey == d.devicePubkey &&
      d.statement.pqDevicePubkey == d.pqDevicePubkey;
  if (!bound) {
    return const DeviceEnrollmentCheck(
      bound: false,
      ed25519: false,
      mldsa65: false,
    );
  }
  try {
    final msg = signingBytes(SignaturePurpose.deviceEnroll, d.statement.toJson());
    final edOk = cr.verifyDetached(
      unb64(d.identitySignature),
      msg,
      identityPublicKey,
    );
    var pqOk = false;
    if (edOk) {
      try {
        pqOk = cr.mldsa65Verify(
          unb64(d.pqIdentitySignature),
          msg,
          pqIdentityPublicKey,
        );
      } on Object {
        pqOk = false;
      }
    }
    return DeviceEnrollmentCheck(bound: true, ed25519: edOk, mldsa65: pqOk);
  } on Object {
    return const DeviceEnrollmentCheck(
      bound: true,
      ed25519: false,
      mldsa65: false,
    );
  }
}

/// What a device reports about itself: hardware, OS, app and browser. Each device writes its
/// own entry to the personal vault's settings record (pref `device.<device_id>`), so it is
/// end-to-end encrypted like every record: only the account's own devices can read it, and the
/// server only sees ciphertext.
class DeviceDetails {
  const DeviceDetails({
    this.model,
    this.manufacturer,
    this.os,
    this.osVersion,
    this.appVersion,
    this.appBuild,
    this.browser,
    this.browserVersion,
    this.formFactor,
    this.locale,
    this.timeZone,
    this.hostname,
    this.addedVia,
    this.updatedAt,
  });

  /// Human-readable model ("iPhone 16 Pro", "Pixel 9", "MacBook Pro").
  final String? model;
  final String? manufacturer;

  /// Operating system name ("iOS", "Android", "macOS", "Windows 11 Pro", "Ubuntu").
  final String? os;
  final String? osVersion;
  final String? appVersion;
  final String? appBuild;

  /// Browser for the web app and extension ("Chrome", "Firefox", "Safari").
  final String? browser;
  final String? browserVersion;

  /// "phone", "tablet", "desktop", "browser" or "terminal".
  final String? formFactor;

  /// The device's language setting ("en-US").
  final String? locale;

  /// IANA time zone or offset name ("Europe/Lisbon", "PST").
  final String? timeZone;

  /// The computer's network name, when the OS has one.
  final String? hostname;
  final DeviceAddedVia? addedVia;

  /// When the device last changed this entry (ms).
  final int? updatedAt;

  static const int _maxLen = 128;

  static String? _str(Object? v) {
    if (v is! String) return null;
    final t = v.trim();
    if (t.isEmpty) return null;
    return t.length > _maxLen ? t.substring(0, _maxLen) : t;
  }

  factory DeviceDetails.fromJson(Map<String, Object?> j) => DeviceDetails(
    model: _str(j['model']),
    manufacturer: _str(j['manufacturer']),
    os: _str(j['os']),
    osVersion: _str(j['os_version']),
    appVersion: _str(j['app_version']),
    appBuild: _str(j['app_build']),
    browser: _str(j['browser']),
    browserVersion: _str(j['browser_version']),
    formFactor: _str(j['form_factor']),
    locale: _str(j['locale']),
    timeZone: _str(j['time_zone']),
    hostname: _str(j['hostname']),
    addedVia: DeviceAddedVia.fromWire(j['added_via']),
    updatedAt: j['updated_at'] is num ? (j['updated_at']! as num).toInt() : null,
  );

  /// The stored form, without `updated_at` (used to tell whether anything changed).
  Map<String, Object?> _content() => <String, Object?>{
    'v': 1,
    'model': ?_str(model),
    'manufacturer': ?_str(manufacturer),
    'os': ?_str(os),
    'os_version': ?_str(osVersion),
    'app_version': ?_str(appVersion),
    'app_build': ?_str(appBuild),
    'browser': ?_str(browser),
    'browser_version': ?_str(browserVersion),
    'form_factor': ?_str(formFactor),
    'locale': ?_str(locale),
    'time_zone': ?_str(timeZone),
    'hostname': ?_str(hostname),
    'added_via': ?addedVia?.wire,
  };

  Map<String, Object?> toJson() => <String, Object?>{
    ..._content(),
    'updated_at': ?updatedAt,
  };

  DeviceDetails copyWith({DeviceAddedVia? addedVia, int? updatedAt}) =>
      DeviceDetails(
        model: model,
        manufacturer: manufacturer,
        os: os,
        osVersion: osVersion,
        appVersion: appVersion,
        appBuild: appBuild,
        browser: browser,
        browserVersion: browserVersion,
        formFactor: formFactor,
        locale: locale,
        timeZone: timeZone,
        hostname: hostname,
        addedVia: addedVia ?? this.addedVia,
        updatedAt: updatedAt ?? this.updatedAt,
      );

  bool sameContentAs(DeviceDetails other) =>
      canonicalJson(_content()) == canonicalJson(other._content());

  /// "iOS 26.1", "Windows 11 Pro 24H2", or null.
  String? get osLabel {
    final parts = [?os, ?osVersion];
    return parts.isEmpty ? null : parts.join(' ');
  }

  /// "Chrome 131", or null.
  String? get browserLabel {
    final parts = [?browser, ?browserVersion];
    return parts.isEmpty ? null : parts.join(' ');
  }

  /// "2.1.0 (74)", or null.
  String? get appLabel {
    if (appVersion == null) return null;
    return appBuild == null ? appVersion : '$appVersion ($appBuild)';
  }

  /// "Apple iPhone 16 Pro", without repeating a manufacturer already in the model.
  String? get modelLabel {
    if (model == null) return manufacturer;
    final m = manufacturer;
    if (m == null || model!.toLowerCase().startsWith(m.toLowerCase())) {
      return model;
    }
    return '$m $model';
  }
}

/// A device of this account with its enrollment checked against the identity key.
class AccountDevice {
  const AccountDevice(
    this.info, {
    required this.isThisDevice,
    required this.verified,
    this.pqVerified = false,
    this.details,
    this.label,
  });
  final DeviceInfo info;
  final bool isThisDevice;

  /// The enrollment statement verifies with the account identity key.
  final bool verified;

  /// The post-quantum (ML-DSA-65) enrollment signature verifies too.
  final bool pqVerified;

  /// What the device reported about itself (encrypted in the personal vault), if anything.
  final DeviceDetails? details;

  /// A name the user gave the device, if any.
  final String? label;

  bool get revoked => info.revokedAt != null;

  /// Has an authenticated sync connection right now (null: the server does not say).
  bool? get online => info.online;

  /// Enrollment names that say nothing about the device (phones often report "localhost").
  static const Set<String> _genericNames = {
    'localhost',
    'web',
    'browser extension',
    'ios',
    'android',
    'macos',
    'windows',
    'linux',
    'cli',
  };

  /// The enrollment name, unless it is a generic one like "localhost".
  String? get meaningfulEnrollmentName {
    final n = info.nameValue?.trim();
    if (n == null || n.isEmpty || _genericNames.contains(n.toLowerCase())) {
      return null;
    }
    return n;
  }

  /// What to call the device: the user's name for it, else a meaningful enrollment name, else
  /// its model, else the enrollment name, else its platform.
  String get displayName =>
      label ??
      meaningfulEnrollmentName ??
      details?.modelLabel ??
      info.nameValue ??
      info.platform.wire;

  /// Short fingerprint of the device key (first 8 bytes of SHA-256, grouped).
  String get keyFingerprint {
    final h = cr.sha256(unb64(info.devicePubkey));
    final hex = [
      for (final b in h.take(8)) b.toRadixString(16).padLeft(2, '0'),
    ].join();
    return [
      for (var i = 0; i < hex.length; i += 4) hex.substring(i, i + 4),
    ].join(' ').toUpperCase();
  }
}

/// Lists, names and revokes devices (PLAN §6.5).
class DeviceService {
  DeviceService(this.liso);

  final Liso liso;

  /// Local meta key holding how this device joined the account ([DeviceAddedVia.wire]).
  static const String addedViaMetaKey = 'device.added_via';

  /// Settings pref prefix for a device's self-reported details.
  static const String detailsPrefPrefix = 'device.';

  /// Settings pref prefix for a user-given device name.
  static const String labelPrefPrefix = 'device_label.';

  static const int maxLabelLength = 64;

  SettingsRecord? _settings() {
    if (!liso.isUnlocked || liso.personalVaultId.isEmpty) return null;
    final p = liso.engine
        .get(liso.personalVaultId, LisoSingletonRecordIds.settings)
        ?.payload;
    return p is SettingsRecord ? p : null;
  }

  /// The details device [deviceId] reported, if any.
  DeviceDetails? detailsOf(String deviceId) {
    final v = _settings()?.prefs['$detailsPrefPrefix$deviceId'];
    if (v is! Map) return null;
    return DeviceDetails.fromJson(Map<String, Object?>.from(v));
  }

  /// The name the user gave device [deviceId], if any.
  String? labelOf(String deviceId) {
    final v = _settings()?.prefs['$labelPrefPrefix$deviceId'];
    if (v is! String) return null;
    final t = v.trim();
    return t.isEmpty ? null : t;
  }

  Future<List<AccountDevice>> list() async {
    final idKey = unb64(liso.account!.info.identityPubkey);
    final pqIdKey = unb64(liso.account!.info.pqIdentityPubkey);
    return [
      for (final d in await liso.requireApi.devices())
        () {
          final check = verifyDeviceEnrollment(
            d,
            accountId: liso.accountId,
            identityPublicKey: idKey,
            pqIdentityPublicKey: pqIdKey,
          );
          final edOk = check.bound && check.ed25519;
          final pqOk = edOk && check.mldsa65;
          return AccountDevice(
            d,
            isThisDevice: d.deviceId == liso.deviceId,
            verified: edOk,
            pqVerified: pqOk,
            details: detailsOf(d.deviceId),
            label: labelOf(d.deviceId),
          );
        }(),
    ];
  }

  /// Changes prefs in the personal vault's encrypted settings record (no-op while locked).
  Future<void> updateSettingsPrefs(
    void Function(Map<String, Object?> prefs) mutate,
  ) => _updatePrefs(mutate);

  /// The prefs of the personal vault's settings record, or null while locked.
  Map<String, Object?>? settingsPrefs() => _settings()?.prefs;

  Future<void> _updatePrefs(
    void Function(Map<String, Object?> prefs) mutate,
  ) async {
    final cur = _settings();
    if (!liso.isUnlocked || liso.personalVaultId.isEmpty) return;
    final now = liso.clock.nowMs();
    final prefs = Map<String, Object?>.from(cur?.prefs ?? const {});
    mutate(prefs);
    await liso.engine.put(
      liso.personalVaultId,
      SettingsRecord(
        schema: LisoRecordSchemas.settings,
        generator:
            cur?.generator ??
            const GeneratorSettings(
              mode: GeneratorMode.password,
              length: 20,
              uppercase: true,
              lowercase: true,
              digits: true,
              symbols: true,
              avoidAmbiguous: true,
              words: 5,
              separator: '-',
            ),
        autolockSeconds: cur?.autolockSeconds ?? 300,
        clipboardClearSeconds: cur?.clipboardClearSeconds ?? 30,
        prefs: prefs,
        updatedAt: now,
        conflicts: cur?.conflicts,
      ),
    );
  }

  /// Writes this device's [details] (encrypted, in the personal vault) when they changed since
  /// the last write. Fills in how the device joined the account. Returns whether it wrote.
  Future<bool> publishDetails(DeviceDetails details) async {
    if (!liso.isUnlocked || liso.personalVaultId.isEmpty) return false;
    var d = details;
    if (d.addedVia == null) {
      final via = DeviceAddedVia.fromWire(
        await liso.store.getMeta(addedViaMetaKey),
      );
      d = d.copyWith(addedVia: via ?? detailsOf(liso.deviceId)?.addedVia);
    }
    final existing = detailsOf(liso.deviceId);
    if (existing != null && existing.sameContentAs(d)) return false;
    final stamped = d.copyWith(updatedAt: liso.clock.nowMs());
    await _updatePrefs(
      (p) => p['$detailsPrefPrefix${liso.deviceId}'] = stamped.toJson(),
    );
    return true;
  }

  /// Names device [deviceId] for this account (null or blank clears the name).
  Future<void> rename(String deviceId, String? label) async {
    var t = label?.trim() ?? '';
    if (t.length > maxLabelLength) t = t.substring(0, maxLabelLength);
    if (t == (labelOf(deviceId) ?? '')) return;
    await _updatePrefs((p) {
      if (t.isEmpty) {
        p.remove('$labelPrefPrefix$deviceId');
      } else {
        p['$labelPrefPrefix$deviceId'] = t;
      }
    });
  }

  Future<void> _forget(String deviceId) async {
    final approver = liso.approvals.approverDevices().any(
      (d) => d.deviceId == deviceId.toLowerCase(),
    );
    if (detailsOf(deviceId) == null && labelOf(deviceId) == null && !approver) {
      return;
    }
    await _updatePrefs((p) {
      p.remove('$detailsPrefPrefix$deviceId');
      p.remove('$labelPrefPrefix$deviceId');
      if (approver) {
        final rest = [
          for (final d in parseApproverDevices(p[approverDevicesPrefKey]))
            if (d.deviceId != deviceId.toLowerCase()) d.toJson(),
        ];
        if (rest.isEmpty) {
          p.remove(approverDevicesPrefKey);
        } else {
          p[approverDevicesPrefKey] = rest;
        }
      }
    });
  }

  /// Revokes another device: its socket closes at once and HTTP access ends within 5 minutes.
  /// Its details and name are removed from the vault, and it leaves the agent approver set. Revoking this device signs out (wipes
  /// local data).
  Future<DeviceInfo> revoke(String deviceId) async {
    final info = await liso.requireApi.revokeDevice(deviceId);
    if (deviceId == liso.deviceId) {
      await liso.signOut();
    } else {
      try {
        await _forget(deviceId);
      } on Object {
        // Best effort: stale details of a revoked device are harmless.
      }
    }
    return info;
  }

  /// Signs out this device: revokes it on the server (best effort) and wipes local data.
  Future<void> signOutThisDevice() async {
    try {
      if (liso.api != null) await liso.requireApi.revokeDevice(liso.deviceId);
    } on LisoSdkException {
      // offline: local wipe still happens
    }
    await liso.signOut();
  }
}
