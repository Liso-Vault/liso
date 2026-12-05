// SPDX-License-Identifier: AGPL-3.0-only
// Linux system notifications over the freedesktop Notifications D-Bus API
// (org.freedesktop.Notifications, Desktop Notifications Specification 1.2) with the `dbus`
// package (MPL-2.0, already in the Linux build through file_picker). Without a session bus or
// a notification server, show() answers false and the notifier turns itself off.
import 'dart:async';
import 'dart:io' show Platform;

import 'package:dbus/dbus.dart';

import 'system_notifier.dart';

/// The calls the notifier needs from a notification server. Tests pass a fake.
abstract interface class FreedesktopNotifications {
  /// `Notify`: posts, or replaces [replacesId] when it is not 0. Returns the server's id.
  Future<int> notify({
    required int replacesId,
    required String summary,
    required String body,
  });

  /// `CloseNotification`.
  Future<void> close(int id);

  /// Ids from `ActionInvoked` with the `default` action (the user clicked the notification).
  Stream<int> get activated;

  /// Ids from `NotificationClosed` (expired, dismissed, or closed by us).
  Stream<int> get closed;
}

class LinuxSystemNotifier implements SystemNotifier {
  LinuxSystemNotifier(this._server, {bool available = true})
    : _available = available {
    if (!available) return;
    _subs
      ..add(_server.activated.listen(_onActivated, onError: (Object _) {}))
      ..add(_server.closed.listen(_onClosed, onError: (Object _) {}));
  }

  final FreedesktopNotifications _server;
  bool _available;
  final List<StreamSubscription<int>> _subs = [];
  final _taps = StreamController<String>.broadcast();

  /// Tag -> the server's notification id.
  final Map<String, int> _ids = {};

  @override
  bool get isSupported => _available;

  @override
  Future<bool> show({
    required String tag,
    required String title,
    required String body,
  }) async {
    if (!_available) return false;
    try {
      final id = await _server.notify(
        replacesId: _ids[tag] ?? 0,
        summary: title,
        body: _escapeMarkup(body),
      );
      _ids[tag] = id;
      return true;
    } on Object {
      // No notification server on the bus (or no bus): stay quiet from now on.
      _available = false;
      return false;
    }
  }

  @override
  Future<void> remove(String tag) async {
    final id = _ids.remove(tag);
    if (id == null || !_available) return;
    try {
      await _server.close(id);
    } on Object {
      // already gone
    }
  }

  @override
  Stream<String> get taps => _taps.stream;

  String? _tagOf(int id) {
    for (final e in _ids.entries) {
      if (e.value == id) return e.key;
    }
    return null;
  }

  void _onActivated(int id) {
    final tag = _tagOf(id);
    if (tag != null) _taps.add(tag);
  }

  void _onClosed(int id) {
    final tag = _tagOf(id);
    if (tag != null) _ids.remove(tag);
  }

  /// Servers that support body markup read `<`, `>` and `&` as markup (spec "Markup"); the
  /// body holds agent-supplied text, so it is escaped.
  static String _escapeMarkup(String s) => s
      .replaceAll('&', '&amp;')
      .replaceAll('<', '&lt;')
      .replaceAll('>', '&gt;');

  /// Tests only: the app keeps one notifier for its lifetime.
  Future<void> dispose() async {
    for (final s in _subs) {
      await s.cancel();
    }
    await _taps.close();
  }
}

/// The notifier for this Linux session: D-Bus when a session bus is configured, else off.
SystemNotifier createLinuxNotifier() {
  final env = Platform.environment;
  final hasBus =
      (env['DBUS_SESSION_BUS_ADDRESS'] ?? '').isNotEmpty ||
      (env['XDG_RUNTIME_DIR'] ?? '').isNotEmpty;
  if (!hasBus) return const NoSystemNotifier();
  return LinuxSystemNotifier(DBusFreedesktopNotifications());
}

/// [FreedesktopNotifications] on the session bus. Connects lazily on first use.
class DBusFreedesktopNotifications implements FreedesktopNotifications {
  static const _iface = 'org.freedesktop.Notifications';

  DBusClient? _client;
  DBusRemoteObject? _object;
  final _activated = StreamController<int>.broadcast();
  final _closed = StreamController<int>.broadcast();

  DBusRemoteObject _obj() {
    final o = _object;
    if (o != null) return o;
    final client = _client = DBusClient.session();
    final obj = _object = DBusRemoteObject(
      client,
      name: _iface,
      path: DBusObjectPath('/org/freedesktop/Notifications'),
    );
    DBusRemoteObjectSignalStream(
      object: obj,
      interface: _iface,
      name: 'ActionInvoked',
      signature: DBusSignature('us'),
    ).listen((s) {
      if (s.values[1].asString() == 'default') {
        _activated.add(s.values[0].asUint32());
      }
    }, onError: (Object _) {});
    DBusRemoteObjectSignalStream(
      object: obj,
      interface: _iface,
      name: 'NotificationClosed',
      signature: DBusSignature('uu'),
    ).listen((s) => _closed.add(s.values[0].asUint32()), onError: (Object _) {});
    return obj;
  }

  @override
  Future<int> notify({
    required int replacesId,
    required String summary,
    required String body,
  }) async {
    final r = await _obj().callMethod(
      _iface,
      'Notify',
      [
        const DBusString('Liso'), // app_name
        DBusUint32(replacesId),
        const DBusString('com.liso.app'), // app_icon (the installed icon name)
        DBusString(summary),
        DBusString(body),
        // The "default" action is what a click on the notification invokes; most servers
        // draw no button for it, so its label is never shown.
        DBusArray.string(const ['default', 'Liso']),
        DBusDict.stringVariant({
          'desktop-entry': const DBusString('com.liso.app'),
          'urgency': const DBusByte(1), // normal
          'category': const DBusString('im.received'),
        }),
        const DBusInt32(-1), // the server's default timeout
      ],
      replySignature: DBusSignature('u'),
    );
    return r.values.first.asUint32();
  }

  @override
  Future<void> close(int id) async {
    await _obj().callMethod(
      _iface,
      'CloseNotification',
      [DBusUint32(id)],
      replySignature: DBusSignature(''),
    );
  }

  @override
  Stream<int> get activated => _activated.stream;

  @override
  Stream<int> get closed => _closed.stream;

  Future<void> dispose() async {
    await _client?.close();
  }
}
