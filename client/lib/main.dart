// SPDX-License-Identifier: AGPL-3.0-only
import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:liso_contracts/liso_contracts.dart';
import 'package:liso_sdk/liso_sdk.dart';
import 'package:material_ui/material_ui.dart';

import 'app/app.dart';
import 'app/config.dart';
import 'core/key_store.dart';
import 'core/packs_loader.dart';
import 'core/passkeys/passkey_authenticator.dart';
import 'core/prefs.dart';
import 'core/store_factory.dart';
import 'core/strength.dart';
import 'features/files/preview/preview_media_source.dart';
import 'features/tray/desktop_bridge.dart';
import 'l10n/l10n.dart';
import 'state/providers.dart';
import 'ui/brand_catalog.dart';
import 'ui/friendly_error_view.dart';
import 'core/crypto_features.dart';

Future<void> main(List<String> args) async {
  WidgetsFlutterBinding.ensureInitialized();
  // A widget that fails to build shows a calm message, not a red or grey box.
  ErrorWidget.builder = (details) => FriendlyErrorView(details: details);
  desktopStartup(args); // desktop: single instance, --quick-panel / --hidden
  // Deferred zxcvbn dictionaries (downloaded on the web). On native, warm up immediately; on
  // web, defer until after the first frame so the deferred chunk doesn't compete with startup.
  if (kIsWeb) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      unawaited(Strength.load().catchError((Object _) {}));
    });
  } else {
    unawaited(Strength.load().catchError((Object _) {}));
  }
  // Delete media-preview temp files left by builds before the loopback server (one release).
  unawaited(purgePreviewMedia());
  unawaited(BrandCatalog.instance.ensureLoaded());
  final (_, prefs) = await (initLocalization(), AppPrefs.load()).wait;
  final packs = await loadBundledPacks(
    disabled: {
      ...prefs.disabledPacks,
      if (!cryptoFeaturesAvailable) web3KitPackId,
    },
  );
  runApp(
    LisoLocalization(
      child: ProviderScope(
        overrides: [
          prefsProvider.overrideWithValue(prefs),
          packsProvider.overrideWithValue(packs),
          lisoOpenerProvider.overrideWithValue(
            (serverUrl) async => Liso.open(
              LisoConfig(
                store: await openPlatformStore(),
                keyStore: PlatformKeyStore(
                  promptTitle: () => t('unlock_your_vault'),
                  promptCancel: () => t('cancel'),
                ),
                serverUrl: serverUrl,
                platform: currentPlatform(),
                deviceName: deviceName(),
                packs: packs,
                clientVersion: appBuildName,
                passkeyAuthenticator: createPlatformPasskeyAuthenticator(
                  nativeRpId: AppConfig.fromEnvironment().passkeyRpId,
                ),
              ),
            ),
          ),
        ],
        child: const LisoApp(),
      ),
    ),
  );
}

DevicePlatform currentPlatform() {
  if (kIsWeb) return DevicePlatform.web;
  if (Platform.isIOS) return DevicePlatform.ios;
  if (Platform.isAndroid) return DevicePlatform.android;
  if (Platform.isMacOS) return DevicePlatform.macos;
  if (Platform.isWindows) return DevicePlatform.windows;
  return DevicePlatform.linux;
}

String deviceName() {
  if (kIsWeb) return 'Web';
  // Sandboxed mobile apps only see "localhost" as the host name.
  if (Platform.isIOS) return 'iPhone';
  if (Platform.isAndroid) return 'Android';
  try {
    var h = Platform.localHostname.trim();
    if (h.toLowerCase().endsWith('.local')) h = h.substring(0, h.length - 6);
    return h.isEmpty || h.toLowerCase() == 'localhost'
        ? Platform.operatingSystem
        : h;
  } on Object {
    return Platform.operatingSystem;
  }
}
