// SPDX-License-Identifier: AGPL-3.0-only
//
// iOS, macOS and Android: the native side of packages/liso_push over the `liso/push` channel.
//
// Dart -> native:
//   isSupported -> bool
//   provider -> String?          the build's transport ("fcm", "unifiedpush"; Android only)
//   openSettings -> bool         opens this app's notification settings (Android only)
//   requestPermission / permission -> "granted" | "denied" | "provisional" | "notDetermined"
//   register {vapid?: String} -> {provider, token?, endpoint?, keys?{p256dh,auth}, env?}
//   unregister
//   initialMessage -> {t, id}? (cleared once read)
//   showLocal {id, title, body, t?, timeoutMs?}   t defaults to "aa" (iOS/macOS only);
//                                                 timeoutMs: Android auto-removal
//   cancelLocal {id}
//   listDelivered -> [String]   approval ids of shown agent-approval notifications
// Native -> Dart:
//   onMessage {t, id}       a wake-up arrived while the engine runs ("aa" waiting, "ac" closed;
//                           for "ac" the native side already removed the notification)
//   onOpened {t, id}        the user tapped a Liso notification
//   onToken {registration}  token refresh / new endpoint
// Errors: "unsupported" (register answers null), anything else becomes LisoPushException.

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../liso_push.dart';

class MethodChannelLisoPush implements LisoPush {
  MethodChannelLisoPush({
    MethodChannel? channel,
    String vapidPublicKey = const String.fromEnvironment(
      'LISO_VAPID_PUBLIC_KEY',
    ),
  }) : _ch = channel ?? const MethodChannel('liso/push'),
       _vapid = vapidPublicKey {
    _ch.setMethodCallHandler(_onNativeCall);
  }

  final MethodChannel _ch;

  /// Passed to UnifiedPush distributors that support VAPID; ignored by APNs and FCM.
  final String _vapid;

  final _registrations = StreamController<PushRegistration>.broadcast();
  final _messages = StreamController<PushMessage>.broadcast();
  late final StreamController<PushMessage> _opened =
      StreamController<PushMessage>.broadcast(onListen: _flushOpened);

  /// Taps that arrived before anyone listened to [opened] (e.g. during startup).
  final List<PushMessage> _pendingOpened = [];

  void _flushOpened() {
    final pending = List.of(_pendingOpened);
    _pendingOpened.clear();
    pending.forEach(_opened.add);
  }

  Future<Object?> _onNativeCall(MethodCall call) async {
    switch (call.method) {
      case 'onMessage':
        final m = PushMessage.tryParse(call.arguments);
        if (m != null) _messages.add(m);
      case 'onOpened':
        final m = PushMessage.tryParse(call.arguments);
        if (m == null) break;
        if (_opened.hasListener) {
          _opened.add(m);
        } else if (_pendingOpened.length < 16) {
          _pendingOpened.add(m);
        }
      case 'onToken':
        final r = PushRegistration.fromMap(call.arguments);
        if (r != null) _registrations.add(r);
      default:
        throw MissingPluginException('liso/push: ${call.method}');
    }
    return null;
  }

  Future<T?> _invoke<T>(String method, [Object? args]) async {
    try {
      return await _ch.invokeMethod<T>(method, args);
    } on MissingPluginException {
      return null;
    } on PlatformException catch (e) {
      if (e.code == 'unsupported') return null;
      throw LisoPushException(e.code, e.message);
    }
  }

  @override
  Future<bool> isSupported() async {
    try {
      return await _invoke<bool>('isSupported') ?? false;
    } on LisoPushException {
      return false;
    }
  }

  @override
  Future<String?> providerName() async {
    try {
      return await _invoke<String>('provider') ??
          switch (defaultTargetPlatform) {
            TargetPlatform.iOS || TargetPlatform.macOS => PushProvider.apns,
            _ => null,
          };
    } on LisoPushException {
      return null;
    }
  }

  @override
  Future<bool> openNotificationSettings() async {
    try {
      return await _invoke<bool>('openSettings') ?? false;
    } on LisoPushException {
      return false;
    }
  }

  @override
  Future<PushPermission> requestPermission() async =>
      PushPermission.parse(await _invoke<String>('requestPermission'));

  @override
  Future<PushPermission> permission() async =>
      PushPermission.parse(await _invoke<String>('permission'));

  @override
  Future<PushRegistration?> register() async {
    final raw = await _invoke<Object?>('register', {
      if (_vapid.isNotEmpty) 'vapid': _vapid,
    });
    return PushRegistration.fromMap(raw);
  }

  @override
  Future<void> unregister() => _invoke<void>('unregister');

  @override
  Stream<PushRegistration> get registrationChanges => _registrations.stream;

  @override
  Stream<PushMessage> get messages => _messages.stream;

  @override
  Stream<PushMessage> get opened => _opened.stream;

  @override
  Future<PushMessage?> initialMessage() async =>
      PushMessage.tryParse(await _invoke<Object?>('initialMessage'));

  @override
  Future<void> showLocal({
    required String id,
    required String title,
    required String body,
    String type = PushMessage.agentApproval,
    Duration? timeout,
  }) async {
    if (PushMessage.tryParse({'t': type, 'id': id}) == null) {
      throw const LisoPushException('bad-args', 'invalid approval id');
    }
    await _invoke<void>('showLocal', {
      'id': id,
      'title': title,
      'body': body,
      if (type != PushMessage.agentApproval) 't': type,
      if (timeout != null && timeout > Duration.zero)
        'timeoutMs': timeout.inMilliseconds,
    });
  }

  @override
  Future<void> cancelLocal(String id) =>
      _invoke<void>('cancelLocal', {'id': id});

  @override
  Future<List<String>> deliveredApprovalIds() async {
    try {
      final raw = await _invoke<List<Object?>>('listDelivered');
      return [
        for (final id in raw ?? const <Object?>[])
          if (id is String &&
              PushMessage.tryParse({
                    't': PushMessage.agentApproval,
                    'id': id,
                  }) !=
                  null)
            id,
      ];
    } on LisoPushException {
      return const [];
    }
  }
}
