// SPDX-License-Identifier: AGPL-3.0-only
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show appFlavor;

/// The Android `foss` flavor (F-Droid and the open source APK; `--flavor foss`). It carries no
/// Google code (android/app/build.gradle.kts), so:
/// - QR codes are read with ZXing ([fossScanQr] in features/otp/qr_scan_screen.dart), not
///   mobile_scanner;
/// - Liso Cloud plans are bought on the web checkout, not Google Play Billing;
/// - passkeys use the system Credential Manager only (Android 14 and later).
///
/// [flavorOverride] lets tests pick a flavor.
bool get isFossAndroid =>
    !kIsWeb &&
    defaultTargetPlatform == TargetPlatform.android &&
    (flavorOverride ?? appFlavor) == 'foss';

@visibleForTesting
String? flavorOverride;
