// SPDX-License-Identifier: AGPL-3.0-only
// macOS system notifications through packages/liso_push (UNUserNotificationCenter). The
// desktop app's own notifications carry `t: "al"` ([PushMessage.desktopLocal]), so the remote
// approval flow, which listens to the same plugin for `t: "aa"` wake-ups, ignores their taps.
import 'dart:async';

import 'package:liso_push/liso_push.dart';

import 'system_notifier.dart';

class DarwinSystemNotifier implements SystemNotifier {
  DarwinSystemNotifier(this._push) {
    _sub = _push.opened.listen(_onOpened, onError: (Object _) {});
  }

  final LisoPush _push;
  StreamSubscription<PushMessage>? _sub;
  final _taps = StreamController<String>.broadcast();

  /// Tag -> notification id. Tags (queue ids such as `local:<request id>`) may hold characters
  /// the plugin refuses, so each gets a plain id.
  final Map<String, String> _ids = {};
  int _next = 0;

  /// Set once permission is known to be refused (the user can change it in System Settings;
  /// asked again on the next launch).
  bool _denied = false;

  @override
  bool get isSupported => true;

  @override
  Future<bool> show({
    required String tag,
    required String title,
    required String body,
  }) async {
    if (_denied) return false;
    try {
      var perm = await _push.permission();
      // Asked when the first agent request arrives with the window hidden, never at launch.
      if (perm == PushPermission.notDetermined) {
        perm = await _push.requestPermission();
      }
      if (!perm.allowed) {
        _denied = perm == PushPermission.denied;
        return false;
      }
      final id = _ids[tag] ??= 'liso-desktop-${_next++}';
      await _push.showLocal(
        id: id,
        title: title,
        body: body,
        type: PushMessage.desktopLocal,
      );
      return true;
    } on Object {
      return false;
    }
  }

  @override
  Future<void> remove(String tag) async {
    final id = _ids.remove(tag);
    if (id == null) return;
    try {
      await _push.cancelLocal(id);
    } on Object {
      // already gone
    }
  }

  @override
  Stream<String> get taps => _taps.stream;

  void _onOpened(PushMessage m) {
    if (m.type != PushMessage.desktopLocal) return;
    for (final e in _ids.entries) {
      if (e.value == m.id) {
        _taps.add(e.key);
        return;
      }
    }
  }

  /// Tests only: the app keeps one notifier for its lifetime.
  Future<void> dispose() async {
    await _sub?.cancel();
    await _taps.close();
  }
}
