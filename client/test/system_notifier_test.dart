// SPDX-License-Identifier: AGPL-3.0-only
// Desktop system notifications: macOS through liso_push (UNUserNotificationCenter) and Linux
// over the freedesktop Notifications D-Bus API, each against a fake; plus the recent-auth
// grace that agent approvals use after an unlock.
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:liso/core/recent_auth.dart';
import 'package:liso/features/tray/system_notifier.dart';
import 'package:liso/features/tray/system_notifier_darwin.dart';
import 'package:liso/features/tray/system_notifier_linux.dart';
import 'package:liso_push/liso_push.dart';

class _FakePush extends NoopLisoPush {
  _FakePush({this.perm = PushPermission.granted, this.afterRequest});

  PushPermission perm;
  final PushPermission? afterRequest;
  final log = <String>[];
  final openedCtl = StreamController<PushMessage>.broadcast();

  @override
  Future<PushPermission> permission() async => perm;

  @override
  Future<PushPermission> requestPermission() async {
    log.add('request');
    return perm = afterRequest ?? perm;
  }

  @override
  Stream<PushMessage> get opened => openedCtl.stream;

  @override
  Future<void> showLocal({
    required String id,
    required String title,
    required String body,
    String type = PushMessage.agentApproval,
    Duration? timeout,
  }) async {
    // The real plugin refuses ids outside the push id pattern.
    if (PushMessage.tryParse({'t': type, 'id': id}) == null) {
      throw const LisoPushException('bad-args');
    }
    log.add('show $type $id $title|$body');
  }

  @override
  Future<void> cancelLocal(String id) async => log.add('cancel $id');
}

class _FakeServer implements FreedesktopNotifications {
  final log = <String>[];
  final activatedCtl = StreamController<int>.broadcast();
  final closedCtl = StreamController<int>.broadcast();
  int _next = 40;
  bool fail = false;

  @override
  Future<int> notify({
    required int replacesId,
    required String summary,
    required String body,
  }) async {
    if (fail) throw StateError('org.freedesktop.DBus.Error.ServiceUnknown');
    final id = replacesId == 0 ? ++_next : replacesId;
    log.add('notify $replacesId->$id $summary|$body');
    return id;
  }

  @override
  Future<void> close(int id) async => log.add('close $id');

  @override
  Stream<int> get activated => activatedCtl.stream;

  @override
  Stream<int> get closed => closedCtl.stream;
}

void main() {
  test('the fallback notifier posts nothing and reports no taps', () async {
    const n = NoSystemNotifier();
    expect(n.isSupported, isFalse);
    expect(await n.show(tag: 'a', title: 't', body: 'b'), isFalse);
    expect(await n.taps.isEmpty, isTrue);
  });

  group('macOS (liso_push)', () {
    test('posts as a desktop notification with a safe id; remove cancels it', () async {
      final push = _FakePush();
      final n = DarwinSystemNotifier(push);
      expect(n.isSupported, isTrue);
      // Queue ids may hold characters the plugin refuses ("local:<anything>").
      expect(
        await n.show(tag: 'local:req 1/€', title: 'Claude Code', body: 'GitHub'),
        isTrue,
      );
      expect(push.log, ['show al liso-desktop-0 Claude Code|GitHub']);
      // Showing the same tag again replaces it (same id).
      await n.show(tag: 'local:req 1/€', title: 'Claude Code', body: 'GitLab');
      expect(push.log.last, 'show al liso-desktop-0 Claude Code|GitLab');
      await n.remove('local:req 1/€');
      expect(push.log.last, 'cancel liso-desktop-0');
      await n.remove('local:req 1/€'); // already gone: nothing
      expect(push.log.where((e) => e.startsWith('cancel')), hasLength(1));
      await n.dispose();
    });

    test('asks for permission on first use, and stops once denied', () async {
      final push = _FakePush(
        perm: PushPermission.notDetermined,
        afterRequest: PushPermission.denied,
      );
      final n = DarwinSystemNotifier(push);
      expect(await n.show(tag: 'local:1', title: 't', body: 'b'), isFalse);
      expect(await n.show(tag: 'local:2', title: 't', body: 'b'), isFalse);
      expect(push.log, ['request'], reason: 'asked once, nothing shown');
      await n.dispose();
    });

    test('taps on its own notifications map back to the tag; push taps are ignored', () async {
      final push = _FakePush();
      final n = DarwinSystemNotifier(push);
      final taps = <String>[];
      final sub = n.taps.listen(taps.add);
      await n.show(tag: 'remote:abc', title: 't', body: 'b');
      push.openedCtl
        ..add(const PushMessage(type: PushMessage.agentApproval, id: 'liso-desktop-0'))
        ..add(const PushMessage(type: PushMessage.desktopLocal, id: 'liso-desktop-0'))
        ..add(const PushMessage(type: PushMessage.desktopLocal, id: 'liso-desktop-9'));
      await pumpEventQueue();
      expect(taps, ['remote:abc']);
      await sub.cancel();
      await n.dispose();
    });
  });

  group('Linux (freedesktop Notifications)', () {
    test('notify, replace by tag, close, and escaped body markup', () async {
      final server = _FakeServer();
      final n = LinuxSystemNotifier(server);
      expect(n.isSupported, isTrue);
      expect(
        await n.show(tag: 'local:1', title: 'Claude Code', body: 'a <b>&c</b>'),
        isTrue,
      );
      expect(server.log, ['notify 0->41 Claude Code|a &lt;b&gt;&amp;c&lt;/b&gt;']);
      await n.show(tag: 'local:1', title: 'Claude Code', body: 'x');
      expect(server.log.last, 'notify 41->41 Claude Code|x');
      await n.remove('local:1');
      expect(server.log.last, 'close 41');
      await n.dispose();
    });

    test('a click (default action) reports the tag; closed ones are forgotten', () async {
      final server = _FakeServer();
      final n = LinuxSystemNotifier(server);
      final taps = <String>[];
      final sub = n.taps.listen(taps.add);
      await n.show(tag: 'local:1', title: 't', body: 'b');
      await n.show(tag: 'local:2', title: 't', body: 'b');
      server.activatedCtl
        ..add(42)
        ..add(7); // not ours
      await pumpEventQueue();
      expect(taps, ['local:2']);
      server.closedCtl.add(41); // dismissed by the user
      await pumpEventQueue();
      await n.remove('local:1');
      expect(server.log.where((e) => e.startsWith('close')), isEmpty);
      await sub.cancel();
      await n.dispose();
    });

    test('no notification server: answers false and turns itself off', () async {
      final server = _FakeServer()..fail = true;
      final n = LinuxSystemNotifier(server);
      expect(await n.show(tag: 'local:1', title: 't', body: 'b'), isFalse);
      expect(n.isSupported, isFalse);
      server.fail = false;
      expect(await n.show(tag: 'local:1', title: 't', body: 'b'), isFalse);
      expect(server.log, isEmpty);
      await n.dispose();
    });

    test('unavailable from the start: never calls the server', () async {
      final server = _FakeServer();
      final n = LinuxSystemNotifier(server, available: false);
      expect(n.isSupported, isFalse);
      expect(await n.show(tag: 'local:1', title: 't', body: 'b'), isFalse);
      expect(server.log, isEmpty);
      await n.dispose();
    });
  });

  group('RecentAuth', () {
    test('recent for less than the window, used up by consume', () {
      var now = DateTime(2026, 12, 4, 12);
      final r = RecentAuth(clock: () => now);
      expect(r.isWithin(approvalReauthGrace), isFalse);
      r.mark();
      now = now.add(const Duration(seconds: 9, milliseconds: 999));
      expect(r.isWithin(approvalReauthGrace), isTrue);
      expect(r.consumeWithin(approvalReauthGrace), isTrue);
      expect(r.consumeWithin(approvalReauthGrace), isFalse, reason: 'once');
      r.mark();
      now = now.add(approvalReauthGrace);
      expect(r.consumeWithin(approvalReauthGrace), isFalse, reason: '10 s is too old');
    });

    test('a clock that went backwards is not recent; clear forgets', () {
      var now = DateTime(2026, 12, 4, 12);
      final r = RecentAuth(clock: () => now)..mark();
      now = now.subtract(const Duration(seconds: 1));
      expect(r.isWithin(approvalReauthGrace), isFalse);
      now = now.add(const Duration(seconds: 2));
      expect(r.isWithin(approvalReauthGrace), isTrue);
      r.clear();
      expect(r.isWithin(approvalReauthGrace), isFalse);
      expect(r.lastAt, isNull);
    });
  });
}
