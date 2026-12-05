// SPDX-License-Identifier: AGPL-3.0-only
import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:liso/app/config.dart';
import 'package:liso/core/packs_loader.dart';
import 'package:liso/core/prefs.dart';
import 'package:liso/features/film/film_service.dart';
import 'package:liso/state/providers.dart';
import 'package:liso_contracts/liso_contracts.dart';
import 'package:liso_packs/liso_packs.dart';
import 'package:liso_sdk/liso_sdk.dart';
import 'package:shared_preferences/shared_preferences.dart';

const String testPassword = 'correct horse battery staple 42';

const AppConfig testConfig = AppConfig(
  apiUrl: 'http://127.0.0.1:1',
  officialBuild: false,
  revenueCatApple: '',
  revenueCatAndroid: '',
  legacyHiveBox: '',
  legacyHiveKey: '',
);

PackRegistry? _packs;

/// The bundled packs, read from `assets/packs` on disk (no asset bundle needed).
PackRegistry bundledPacks() {
  if (_packs != null) return _packs!;
  final index = jsonDecode(
    File('assets/packs/index.json').readAsStringSync(),
  ) as Map<String, Object?>;
  final r = PackRegistry();
  for (final name in (index['packs']! as List<Object?>).cast<String>()) {
    r.loadFiles(
      decodePackBundle(File('assets/packs/$name.json').readAsStringSync()),
      trust: PackTrust.firstParty,
      strict: true,
    );
  }
  return _packs = r;
}

/// A fresh SDK instance on in-memory storage with the fast test KDF.
Future<Liso> openTestLiso({
  Uri? serverUrl,
  LocalStore? store,
  SecureKeyStore? keyStore,
  String deviceName = 'Test device',
  DevicePlatform platform = DevicePlatform.macos,
  PasskeyAuthenticator? passkeyAuthenticator,
  http.Client? httpClient,
}) => Liso.open(
  LisoConfig(
    store: store ?? MemoryLocalStore(),
    keyStore: keyStore ?? InMemorySecureKeyStore(),
    serverUrl: serverUrl,
    platform: platform,
    deviceName: deviceName,
    kdf: LisoKdfConfig.testing,
    packs: bundledPacks(),
    clientVersion: '2.1.0',
    passkeyAuthenticator: passkeyAuthenticator,
    httpClient: httpClient,
  ),
);

Future<AppPrefs> testPrefs([Map<String, Object> values = const {}]) async {
  SharedPreferences.setMockInitialValues({
    'server_mode': ServerMode.localOnly.name,
    // One-time UI that would cover or move the screen in every app test; the tests for them
    // set their own values.
    'whats_new_seen': '9999.0.0',
    'swipe_hint_shown': true,
    ...values,
  });
  return AppPrefs.load();
}

/// Provider overrides used by every app-level test. [opener] defaults to an SDK on one shared
/// in-memory store and key store, so a reopen (server mode change) sees the same data.
List<Override> testOverrides({
  required AppPrefs prefs,
  LisoOpener? opener,
  AppConfig config = testConfig,
  LocalStore? store,
  SecureKeyStore? keyStore,
  DevicePlatform platform = DevicePlatform.macos,
  PasskeyAuthenticator? passkeyAuthenticator,
}) {
  final s = store ?? MemoryLocalStore();
  final k = keyStore ?? InMemorySecureKeyStore();
  return [
    appConfigProvider.overrideWithValue(config),
    prefsProvider.overrideWithValue(prefs),
    packsProvider.overrideWithValue(bundledPacks()),
    // No network in tests: film.json is never fetched (the bundled copy is used).
    filmConfigFetchProvider.overrideWithValue((_) async => null),
    lisoOpenerProvider.overrideWithValue(
      opener ??
          (serverUrl) => openTestLiso(
            serverUrl: serverUrl,
            store: s,
            keyStore: k,
            platform: platform,
            passkeyAuthenticator: passkeyAuthenticator,
          ),
    ),
  ];
}
