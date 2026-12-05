// SPDX-License-Identifier: AGPL-3.0-only
//
// Web Push for the Liso web app (plan §6.5, Phase 7). The service worker is the app's
// web/push_sw.js: it shows a generic notification for every push (userVisibleOnly) and posts
// `{source: "liso-push", kind, t, id}` to open windows:
//   kind "message"       a push arrived
//   kind "opened"        the user clicked a notification and this window was focused
//   kind "subscription"  the browser rotated the subscription (pushsubscriptionchange)
// When no window was open, the worker opens `./?liso_push=<id>`, which initialMessage() reads.
//
// The VAPID public key comes from `--dart-define LISO_VAPID_PUBLIC_KEY` (base64url, the 65-byte
// uncompressed P-256 point). Without it push is unsupported.

import 'dart:async';
import 'dart:convert';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'dart:typed_data';

import 'package:web/web.dart' as web;

import '../liso_push.dart';

class WebLisoPush implements LisoPush {
  WebLisoPush({
    String vapidPublicKey = const String.fromEnvironment(
      'LISO_VAPID_PUBLIC_KEY',
    ),
    this.serviceWorkerPath = 'push_sw.js',
  }) : _vapid = vapidPublicKey.trim();

  final String _vapid;
  final String serviceWorkerPath;

  static const _launchParam = 'liso_push';

  final _registrations = StreamController<PushRegistration>.broadcast();
  final _messages = StreamController<PushMessage>.broadcast();
  final _opened = StreamController<PushMessage>.broadcast();
  bool _listening = false;
  bool _initialRead = false;

  bool get _hasApis {
    final g = globalContext;
    return g.has('Notification') &&
        g.has('PushManager') &&
        web.window.navigator.has('serviceWorker');
  }

  Uint8List? get _vapidBytes {
    if (_vapid.isEmpty) return null;
    try {
      final b = base64Url.decode(base64Url.normalize(_vapid));
      return b.length == 65 && b[0] == 4 ? b : null;
    } on FormatException {
      return null;
    }
  }

  void _listen() {
    if (_listening || !_hasApis) return;
    _listening = true;
    web.window.navigator.serviceWorker.addEventListener(
      'message',
      ((web.MessageEvent e) => _onWorkerMessage(e.data)).toJS,
    );
  }

  void _onWorkerMessage(JSAny? data) {
    final d = data.dartify();
    if (d is! Map || d['source'] != 'liso-push') return;
    switch (d['kind']) {
      case 'message':
        final m = PushMessage.tryParse(d);
        if (m != null) _messages.add(m);
      case 'opened':
        final m = PushMessage.tryParse(d);
        if (m != null) _opened.add(m);
      case 'subscription':
        unawaited(
          register().then((r) {
            if (r != null) _registrations.add(r);
          }, onError: (Object _) {}),
        );
    }
  }

  @override
  Future<bool> isSupported() async => _hasApis && _vapidBytes != null;

  @override
  Future<String?> providerName() async => PushProvider.webPush;

  @override
  Future<bool> openNotificationSettings() async => false;

  @override
  Future<PushPermission> requestPermission() async {
    if (!_hasApis) return PushPermission.denied;
    final r = await web.Notification.requestPermission().toDart;
    return PushPermission.parse(r.toDart);
  }

  @override
  Future<PushPermission> permission() async {
    if (!_hasApis) return PushPermission.denied;
    return PushPermission.parse(web.Notification.permission);
  }

  Future<web.ServiceWorkerRegistration> _worker() async {
    final sw = web.window.navigator.serviceWorker;
    await sw
        .register(serviceWorkerPath.toJS, web.RegistrationOptions(scope: './'))
        .toDart;
    return sw.ready.toDart;
  }

  static bool _sameBytes(Uint8List a, Uint8List b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  static String _b64(JSArrayBuffer? buf) => buf == null
      ? ''
      : base64Url.encode(buf.toDart.asUint8List()).replaceAll('=', '');

  @override
  Future<PushRegistration?> register() async {
    final key = _vapidBytes;
    if (!_hasApis || key == null) return null;
    _listen();
    if (web.Notification.permission != 'granted') return null;
    final reg = await _worker();
    var sub = await reg.pushManager.getSubscription().toDart;
    if (sub != null) {
      // A subscription made under another VAPID key can't receive our pushes.
      final current = sub.options.applicationServerKey?.toDart.asUint8List();
      if (current == null || !_sameBytes(current, key)) {
        await sub.unsubscribe().toDart;
        sub = null;
      }
    }
    sub ??= await reg.pushManager
        .subscribe(
          web.PushSubscriptionOptionsInit(
            userVisibleOnly: true,
            applicationServerKey: key.toJS,
          ),
        )
        .toDart;
    final p256dh = _b64(sub.getKey('p256dh'));
    final auth = _b64(sub.getKey('auth'));
    return PushRegistration.fromMap({
      'provider': PushProvider.webPush,
      'endpoint': sub.endpoint,
      'keys': {'p256dh': p256dh, 'auth': auth},
    });
  }

  @override
  Future<void> unregister() async {
    if (!_hasApis) return;
    final reg = await web.window.navigator.serviceWorker
        .getRegistration('./')
        .toDart;
    final sub = await reg?.pushManager.getSubscription().toDart;
    if (sub != null) await sub.unsubscribe().toDart;
  }

  @override
  Stream<PushRegistration> get registrationChanges {
    _listen();
    return _registrations.stream;
  }

  @override
  Stream<PushMessage> get messages {
    _listen();
    return _messages.stream;
  }

  @override
  Stream<PushMessage> get opened {
    _listen();
    return _opened.stream;
  }

  @override
  Future<PushMessage?> initialMessage() async {
    if (_initialRead) return null;
    _initialRead = true;
    final loc = web.window.location;
    final uri = Uri.tryParse(loc.href);
    final id = uri?.queryParameters[_launchParam];
    if (uri == null || id == null) return null;
    // Drop the parameter so a reload doesn't reopen the request.
    final q = Map.of(uri.queryParameters)..remove(_launchParam);
    final clean = uri.replace(queryParameters: q.isEmpty ? null : q);
    var href = clean.toString();
    if (q.isEmpty) href = href.replaceFirst('?', '');
    web.window.history.replaceState(null, '', href);
    return PushMessage.tryParse({'t': PushMessage.agentApproval, 'id': id});
  }

  @override
  Future<void> showLocal({
    required String id,
    required String title,
    required String body,
    String type = PushMessage.agentApproval,
    Duration? timeout,
  }) async {
    if (!_hasApis || web.Notification.permission != 'granted') return;
    if (PushMessage.tryParse({'t': PushMessage.agentApproval, 'id': id}) ==
        null) {
      throw const LisoPushException('bad-args', 'invalid approval id');
    }
    final reg = await _worker();
    await reg
        .showNotification(
          title,
          web.NotificationOptions(
            body: body,
            tag: id,
            icon: 'icons/Icon-192.png',
            data: {'t': PushMessage.agentApproval, 'id': id}.jsify(),
          ),
        )
        .toDart;
  }

  @override
  Future<void> cancelLocal(String id) async {
    if (!_hasApis) return;
    final reg = await web.window.navigator.serviceWorker
        .getRegistration('./')
        .toDart;
    if (reg == null) return;
    final list = await reg
        .getNotifications(web.GetNotificationOptions(tag: id))
        .toDart;
    for (final n in list.toDart) {
      n.close();
    }
  }

  @override
  Future<List<String>> deliveredApprovalIds() async {
    if (!_hasApis) return const [];
    final reg = await web.window.navigator.serviceWorker
        .getRegistration('./')
        .toDart;
    if (reg == null) return const [];
    final list = await reg.getNotifications().toDart;
    final ids = <String>{};
    for (final n in list.toDart) {
      final m = PushMessage.tryParse(n.data.dartify());
      if (m != null && m.isAgentApproval) ids.add(m.id);
    }
    return ids.toList();
  }
}
