// SPDX-License-Identifier: AGPL-3.0-only
import 'package:flutter/foundation.dart' show kDebugMode;

/// The app version (`version:` in pubspec.yaml, or --build-name / --build-number): the Flutter
/// tool adds these defines to every build, so nothing has to be kept in sync by hand.
const String appBuildName = String.fromEnvironment(
  'FLUTTER_BUILD_NAME',
  defaultValue: '0.0.0',
);
const String appBuildNumber = String.fromEnvironment('FLUTTER_BUILD_NUMBER');

/// "2.1.0 (74)", or just the name when there is no build number.
const String appVersionLabel = appBuildNumber == ''
    ? appBuildName
    : '$appBuildName ($appBuildNumber)';

/// Compile-time configuration from exactly one `--dart-define-from-file`
/// (`dart_defines/liso.{debug,release}.json`). Values are never logged.
class AppConfig {
  const AppConfig({
    required this.apiUrl,
    required this.officialBuild,
    required this.revenueCatApple,
    required this.revenueCatAndroid,
    required this.legacyHiveBox,
    required this.legacyHiveKey,
    this.mockBillingFlag = false,
    this.passkeyRpId = 'lisovault.com',
  });

  factory AppConfig.fromEnvironment() => const AppConfig(
    apiUrl: String.fromEnvironment(
      'LISO_API_URL',
      defaultValue: 'https://api.lisovault.com',
    ),
    officialBuild: bool.fromEnvironment('LISO_OFFICIAL_BUILD'),
    revenueCatApple: String.fromEnvironment('REVENUECAT_API_KEY_APPLE'),
    revenueCatAndroid: String.fromEnvironment('REVENUECAT_API_KEY_ANDROID'),
    legacyHiveBox: String.fromEnvironment('LISO_LEGACY_HIVE_BOX'),
    legacyHiveKey: String.fromEnvironment('LISO_LEGACY_HIVE_KEY'),
    mockBillingFlag: bool.fromEnvironment('LISO_MOCK_BILLING'),
    passkeyRpId: String.fromEnvironment(
      'LISO_PASSKEY_RP_ID',
      defaultValue: 'lisovault.com',
    ),
  );

  /// Liso Cloud API (`api.lisovault.com`; a local `wrangler dev` in debug files).
  final String apiUrl;

  /// Official store build: enables the Liso Cloud paywall (PLAN §10).
  final bool officialBuild;
  final String revenueCatApple;
  final String revenueCatAndroid;

  /// v1 app-core Persistence box name and its base64 static key (PLAN §8.3 path 1). Empty in
  /// FOSS and self-built clients, which cannot read the v1 sandbox anyway.
  final String legacyHiveBox;
  final String legacyHiveKey;

  /// `LISO_MOCK_BILLING` (debug files only): simulated purchases for UI work. Ignored in
  /// release and profile builds; see [mockBilling].
  final bool mockBillingFlag;

  /// WebAuthn relying party id for passkey unlock (SPEC §4.6): `lisovault.com`. The native
  /// apps use it; it must serve `apple-app-site-association` (webcredentials) and
  /// `assetlinks.json` for this app's ids. The web client uses it on that domain and its
  /// subdomains, and its own host on any other origin.
  final String passkeyRpId;

  /// Simulated billing is allowed only in debug builds that ask for it explicitly.
  bool get mockBilling => kDebugMode && mockBillingFlag;

  bool get canMigrateInPlace =>
      legacyHiveBox.isNotEmpty && legacyHiveKey.isNotEmpty;

  @override
  String toString() => 'AppConfig(officialBuild: $officialBuild)';
}
