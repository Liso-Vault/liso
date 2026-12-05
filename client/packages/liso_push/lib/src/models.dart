// SPDX-License-Identifier: AGPL-3.0-only
//
// Value types shared by every LisoPush implementation. Pushes are content-free wake-ups
// (plan A6): the payload is only `{t: "aa", id: "<approval_id>"}`, so nothing here ever holds
// vault data.

/// Notification permission as the OS reports it.
enum PushPermission {
  granted,
  denied,

  /// iOS/macOS provisional authorization (quiet delivery to Notification Center).
  provisional,

  /// Not asked yet (web: "default").
  notDetermined;

  /// Maps the platform strings (`granted`, `denied`, `provisional`, `notDetermined`, and the
  /// web's `default`) to a value. Anything unknown is [notDetermined].
  static PushPermission parse(Object? value) => switch (value) {
    'granted' || 'authorized' => PushPermission.granted,
    'denied' => PushPermission.denied,
    'provisional' || 'ephemeral' => PushPermission.provisional,
    _ => PushPermission.notDetermined,
  };

  /// True when notifications can be shown (granted or provisional).
  bool get allowed =>
      this == PushPermission.granted || this == PushPermission.provisional;
}

/// Push providers, as sent to the server in `PUT /v1/devices/:id/push`.
abstract final class PushProvider {
  static const apns = 'apns';
  static const fcm = 'fcm';
  static const unifiedPush = 'unifiedpush';
  static const webPush = 'webpush';

  static const all = {apns, fcm, unifiedPush, webPush};
}

/// RFC 8291 client keys of a Web Push or UnifiedPush subscription, base64url without padding.
class PushKeys {
  const PushKeys({required this.p256dh, required this.auth});

  final String p256dh;
  final String auth;

  static PushKeys? fromMap(Object? raw) {
    if (raw is! Map) return null;
    final p = raw['p256dh'];
    final a = raw['auth'];
    if (p is! String || a is! String || p.isEmpty || a.isEmpty) return null;
    return PushKeys(p256dh: p, auth: a);
  }

  Map<String, String> toJson() => {'p256dh': p256dh, 'auth': auth};

  @override
  bool operator ==(Object other) =>
      other is PushKeys && other.p256dh == p256dh && other.auth == auth;

  @override
  int get hashCode => Object.hash(p256dh, auth);
}

/// Where the server sends wake-ups for this device.
///
/// - `apns`: [token] (hex device token) and [env] (`prod` or `sandbox`).
/// - `fcm`: [token] (FCM registration token).
/// - `unifiedpush`: [endpoint] and, when the distributor supports encryption, [keys].
/// - `webpush`: [endpoint] and [keys].
class PushRegistration {
  const PushRegistration({
    required this.provider,
    this.token,
    this.endpoint,
    this.keys,
    this.env,
  });

  final String provider;
  final String? token;
  final String? endpoint;
  final PushKeys? keys;

  /// APNs only: `prod` or `sandbox`.
  final String? env;

  /// Parses a platform map. Returns null when the provider is unknown or the fields the
  /// provider needs are missing, so a half-filled registration never reaches the server.
  static PushRegistration? fromMap(Object? raw) {
    if (raw is! Map) return null;
    final provider = raw['provider'];
    if (provider is! String || !PushProvider.all.contains(provider)) {
      return null;
    }
    String? str(String k) {
      final v = raw[k];
      return v is String && v.isNotEmpty ? v : null;
    }

    final token = str('token');
    final endpoint = str('endpoint');
    final keys = PushKeys.fromMap(raw['keys']);
    var env = str('env');
    if (env != null && env != 'prod' && env != 'sandbox') env = null;
    switch (provider) {
      case PushProvider.apns:
        if (token == null) return null;
        env ??= 'prod';
      case PushProvider.fcm:
        if (token == null) return null;
      case PushProvider.unifiedPush:
        if (endpoint == null) return null;
      case PushProvider.webPush:
        if (endpoint == null || keys == null) return null;
    }
    return PushRegistration(
      provider: provider,
      token: token,
      endpoint: endpoint,
      keys: keys,
      env: provider == PushProvider.apns ? env : null,
    );
  }

  /// The body of `PUT /v1/devices/:id/push` (null fields left out).
  Map<String, Object> toJson() => {
    'provider': provider,
    'token': ?token,
    'endpoint': ?endpoint,
    'keys': ?keys?.toJson(),
    'env': ?env,
  };

  @override
  bool operator ==(Object other) =>
      other is PushRegistration &&
      other.provider == provider &&
      other.token == token &&
      other.endpoint == endpoint &&
      other.keys == keys &&
      other.env == env;

  @override
  int get hashCode => Object.hash(provider, token, endpoint, keys, env);

  @override
  String toString() => 'PushRegistration($provider)'; // never prints the token
}

/// A wake-up: `t` is the kind ([agentApproval] or [approvalClosed]), `id` the approval id.
class PushMessage {
  const PushMessage({required this.type, required this.id});

  /// `t`: [agentApproval], [approvalClosed], or a local type such as [desktopLocal].
  final String type;

  /// `id`: the approval id, checked against [_idPattern].
  final String id;

  static const agentApproval = 'aa';

  /// The approval was answered on another device, cancelled or expired: remove its
  /// notification and prompt. A silent push; never shown, never a tap.
  static const approvalClosed = 'ac';

  /// A notification the macOS desktop app posted itself for a request already on screen
  /// (lib/features/tray/system_notifier_darwin.dart). Never sent by the server.
  static const desktopLocal = 'al';

  // Approval ids are server-generated (UUID/ULID-like). Anything else is dropped, so a push
  // can never smuggle arbitrary text into a route or a notification tag.
  static final _idPattern = RegExp(r'^[A-Za-z0-9_.:\-]{1,128}$');
  static final _typePattern = RegExp(r'^[a-z0-9_]{1,16}$');

  bool get isAgentApproval => type == agentApproval;

  bool get isApprovalClosed => type == approvalClosed;

  /// Parses `{t, id}` from a platform map (values may arrive as any JSON scalar from FCM or
  /// APNs userInfo). Returns null for anything malformed.
  static PushMessage? tryParse(Object? raw) {
    if (raw is! Map) return null;
    final t = raw['t'];
    final id = raw['id'];
    if (t is! String || id is! String) return null;
    if (!_typePattern.hasMatch(t) || !_idPattern.hasMatch(id)) return null;
    return PushMessage(type: t, id: id);
  }

  Map<String, String> toJson() => {'t': type, 'id': id};

  @override
  bool operator ==(Object other) =>
      other is PushMessage && other.type == type && other.id == id;

  @override
  int get hashCode => Object.hash(type, id);

  @override
  String toString() => 'PushMessage($type, $id)';
}

/// Thrown by [LisoPush] calls that fail for a reason other than "unsupported".
class LisoPushException implements Exception {
  const LisoPushException(this.code, [this.message]);

  final String code;
  final String? message;

  @override
  String toString() => message == null
      ? 'LisoPushException($code)'
      : 'LisoPushException($code: $message)';
}
