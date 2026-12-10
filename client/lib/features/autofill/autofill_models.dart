// SPDX-License-Identifier: AGPL-3.0-only
import 'package:liso_contracts/liso_contracts.dart';
import 'package:liso_packs/liso_packs.dart';
import 'package:liso_sdk/liso_sdk.dart';

/// A passkey entry projected from an unlocked [VaultItem] containing an [ItemFieldPasskey]
/// for native OS Credential Provider / AutoFill (Android 14+ CredentialProviderService,
/// iOS 17+ / macOS 14+ ASPasskeyCredentialIdentity).
class AutofillPasskey {
  const AutofillPasskey({
    required this.id,
    required this.vaultId,
    required this.itemId,
    required this.title,
    required this.rpId,
    required this.userName,
    required this.userHandle,
    required this.credentialId,
    required this.privateKey,
    this.rpName,
    this.userDisplayName,
    this.algorithm = -7,
    this.signCount = 0,
  });

  final String id;
  final String vaultId;
  final String itemId;
  final String title;
  final String rpId;
  final String? rpName;
  final String userName;
  final String? userDisplayName;
  final String userHandle;
  final String credentialId;
  final String privateKey;
  final int algorithm;
  final int signCount;

  Map<String, Object?> toMap() => {
    'id': id,
    'vaultId': vaultId,
    'itemId': itemId,
    'title': title,
    'rpId': rpId,
    if (rpName != null && rpName!.isNotEmpty) 'rpName': rpName,
    'userName': userName,
    if (userDisplayName != null && userDisplayName!.isNotEmpty)
      'userDisplayName': userDisplayName,
    'userHandle': userHandle,
    'credentialId': credentialId,
    'privateKey': privateKey,
    'algorithm': algorithm,
    'signCount': signCount,
  };

  factory AutofillPasskey.fromMap(Map<Object?, Object?> map) => AutofillPasskey(
    id: map['id'] as String? ?? '',
    vaultId: map['vaultId'] as String? ?? '',
    itemId: map['itemId'] as String? ?? '',
    title: map['title'] as String? ?? '',
    rpId: map['rpId'] as String? ?? '',
    rpName: map['rpName'] as String?,
    userName: map['userName'] as String? ?? '',
    userDisplayName: map['userDisplayName'] as String?,
    userHandle: map['userHandle'] as String? ?? '',
    credentialId: map['credentialId'] as String? ?? '',
    privateKey: map['privateKey'] as String? ?? '',
    algorithm: (map['algorithm'] as num?)?.toInt() ?? -7,
    signCount: (map['signCount'] as num?)?.toInt() ?? 0,
  );
}

/// Projects unlocked [VaultItem]s containing [ItemFieldPasskey] fields into [AutofillPasskey]s.
List<AutofillPasskey> extractAutofillPasskeys(List<VaultItem> items) {
  final out = <AutofillPasskey>[];
  for (final vi in items) {
    final item = vi.item;
    for (final f in item.fields) {
      if (f is! ItemFieldPasskey) continue;
      final pk = f.value;
      if (pk == null || pk.rpId.isEmpty || pk.credentialId.isEmpty) continue;
      out.add(
        AutofillPasskey(
          id: '${vi.vaultId}:${item.id}:${f.id}',
          vaultId: vi.vaultId,
          itemId: item.id,
          title: item.title.isEmpty ? pk.rpId : item.title,
          rpId: pk.rpId.toLowerCase(),
          rpName: pk.rpName,
          userName: pk.userName,
          userDisplayName: pk.userDisplayName,
          userHandle: pk.userHandle,
          credentialId: pk.credentialId,
          privateKey: pk.privateKey,
          algorithm: pk.algorithm,
          signCount: pk.signCount,
        ),
      );
    }
  }
  return out;
}

/// A credential entry projected from an unlocked [VaultItem] for native OS AutoFill
/// (Android AutofillService / iOS ASCredentialIdentityStore).
class AutofillCredential {
  const AutofillCredential({
    required this.id,
    required this.vaultId,
    required this.itemId,
    required this.title,
    required this.username,
    required this.password,
    this.urls = const [],
    this.domains = const [],
    this.packageNames = const [],
    this.totpSecret,
    this.updatedAtMs = 0,
  });

  final String id;
  final String vaultId;
  final String itemId;
  final String title;
  final String username;
  final String password;
  final List<String> urls;
  final List<String> domains;
  final List<String> packageNames;
  final String? totpSecret;
  final int updatedAtMs;

  Map<String, Object?> toMap() => {
    'id': id,
    'vaultId': vaultId,
    'itemId': itemId,
    'title': title,
    'username': username,
    'password': password,
    'urls': urls,
    'domains': domains,
    'packageNames': packageNames,
    if (totpSecret != null && totpSecret!.isNotEmpty) 'totpSecret': totpSecret,
    'updatedAtMs': updatedAtMs,
  };

  factory AutofillCredential.fromMap(Map<Object?, Object?> map) =>
      AutofillCredential(
        id: map['id'] as String? ?? '',
        vaultId: map['vaultId'] as String? ?? '',
        itemId: map['itemId'] as String? ?? '',
        title: map['title'] as String? ?? '',
        username: map['username'] as String? ?? '',
        password: map['password'] as String? ?? '',
        urls: ((map['urls'] as List?) ?? const []).cast<String>(),
        domains: ((map['domains'] as List?) ?? const []).cast<String>(),
        packageNames: ((map['packageNames'] as List?) ?? const [])
            .cast<String>(),
        totpSecret: map['totpSecret'] as String?,
        updatedAtMs: (map['updatedAtMs'] as num?)?.toInt() ?? 0,
      );
}

/// A login or passkey captured by the OS AutoFill / Credential Manager flow waiting to be
/// persisted into the user's vault once unlocked.
class AutofillPendingSave {
  const AutofillPendingSave({
    this.id = '',
    this.kind = 'password',
    required this.title,
    required this.username,
    required this.password,
    this.domain,
    this.packageName,
    this.rpId,
    this.rpName,
    this.credentialId,
    this.userHandle,
    this.userDisplayName,
    this.privateKey,
    this.algorithm = -7,
    this.signCount = 0,
    this.createdAtMs = 0,
    this.saveAsNew = false,
    this.domainVerified = true,
  });

  /// Native queue id; acknowledged once the save is in the vault or dismissed.
  final String id;
  final String kind;
  final String title;
  final String username;
  final String password;
  final String? domain;
  final String? packageName;
  final String? rpId;
  final String? rpName;
  final String? credentialId;
  final String? userHandle;
  final String? userDisplayName;
  final String? privateKey;
  final int algorithm;
  final int signCount;
  final int createdAtMs;

  /// The user chose "Save as New Login" in the iOS save sheet: create a login even when one
  /// with the same site and username exists, instead of updating its password.
  final bool saveAsNew;

  /// False when an Android app Liso can't verify claimed [domain]; such a save always becomes
  /// a new login and never changes an existing one.
  final bool domainVerified;

  bool get isPasskey => kind == 'passkey';

  factory AutofillPendingSave.fromMap(Map<Object?, Object?> map) {
    final kind = (map['kind'] as String?) ?? 'password';
    final rpId = map['rpId'] as String?;
    return AutofillPendingSave(
      id: (map['id'] as String?) ?? '',
      kind: kind,
      title:
          (map['title'] as String?) ?? (map['rpName'] as String?) ?? rpId ?? '',
      username:
          (map['username'] as String?) ?? (map['userName'] as String?) ?? '',
      password: map['password'] as String? ?? '',
      domain: (map['domain'] as String?) ?? rpId,
      packageName: map['packageName'] as String?,
      rpId: rpId,
      rpName: map['rpName'] as String?,
      credentialId: map['credentialId'] as String?,
      userHandle: map['userHandle'] as String?,
      userDisplayName: map['userDisplayName'] as String?,
      privateKey: map['privateKey'] as String?,
      algorithm: (map['algorithm'] as num?)?.toInt() ?? -7,
      signCount: (map['signCount'] as num?)?.toInt() ?? 0,
      createdAtMs: (map['createdAtMs'] as num?)?.toInt() ?? 0,
      saveAsNew: map['saveAsNew'] == true,
      domainVerified: map['domainVerified'] as bool? ?? true,
    );
  }
}

/// Current state of native AutoFill on this device.
class AutofillStatus {
  const AutofillStatus({
    this.supported = false,
    this.enabled = false,
    this.credentialCount = 0,
    this.lastSyncedAt,
    this.pendingSaves = const [],
  });

  final bool supported;
  final bool enabled;
  final int credentialCount;
  final DateTime? lastSyncedAt;
  final List<AutofillPendingSave> pendingSaves;

  AutofillStatus copyWith({
    bool? supported,
    bool? enabled,
    int? credentialCount,
    DateTime? lastSyncedAt,
    bool clearLastSyncedAt = false,
    List<AutofillPendingSave>? pendingSaves,
  }) => AutofillStatus(
    supported: supported ?? this.supported,
    enabled: enabled ?? this.enabled,
    credentialCount: credentialCount ?? this.credentialCount,
    lastSyncedAt: clearLastSyncedAt
        ? null
        : (lastSyncedAt ?? this.lastSyncedAt),
    pendingSaves: pendingSaves ?? this.pendingSaves,
  );
}

/// Extracts normalized hostname from a URL or bare host string. Returns null for app URIs
/// (`androidapp://`, `iosapp://`; handled by [extractAppId]) or invalid values.
String? normalizeAutofillDomain(String raw) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty) return null;
  final lower = trimmed.toLowerCase();
  if (lower.startsWith('androidapp://') || lower.startsWith('iosapp://')) {
    return null;
  }
  final withScheme = trimmed.contains('://') ? trimmed : 'https://$trimmed';
  final uri = Uri.tryParse(withScheme);
  if (uri == null || uri.host.isEmpty) return null;
  var host = uri.host.toLowerCase();
  if (host.startsWith('www.')) host = host.substring(4);
  if (!host.contains('.')) return null;
  return host;
}

/// Extracts an Android package name from `androidapp://<pkg>` URLs.
String? extractAndroidPackage(String raw) => _appIdAfter(raw, 'androidapp://');

/// The app a URL names: an Android package (`androidapp://<pkg>`) or an Apple App ID
/// (`iosapp://<TEAMID.bundle.id>`, as iOS 26.2 reports apps without a website). Null for
/// website URLs.
String? extractAppId(String raw) =>
    _appIdAfter(raw, 'androidapp://') ?? _appIdAfter(raw, 'iosapp://');

String? _appIdAfter(String raw, String scheme) {
  final trimmed = raw.trim();
  if (!trimmed.toLowerCase().startsWith(scheme)) return null;
  final id = trimmed.substring(scheme.length).split('/').first.trim();
  return id.isEmpty ? null : id;
}

final RegExp _appleAppId = RegExp(r'^[A-Z0-9]{10}\.[A-Za-z0-9.-]+$');

/// True for an Apple App ID (`ABCDE12345.com.example.app`), as opposed to an Android package.
bool isAppleAppId(String id) => _appleAppId.hasMatch(id.trim());

/// The URL that stores the app [appId] on a login: `iosapp://` for Apple App IDs,
/// `androidapp://` for Android packages.
String appIdUrl(String appId) => isAppleAppId(appId)
    ? 'iosapp://${appId.trim()}'
    : 'androidapp://${appId.trim()}';

/// Projects unlocked [VaultItem]s into [AutofillCredential]s using pack template autofill
/// roles (`username`, `email`, `password`, `url`, `totp`) with safe fallbacks to field IDs
/// and types.
List<AutofillCredential> extractAutofillCredentials(
  List<VaultItem> items,
  PackRegistry packs,
) {
  final out = <AutofillCredential>[];
  for (final vi in items) {
    final item = vi.item;
    final template = packs.template(item.template.templateId);
    final roleByKey = <String, String>{};
    if (template != null) {
      for (final tf in template.fields) {
        if (tf.key != null && tf.autofill != null) {
          roleByKey[tf.key!] = tf.autofill!;
        }
      }
    }

    String username = '';
    String email = '';
    String password = '';
    String? totpSecret;
    final urls = <String>[];
    final domains = <String>{};
    final packages = <String>{...item.appIds};

    for (final u in item.urls) {
      final val = u.url.trim();
      if (val.isEmpty) continue;
      urls.add(val);
      final pkg = extractAppId(val);
      if (pkg != null) {
        packages.add(pkg);
      } else {
        final d = normalizeAutofillDomain(val);
        if (d != null) domains.add(d);
      }
    }

    for (final f in item.fields) {
      final json = f.toJson();
      final type = json['type'] as String? ?? '';
      final id = json['id'] as String? ?? '';
      final role = roleByKey[id];
      final rawVal = json['value'];

      if (type == 'totp' || role == 'totp') {
        if (rawVal is Map) {
          final secret = rawVal['secret'] as String?;
          if (secret != null && secret.isNotEmpty) totpSecret ??= secret;
        } else if (rawVal is String && rawVal.isNotEmpty) {
          totpSecret ??= rawVal;
        }
        continue;
      }

      if (rawVal is! String) continue;
      final val = rawVal.trim();
      if (val.isEmpty) continue;

      if (role == 'username' ||
          id == 'username' ||
          (username.isEmpty && id == 'user')) {
        if (username.isEmpty) username = val;
      } else if (role == 'email' || type == 'email' || id == 'email') {
        if (email.isEmpty) email = val;
      } else if (role == 'password' || type == 'password' || id == 'password') {
        if (password.isEmpty) password = rawVal;
      } else if (role == 'url' || type == 'url' || id == 'url') {
        urls.add(val);
        final pkg = extractAppId(val);
        if (pkg != null) {
          packages.add(pkg);
        } else {
          final d = normalizeAutofillDomain(val);
          if (d != null) domains.add(d);
        }
      }
    }

    final effectiveUser = username.isNotEmpty ? username : email;
    if (effectiveUser.isEmpty && password.isEmpty) continue;

    out.add(
      AutofillCredential(
        id: '${vi.vaultId}:${item.id}',
        vaultId: vi.vaultId,
        itemId: item.id,
        title: item.title.isEmpty ? effectiveUser : item.title,
        username: effectiveUser,
        password: password,
        urls: urls,
        domains: domains.toList()..sort(),
        packageNames: packages.toList()..sort(),
        totpSecret: totpSecret,
        updatedAtMs: item.updatedAt,
      ),
    );
  }
  return out;
}

/// Returns credentials matching [domain] or [packageName], ordered with exact matches first.
List<AutofillCredential> matchCredentialsForTarget(
  List<AutofillCredential> credentials, {
  String? domain,
  String? packageName,
}) {
  final targetDomain = domain == null ? null : normalizeAutofillDomain(domain);
  final targetPkg = packageName?.trim();
  if (targetDomain == null && (targetPkg == null || targetPkg.isEmpty)) {
    return credentials;
  }

  final exact = <AutofillCredential>[];
  final subdomain = <AutofillCredential>[];

  for (final c in credentials) {
    if (targetPkg != null &&
        targetPkg.isNotEmpty &&
        c.packageNames.contains(targetPkg)) {
      exact.add(c);
      continue;
    }
    if (targetDomain == null) continue;
    if (c.domains.contains(targetDomain)) {
      exact.add(c);
      continue;
    }
    final targetSite = Psl.registrableDomain(targetDomain);
    final isSub = c.domains.any((d) {
      if (targetDomain.endsWith('.$d') || d.endsWith('.$targetDomain')) {
        return true;
      }
      final credSite = Psl.registrableDomain(d);
      return targetSite != null && credSite != null && credSite == targetSite;
    });
    if (isSub) subdomain.add(c);
  }
  return [...exact, ...subdomain];
}
