// SPDX-License-Identifier: AGPL-3.0-only
// Client for the hosted Liso Cloud v1 migration endpoints (/cloud/v1/legacy/*):
// Path 2 (v1 cloud restore) and Path 4 (v1 Pro / Gumroad carry-over).
// Only speaks HTTP to the configured server; never logs secrets, phrases or keys.
import 'dart:async';
import 'dart:convert';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;
import 'package:liso_legacy_v1/liso_legacy_v1.dart';
import 'package:liso_sdk/liso_sdk.dart';

import '../../core/file_io.dart';
import '../../state/providers.dart';

/// Error returned by the Liso Cloud legacy bridge HTTP endpoints or client preconditions.
class LegacyCloudException implements Exception {
  const LegacyCloudException({
    required this.code,
    required this.message,
    this.status,
  });

  final String code;
  final String message;
  final int? status;

  @override
  String toString() => message;
}

/// Response from `POST /cloud/v1/legacy/challenge`.
class LegacyChallenge {
  const LegacyChallenge({
    required this.address,
    required this.challenge,
    required this.expiresAt,
    required this.message,
  });

  factory LegacyChallenge.fromJson(Map<String, Object?> json) =>
      LegacyChallenge(
        address: _requireString(json, 'address'),
        challenge: _requireString(json, 'challenge'),
        expiresAt: _requireInt(json, 'expires_at'),
        message: _requireString(json, 'message'),
      );

  final String address;
  final String challenge;
  final int expiresAt;
  final String message;
}

/// One presigned object returned by `POST /cloud/v1/legacy/restore`.
class LegacyCloudObject {
  const LegacyCloudObject({
    required this.key,
    required this.size,
    required this.etag,
    required this.url,
    this.lastModified,
  });

  factory LegacyCloudObject.fromJson(Map<String, Object?> json) {
    final lm = json['last_modified'];
    return LegacyCloudObject(
      key: _requireString(json, 'key'),
      size: _optionalInt(json, 'size') ?? 0,
      etag: _optionalString(json, 'etag') ?? '',
      url: Uri.parse(_requireString(json, 'url')),
      lastModified: lm is String && lm.isNotEmpty
          ? DateTime.tryParse(lm)
          : null,
    );
  }

  final String key;
  final int size;
  final String etag;
  final Uri url;
  final DateTime? lastModified;

  String get displayName => key.split('/').last;

  LegacyStoredObject toStoredObject() => LegacyStoredObject(
    key: key,
    etag: etag,
    size: size,
    lastModified: lastModified,
  );
}

/// Response from `POST /cloud/v1/legacy/restore`.
class LegacyRestoreManifest {
  const LegacyRestoreManifest({
    required this.address,
    required this.expiresAt,
    required this.vault,
    required this.backups,
    required this.files,
    required this.filesTruncated,
  });

  factory LegacyRestoreManifest.fromJson(Map<String, Object?> json) {
    final vaultRaw = json['vault'];
    final backupsRaw = json['backups'];
    final filesRaw = json['files'];
    return LegacyRestoreManifest(
      address: _requireString(json, 'address'),
      expiresAt: _requireInt(json, 'expires_at'),
      vault: vaultRaw is Map<String, Object?>
          ? LegacyCloudObject.fromJson(vaultRaw)
          : null,
      backups: backupsRaw is List
          ? [
              for (final item in backupsRaw)
                if (item is Map<String, Object?>)
                  LegacyCloudObject.fromJson(item),
            ]
          : const [],
      files: filesRaw is List
          ? [
              for (final item in filesRaw)
                if (item is Map<String, Object?>)
                  LegacyCloudObject.fromJson(item),
            ]
          : const [],
      filesTruncated: json['files_truncated'] == true,
    );
  }

  final String address;
  final int expiresAt;
  final LegacyCloudObject? vault;
  final List<LegacyCloudObject> backups;
  final List<LegacyCloudObject> files;
  final bool filesTruncated;

  bool get hasAnyVault => vault != null || backups.isNotEmpty;

  /// Current `vault.liso` (when present) followed by newest backups.
  List<LegacyCloudObject> get vaultCandidates => [?vault, ...backups];
}

/// Response from `POST /cloud/v1/legacy/claim`.
class LegacyClaimResult {
  const LegacyClaimResult({
    required this.claimed,
    required this.alreadyClaimed,
    required this.plan,
    required this.source,
    this.expiresAt,
  });

  factory LegacyClaimResult.fromJson(Map<String, Object?> json) =>
      LegacyClaimResult(
        claimed: json['claimed'] == true,
        alreadyClaimed: json['already_claimed'] == true,
        plan: _requireString(json, 'plan'),
        source: _optionalString(json, 'source') ?? 'legacy',
        expiresAt: _optionalInt(json, 'expires_at'),
      );

  final bool claimed;
  final bool alreadyClaimed;
  final String plan;
  final String source;
  final int? expiresAt;
}

/// Summary of v1 attachment re-encryption & upload into v2.
class LegacyAttachmentMigrationResult {
  const LegacyAttachmentMigrationResult({
    required this.fileIds,
    required this.migrated,
    required this.skipped,
  });

  final Map<String, String> fileIds;
  final int migrated;
  final int skipped;
}

/// HTTP client for Liso Cloud's `/cloud/v1/legacy/*` endpoints (Paths 2 & 4).
class LegacyCloudService {
  LegacyCloudService({
    required this.baseUrl,
    this.api,
    http.Client? httpClient,
    this.useIsolate = true,
  }) : _http = httpClient ?? http.Client(),
       _ownsClient = httpClient == null;

  static const String challengePath = '/cloud/v1/legacy/challenge';
  static const String restorePath = '/cloud/v1/legacy/restore';
  static const String claimPath = '/cloud/v1/legacy/claim';

  final Uri baseUrl;
  final ApiClient? api;
  final http.Client _http;
  final bool _ownsClient;
  final bool useIsolate;

  Future<T> _runBackground<T>(FutureOr<T> Function() job) async {
    if (!useIsolate) return job();
    if (!kIsWeb) return Isolate.run(job);
    await Future<void>.delayed(const Duration(milliseconds: 32));
    return job();
  }

  bool get canClaimPro => api != null;

  void close() {
    if (_ownsClient) _http.close();
  }

  /// Normalizes whitespace in a user-entered v1 recovery phrase without logging it.
  static String normalizeMnemonic(String input) =>
      input.trim().split(RegExp(r'\s+')).join(' ');

  /// Step 1: requests a short-lived EIP-191 challenge for [address] and [purpose]
  /// (`'restore'` or `'claim'`).
  Future<LegacyChallenge> requestChallenge({
    required String address,
    required String purpose,
  }) async {
    final body = <String, Object?>{'address': address, 'purpose': purpose};
    if (purpose == 'claim') {
      final client = _requireApi();
      return LegacyChallenge.fromJson(
        await _runApi(
          () => client.extensionJson('POST', challengePath, body: body),
        ),
      );
    }
    return LegacyChallenge.fromJson(await _postJson(challengePath, body));
  }

  /// Path 2 (Step 1 + 2): proves ownership of the v1 wallet derived from [v1Mnemonic]
  /// and fetches the presigned Storj manifest for `vault.liso`, `Backups/*`, and `Files/*`.
  Future<LegacyRestoreManifest> fetchRestoreManifest(String v1Mnemonic) async {
    final normalized = normalizeMnemonic(v1Mnemonic);
    final derived = await _runBackground(() {
      final keys = LegacyV1Keys.fromMnemonic(normalized);
      try {
        return keys.address;
      } finally {
        keys.dispose();
      }
    });
    final challenge = await requestChallenge(
      address: derived,
      purpose: 'restore',
    );
    final signature = await _runBackground(() {
      final keys = LegacyV1Keys.fromMnemonic(normalized);
      try {
        return keys.signPersonalMessage(challenge.message);
      } finally {
        keys.dispose();
      }
    });
    final json = await _postJson(restorePath, {
      'address': challenge.address,
      'challenge': challenge.challenge,
      'signature': signature,
    });
    return LegacyRestoreManifest.fromJson(json);
  }

  /// Path 2 with an already-unlocked [LegacyV1Keys] (e.g. from a `.wallet.json` keystore).
  /// The caller remains responsible for calling `keys.dispose()`.
  Future<LegacyRestoreManifest> fetchRestoreManifestWithKeys(
    LegacyV1Keys keys,
  ) async {
    final challenge = await requestChallenge(
      address: keys.address,
      purpose: 'restore',
    );
    final signature = keys.signPersonalMessage(challenge.message);
    final json = await _postJson(restorePath, {
      'address': challenge.address,
      'challenge': challenge.challenge,
      'signature': signature,
    });
    return LegacyRestoreManifest.fromJson(json);
  }

  /// Downloads raw bytes from a presigned object URL returned by the restore manifest.
  Future<Uint8List> downloadObject(Uri url) async {
    final response = await _http.get(url);
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw LegacyCloudException(
        code: 'download_failed',
        message:
            'Could not download v1 cloud object (HTTP ${response.statusCode}).',
        status: response.statusCode,
      );
    }
    return response.bodyBytes;
  }

  /// Downloads a presigned `.liso` vault object and decrypts it using [v1Mnemonic].
  Future<LegacyVault> downloadAndDecryptVaultWithPhrase({
    required LegacyCloudObject object,
    required String v1Mnemonic,
  }) async {
    final bytes = await downloadObject(object.url);
    final normalized = normalizeMnemonic(v1Mnemonic);
    return _runBackground(
      () => const LegacyImporter().importLisoWithMnemonic(bytes, normalized),
    );
  }

  /// Downloads a presigned `.liso` vault object and decrypts it using [cipherKey].
  Future<LegacyVault> downloadAndDecryptVaultWithCipherKey({
    required LegacyCloudObject object,
    required Uint8List cipherKey,
  }) async {
    final bytes = await downloadObject(object.url);
    final keyCopy = Uint8List.fromList(cipherKey);
    return _runBackground(
      () => const LegacyImporter().importLisoBytes(bytes, cipherKey: keyCopy),
    );
  }

  /// Resolves v1 attachment ETags against [manifest.files], downloads and decrypts each
  /// attachment (handling pre-0.8.0 plaintext uploads), and re-encrypts/uploads it to v2.
  ///
  /// When the current v2 account does not have file-storage entitlement, attachments are
  /// skipped without failing the vault import (unresolved ETags stay in `legacy.attachment_refs`).
  Future<LegacyAttachmentMigrationResult> migrateAttachments({
    required Liso liso,
    required LegacyVault vault,
    required LegacyRestoreManifest manifest,
    required Uint8List cipherKey,
    String? vaultId,
    void Function(int done, int total)? onProgress,
  }) async {
    final refs = vault.attachmentRefs;
    if (refs.isEmpty || manifest.files.isEmpty) {
      return const LegacyAttachmentMigrationResult(
        fileIds: {},
        migrated: 0,
        skipped: 0,
      );
    }
    final byKey = <String, LegacyCloudObject>{
      for (final f in manifest.files) f.key: f,
    };
    final index = LegacyAttachmentIndex(
      manifest.files.map((f) => f.toStoredObject()),
    );
    final resolved = index.resolveAll(refs).resolved;
    if (resolved.isEmpty) {
      return const LegacyAttachmentMigrationResult(
        fileIds: {},
        migrated: 0,
        skipped: 0,
      );
    }

    final ent = await liso.entitlements();
    if (!ent.files) {
      return LegacyAttachmentMigrationResult(
        fileIds: const {},
        migrated: 0,
        skipped: resolved.length,
      );
    }

    final targetVaultId = vaultId ?? liso.personalVaultId;
    final keyCopy = Uint8List.fromList(cipherKey);
    final fileIds = <String, String>{};
    var migrated = 0;
    var skipped = 0;
    var done = 0;
    final total = resolved.length;

    for (final entry in resolved.entries) {
      final ref = entry.key;
      final stored = entry.value.first;
      final cloudObj = byKey[stored.key];
      if (cloudObj == null) {
        skipped++;
        done++;
        onProgress?.call(done, total);
        continue;
      }
      try {
        final encrypted = await downloadObject(cloudObj.url);
        final payload = await _runBackground(
          () => const LegacyImporter().decryptAttachment(encrypted, keyCopy),
        );
        final uploaded = await liso.files.upload(
          targetVaultId,
          payload.bytes,
          name: stored.originalName,
          mime: guessMime(stored.originalName),
        );
        fileIds[ref.etag] = uploaded.fileId;
        migrated++;
      } on Object {
        skipped++;
      }
      done++;
      onProgress?.call(done, total);
    }

    return LegacyAttachmentMigrationResult(
      fileIds: fileIds,
      migrated: migrated,
      skipped: skipped,
    );
  }

  /// Path 4: proves ownership of the v1 wallet derived from [v1Mnemonic] and claims any
  /// linked v1 Pro / Lifetime entitlement (RevenueCat or Gumroad) onto this Liso Cloud account.
  Future<LegacyClaimResult> claimProCarryOver({
    required String v1Mnemonic,
    String? gumroadLicenseKey,
  }) async {
    final client = _requireApi();
    final normalized = normalizeMnemonic(v1Mnemonic);
    final address = await _runBackground(() {
      final keys = LegacyV1Keys.fromMnemonic(normalized);
      try {
        return keys.address;
      } finally {
        keys.dispose();
      }
    });
    final challenge = await requestChallenge(
      address: address,
      purpose: 'claim',
    );
    final signature = await _runBackground(() {
      final keys = LegacyV1Keys.fromMnemonic(normalized);
      try {
        return keys.signPersonalMessage(challenge.message);
      } finally {
        keys.dispose();
      }
    });
    final trimmedKey = gumroadLicenseKey?.trim();
    final body = <String, Object?>{
      'address': challenge.address,
      'challenge': challenge.challenge,
      'signature': signature,
      if (trimmedKey != null && trimmedKey.isNotEmpty)
        'gumroad_license_key': trimmedKey,
    };
    return LegacyClaimResult.fromJson(
      await _runApi(() => client.extensionJson('POST', claimPath, body: body)),
    );
  }

  /// Path 4 with an already-unlocked [LegacyV1Keys].
  Future<LegacyClaimResult> claimProCarryOverWithKeys({
    required LegacyV1Keys keys,
    String? gumroadLicenseKey,
  }) async {
    final client = _requireApi();
    final challenge = await requestChallenge(
      address: keys.address,
      purpose: 'claim',
    );
    final signature = keys.signPersonalMessage(challenge.message);
    final trimmedKey = gumroadLicenseKey?.trim();
    final body = <String, Object?>{
      'address': challenge.address,
      'challenge': challenge.challenge,
      'signature': signature,
      if (trimmedKey != null && trimmedKey.isNotEmpty)
        'gumroad_license_key': trimmedKey,
    };
    return LegacyClaimResult.fromJson(
      await _runApi(() => client.extensionJson('POST', claimPath, body: body)),
    );
  }

  ApiClient _requireApi() {
    final client = api;
    if (client == null) {
      throw const LegacyCloudException(
        code: 'sign_in_required',
        message: 'Sign in to Liso Cloud to claim a v1 Pro carry-over.',
      );
    }
    return client;
  }

  Future<Map<String, Object?>> _runApi(
    Future<Map<String, Object?>> Function() call,
  ) async {
    try {
      return await call();
    } on LisoApiException catch (e) {
      throw LegacyCloudException(
        code: e.wireCode,
        message: e.message,
        status: e.status,
      );
    }
  }

  Future<Map<String, Object?>> _postJson(
    String path,
    Map<String, Object?> body,
  ) async {
    final uri = _resolve(path);
    final response = await _http.post(
      uri,
      headers: const {
        'Content-Type': 'application/json',
        'Accept': 'application/json',
      },
      body: jsonEncode(body),
    );
    Map<String, Object?>? decoded;
    if (response.bodyBytes.isNotEmpty) {
      try {
        final raw = jsonDecode(utf8.decode(response.bodyBytes));
        if (raw is Map<String, Object?>) decoded = raw;
      } on FormatException {
        decoded = null;
      }
    }
    if (response.statusCode < 200 || response.statusCode >= 300) {
      final err = decoded?['error'];
      if (err is Map<String, Object?>) {
        throw LegacyCloudException(
          code: _optionalString(err, 'code') ?? 'http_${response.statusCode}',
          message:
              _optionalString(err, 'message') ??
              'Request failed (HTTP ${response.statusCode}).',
          status: response.statusCode,
        );
      }
      throw LegacyCloudException(
        code: 'http_${response.statusCode}',
        message: 'Request failed (HTTP ${response.statusCode}).',
        status: response.statusCode,
      );
    }
    if (decoded == null) {
      throw const LegacyCloudException(
        code: 'invalid_response',
        message: 'Unexpected response from Liso Cloud.',
      );
    }
    return decoded;
  }

  Uri _resolve(String path) {
    final base = baseUrl.toString().replaceAll(RegExp(r'/+$'), '');
    return Uri.parse('$base$path');
  }
}

/// Provider for [LegacyCloudService], scoped to the current [Liso] engine and [AppConfig].
final legacyCloudServiceProvider = Provider.autoDispose<LegacyCloudService>((
  ref,
) {
  final liso = ref.watch(lisoOrNullProvider);
  final config = ref.watch(appConfigProvider);
  final api = liso?.api;
  final baseUrl = api?.serverUrl ?? Uri.parse(config.apiUrl);
  final service = LegacyCloudService(baseUrl: baseUrl, api: api);
  ref.onDispose(service.close);
  return service;
});

String _requireString(Map<String, Object?> json, String key) {
  final v = json[key];
  if (v is String && v.isNotEmpty) return v;
  throw LegacyCloudException(
    code: 'invalid_response',
    message: 'Missing "$key" in Liso Cloud response.',
  );
}

String? _optionalString(Map<String, Object?> json, String key) {
  final v = json[key];
  return v is String ? v : null;
}

int _requireInt(Map<String, Object?> json, String key) {
  final v = json[key];
  if (v is int) return v;
  if (v is num) return v.toInt();
  throw LegacyCloudException(
    code: 'invalid_response',
    message: 'Missing "$key" in Liso Cloud response.',
  );
}

int? _optionalInt(Map<String, Object?> json, String key) {
  final v = json[key];
  if (v is int) return v;
  if (v is num) return v.toInt();
  return null;
}
