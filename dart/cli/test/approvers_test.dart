// SPDX-License-Identifier: Apache-2.0
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:liso_cli/liso_cli.dart';
import 'package:liso_crypto/liso_crypto.dart' as cr;
import 'package:test/test.dart';

import 'support.dart';

ApprovalRequest _req({String title = 'Prod DB'}) => ApprovalRequest(
  action: ApprovalAction.read,
  tool: 'get_secret',
  profile: 'default',
  clientName: 'test-client',
  itemId: 'item-1',
  itemTitle: title,
  vaultName: 'Personal',
  field: 'Password',
  reason: 'deploy',
);

void main() {
  group('desktop app IPC client', () {
    late Directory dir;
    late String sock;
    late Uint8List key;
    ServerSocket? server;

    setUpAll(cr.ready);
    setUp(() async {
      // short path: Unix socket paths are limited to ~104 bytes on macOS
      dir = await Directory('/tmp').createTemp('lisoipc');
      Process.runSync('chmod', ['700', dir.path]);
      sock = '${dir.path}/a.sock';
      key = cr.randomBytes(32);
    });
    tearDown(() async {
      await server?.close();
      server = null;
      await dir.delete(recursive: true);
    });

    Future<void> serve(FutureOr<String?> Function(Map<String, Object?> req) answer) async {
      server = await ServerSocket.bind(InternetAddress(sock, type: InternetAddressType.unix), 0);
      Process.runSync('chmod', ['600', sock]);
      server!.listen((s) async {
        final line = await s.cast<List<int>>().transform(utf8.decoder).transform(const LineSplitter()).first;
        final reply = await answer(jsonDecode(line) as Map<String, Object?>);
        if (reply != null) {
          s.write('$reply\n');
          await s.flush();
        }
        await s.close();
      });
    }

    /// What a paired desktop app answers.
    String answer(Map<String, Object?> r, String decision, {int grant = 0, Uint8List? macKey, String? nonce}) {
      final n = nonce ?? r['nonce']! as String;
      final mac = cr.hmacSha256(macKey ?? key, approvalResponseMacInput(r['request_id']! as String, n, decision, grant));
      return jsonEncode({
        'v': 1,
        'type': 'liso.approval.response',
        'request_id': r['request_id'],
        'nonce': n,
        'decision': decision,
        'grant_seconds': grant,
        'mac': cr.toBase64Url(mac),
      });
    }

    test('no socket: unavailable, so the chain moves on', () async {
      final ipc = DesktopIpcApprover(socketPath: sock, pairingKey: key);
      expect(await ipc.isAvailable(), isFalse);
      final next = FakeApprover();
      final d = await ApprovalRace([ipc, next]).approve(_req());
      expect(d.approved, isTrue);
      expect(d.approver, 'fake');
    }, skip: Platform.isWindows);

    test('not linked (no pairing key): unavailable even with a listening socket', () async {
      await serve((r) => answer(r, 'approve'));
      expect(await DesktopIpcApprover(socketPath: sock, pairingKey: null).isAvailable(), isFalse);
    }, skip: Platform.isWindows);

    test('approve and deny with request id, nonce and MAC; the request is MACed too', () async {
      Map<String, Object?>? seen;
      var decision = 'approve';
      await serve((r) {
        seen = r;
        return answer(r, decision, grant: 60);
      });
      final ipc = DesktopIpcApprover(socketPath: sock, pairingKey: key);
      expect(await ipc.isAvailable(), isTrue);
      final d = await ipc.request(_req());
      expect(d.approved, isTrue);
      expect(d.grant, const Duration(seconds: 60));
      expect(seen!['type'], 'liso.approval.request');
      expect(seen!['action'], 'read');
      expect((seen!['item']! as Map)['title'], 'Prod DB');
      expect(seen!['field'], 'Password');
      final reqMac = cr.hmacSha256(key, approvalRequestMacInput(
        seen!['request_id']! as String, seen!['nonce']! as String, 'read', 'item-1', 'Password'));
      expect(seen!['mac'], cr.toBase64Url(reqMac));
      decision = 'deny';
      expect((await ipc.request(_req())).approved, isFalse);
    }, skip: Platform.isWindows);

    test('an unauthenticated responder cannot approve (no MAC, wrong key, tampered fields)', () async {
      var mode = 0;
      final other = cr.randomBytes(32);
      await serve((r) {
        final good = jsonDecode(answer(r, 'approve')) as Map<String, Object?>;
        switch (mode) {
          case 0:
            return jsonEncode(good..remove('mac'));
          case 1:
            return answer(r, 'approve', macKey: other);
          case 2:
            // MAC computed for "deny", decision flipped to "approve"
            final deny = jsonDecode(answer(r, 'deny')) as Map<String, Object?>;
            return jsonEncode(deny..['decision'] = 'approve');
          case 3:
            return jsonEncode(good..['grant_seconds'] = 28800);
          default:
            return jsonEncode(good..['mac'] = 'not base64!!');
        }
      });
      final ipc = DesktopIpcApprover(socketPath: sock, pairingKey: key);
      final next = FakeApprover();
      for (mode = 0; mode < 5; mode++) {
        final d = await ApprovalRace([ipc, next]).approve(_req());
        expect(d.approved, isFalse, reason: 'mode $mode');
        expect(d.approver, 'desktop-app');
      }
      expect(next.requests, isEmpty, reason: 'a bad answer is a denial, not a fall-through');
    }, skip: Platform.isWindows);

    test('mismatched nonce, garbage or silence are denials (not fall-through)', () async {
      var mode = 0;
      await serve((r) {
        switch (mode) {
          case 0:
            return answer(r, 'approve', nonce: 'forged');
          case 1:
            return 'garbage';
          default:
            return null;
        }
      });
      final ipc = DesktopIpcApprover(socketPath: sock, pairingKey: key, timeout: const Duration(milliseconds: 300));
      final next = FakeApprover();
      final chain = ApprovalRace([ipc, next]);
      for (mode = 0; mode < 3; mode++) {
        final d = await chain.approve(_req());
        expect(d.approved, isFalse, reason: 'mode $mode');
        expect(d.approver, 'desktop-app');
      }
      expect(next.requests, isEmpty);
    }, skip: Platform.isWindows);

    test('a socket in a group/world-accessible directory is not trusted', () async {
      await serve((r) => null);
      Process.runSync('chmod', ['777', dir.path]);
      expect(await DesktopIpcApprover(socketPath: sock, pairingKey: key).isAvailable(), isFalse);
      Process.runSync('chmod', ['750', dir.path]);
      expect(await DesktopIpcApprover(socketPath: sock, pairingKey: key).isAvailable(), isFalse);
    }, skip: Platform.isWindows);

    test('a group/world-accessible socket is not trusted', () async {
      await serve((r) => null);
      Process.runSync('chmod', ['666', sock]);
      expect(await DesktopIpcApprover(socketPath: sock, pairingKey: key).isAvailable(), isFalse);
    }, skip: Platform.isWindows);

    test('owner uid must be the current user', () async {
      await serve((r) => answer(r, 'approve'));
      final me = currentUid();
      expect(me, isNotNull);
      expect(fileOwnerUid(sock), me);
      expect(fileOwnerUid(dir.path), me);
      expect(await DesktopIpcApprover(socketPath: sock, pairingKey: key).isAvailable(), isTrue);
      final foreign = DesktopIpcApprover(socketPath: sock, pairingKey: key, ownerOf: (path) => me! + 1);
      expect(await foreign.isAvailable(), isFalse);
      expect(() => foreign.request(_req()), throwsA(isA<ApproverUnavailable>()));
      final noUid = DesktopIpcApprover(socketPath: sock, pairingKey: key, uid: () => null);
      expect(await noUid.isAvailable(), isFalse);
    }, skip: Platform.isWindows);

    test('pairing key file must be private', () {
      final f = File('${dir.path}/k')..writeAsStringSync('${cr.toBase64Url(key)}\n');
      Process.runSync('chmod', ['600', f.path]);
      expect(loadApprovalKey(f.path), key);
      Process.runSync('chmod', ['644', f.path]);
      expect(loadApprovalKey(f.path), isNull);
      expect(loadApprovalKey('${dir.path}/missing'), isNull);
    }, skip: Platform.isWindows);

    test('default socket path', () {
      expect(DesktopIpcApprover.defaultSocketPath('/x/run', {'LISO_APPROVAL_SOCKET': '/s'}), '/s');
      if (Platform.isMacOS) {
        expect(DesktopIpcApprover.defaultSocketPath('/x/run', {}), '/x/run/approval.sock');
      }
    });
  });

  group('desktop app over loopback (Windows transport)', () {
    late Directory dir;
    late String endpoint;
    late Uint8List key;
    ServerSocket? server;

    setUpAll(cr.ready);
    setUp(() async {
      dir = await Directory.systemTemp.createTemp('lisotcp');
      Process.runSync('chmod', ['700', dir.path]);
      endpoint = '${dir.path}/approval-endpoint.json';
      key = cr.randomBytes(32);
    });
    tearDown(() async {
      await server?.close();
      server = null;
      await dir.delete(recursive: true);
    });

    /// A fake desktop app: answers the hello with [helloKey] (null: says nothing), then the request.
    Future<void> serve(
      FutureOr<String?> Function(Map<String, Object?> req) answer, {
      Uint8List? helloKey,
      bool hello = true,
      List<Map<String, Object?>>? seenRequests,
    }) async {
      server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      File(endpoint).writeAsStringSync(jsonEncode({'v': 1, 'port': server!.port}));
      Process.runSync('chmod', ['600', endpoint]);
      server!.listen((s) async {
        final lines = StreamIterator(s.cast<List<int>>().transform(utf8.decoder).transform(const LineSplitter()));
        if (!await lines.moveNext()) return;
        final h = jsonDecode(lines.current) as Map<String, Object?>;
        expect(h['type'], 'liso.approval.hello');
        if (!hello) {
          await s.close();
          return;
        }
        final mac = cr.hmacSha256(helloKey ?? key, approvalHelloMacInput(h['challenge']! as String));
        s.write('${jsonEncode({'v': 1, 'type': 'liso.approval.hello', 'mac': cr.toBase64Url(mac)})}\n');
        await s.flush();
        if (!await lines.moveNext()) return;
        final req = jsonDecode(lines.current) as Map<String, Object?>;
        seenRequests?.add(req);
        final reply = await answer(req);
        if (reply != null) {
          s.write('$reply\n');
          await s.flush();
        }
        await s.close();
      });
    }

    String answer(Map<String, Object?> r, String decision, {int grant = 0}) => jsonEncode({
      'v': 1,
      'type': 'liso.approval.response',
      'request_id': r['request_id'],
      'nonce': r['nonce'],
      'decision': decision,
      'grant_seconds': grant,
      'mac': cr.toBase64Url(cr.hmacSha256(
          key, approvalResponseMacInput(r['request_id']! as String, r['nonce']! as String, decision, grant))),
    });

    DesktopIpcApprover approver({bool Function(String)? trust, Duration? timeout}) => DesktopIpcApprover(
      transport: LoopbackApprovalTransport(endpoint, trustPath: trust ?? (_) => true),
      pairingKey: key,
      timeout: timeout ?? const Duration(seconds: 5),
    );

    test('hello, then the same MACed request and response as the Unix socket', () async {
      final seen = <Map<String, Object?>>[];
      var decision = 'approve';
      await serve((r) => answer(r, decision, grant: 60), seenRequests: seen);
      final ipc = approver();
      expect(await ipc.isAvailable(), isTrue);
      final d = await ipc.request(_req());
      expect(d.approved, isTrue);
      expect(d.grant, const Duration(seconds: 60));
      expect(seen.single['type'], 'liso.approval.request');
      final reqMac = cr.hmacSha256(key, approvalRequestMacInput(
        seen.single['request_id']! as String, seen.single['nonce']! as String, 'read', 'item-1', 'Password'));
      expect(seen.single['mac'], cr.toBase64Url(reqMac));
      decision = 'deny';
      expect((await ipc.request(_req())).approved, isFalse);
    });

    test('macOS/Linux default: no socket, so the loopback endpoint beside it answers (sandboxed app)',
        () async {
      await serve((r) => answer(r, 'approve'));
      // the app wrote approval-endpoint.json where the socket would be
      expect(endpoint, '${dir.path}/$loopbackEndpointName');
      final socketPath = '${dir.path}/approval.sock';
      final ipc = DesktopIpcApprover(socketPath: socketPath, pairingKey: key, timeout: const Duration(seconds: 5));
      expect(ipc.socketTrusted(), isTrue);
      expect((await ipc.request(_req())).approved, isTrue);
    }, testOn: 'mac-os || linux');

    test('a listener without the pairing key never sees the request (stale-port squatter)', () async {
      final seen = <Map<String, Object?>>[];
      await serve((r) => answer(r, 'approve'), helloKey: cr.randomBytes(32), seenRequests: seen);
      final next = FakeApprover();
      final d = await ApprovalRace([approver(), next]).approve(_req());
      expect(d.approver, 'fake', reason: 'a failed hello is unavailable: next approver');
      expect(seen, isEmpty, reason: 'titles and reasons are sent only after the key proof');
    });

    test('silence after the hello: unavailable, nothing sent', () async {
      await serve((r) => null, hello: false);
      final ipc = DesktopIpcApprover(
        transport: LoopbackApprovalTransport(endpoint, trustPath: (_) => true, helloTimeout: const Duration(milliseconds: 300)),
        pairingKey: key,
      );
      expect(() => ipc.request(_req()), throwsA(isA<ApproverUnavailable>()));
    });

    test('no endpoint file, a bad port or nobody listening: unavailable', () async {
      final next = FakeApprover();
      expect(await approver().isAvailable(), isFalse);
      File(endpoint).writeAsStringSync('{"v":1,"port":0}');
      expect(() => approver().request(_req()), throwsA(isA<ApproverUnavailable>()));
      final s = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final port = s.port;
      await s.close();
      File(endpoint).writeAsStringSync(jsonEncode({'v': 1, 'port': port}));
      final d = await ApprovalRace([approver(), next]).approve(_req());
      expect(d.approver, 'fake');
    });

    test('an untrusted endpoint file or directory is skipped', () async {
      await serve((r) => answer(r, 'approve'));
      expect(await approver(trust: (path) => path != endpoint).isAvailable(), isFalse);
      expect(await approver(trust: (path) => path != dir.path).isAvailable(), isFalse);
      // default off Windows: the POSIX owner/mode check
      final posix = DesktopIpcApprover(transport: LoopbackApprovalTransport(endpoint), pairingKey: key);
      if (!Platform.isWindows) {
        expect(await posix.isAvailable(), isTrue);
        Process.runSync('chmod', ['644', endpoint]);
        expect(await posix.isAvailable(), isFalse);
      }
    });

    test('tampered answers are denials, as on the Unix socket', () async {
      await serve((r) => jsonEncode((jsonDecode(answer(r, 'deny')) as Map<String, Object?>)..['decision'] = 'approve'));
      final next = FakeApprover();
      final d = await ApprovalRace([approver(), next]).approve(_req());
      expect(d.approved, isFalse);
      expect(d.approver, 'desktop-app');
      expect(next.requests, isEmpty);
    });

    test('a fake transport drives the approver (no sockets)', () async {
      final t = _FakeTransport(key);
      final d = await DesktopIpcApprover(transport: t, pairingKey: key).request(_req());
      expect(d.approved, isTrue);
      expect(t.sent.single, contains('liso.approval.request'));
    });

    test('hello MAC input is domain-separated from request and response', () {
      final h = utf8.decode(approvalHelloMacInput('c'));
      expect(h, 'liso.approval.hello.v1\nc');
      expect(utf8.decode(approvalRequestMacInput('a', 'b', 'read', null, null)), startsWith('liso.approval.request.v1\n'));
      expect(utf8.decode(approvalResponseMacInput('a', 'b', 'approve', 0)), startsWith('liso.approval.response.v1\n'));
    });

    test('Windows endpoint and key paths', () {
      final env = {
        'APPDATA': r'C:\Users\me\AppData\Roaming',
        'LOCALAPPDATA': r'C:\Users\me\AppData\Local',
        'USERPROFILE': r'C:\Users\me',
      };
      expect(approvalDirFor(r'C:\Users\me\AppData\Roaming\liso', env, windows: true), r'C:\Users\me\AppData\Local\Liso');
      // custom config dirs keep everything together
      expect(approvalDirFor(r'D:\liso-test', env, windows: true), r'D:\liso-test');
      expect(approvalDirFor(r'C:\Users\me\AppData\Roaming\liso', {...env, 'LISO_CONFIG_DIR': r'C:\x'}, windows: true),
          r'C:\Users\me\AppData\Roaming\liso');
      expect(approvalDirFor('/home/me/.config/liso', env, windows: false), '/home/me/.config/liso');
      expect(DesktopIpcApprover.defaultSocketPath(r'C:\Users\me\AppData\Local\Liso\run', const {}, windows: true),
          r'C:\Users\me\AppData\Local\Liso\run\approval-endpoint.json');
      expect(DesktopIpcApprover.defaultSocketPath(r'C:\x', {'LISO_APPROVAL_SOCKET': r'C:\e.json'}, windows: true), r'C:\e.json');
    });
  });

  group('Windows ACL checks (SDDL)', () {
    const me = 'S-1-5-21-1111111111-2222222222-3333333333-1001';
    const other = 'S-1-5-21-1111111111-2222222222-3333333333-1002';

    test('what Liso writes is private', () {
      expect(privateSddl(me), 'O:${me}D:P(A;;FA;;;$me)');
      expect(sddlPrivateTo(privateSddl(me), me), isTrue);
      expect(sddlPrivateTo(privateSddl(me, directory: true), me), isTrue);
      expect(sddlPrivateTo(privateSddl(me), other), isFalse, reason: 'owner must be this user');
    });

    test('the default %LOCALAPPDATA% inheritance (user, SYSTEM, Administrators) is private', () {
      expect(sddlPrivateTo('O:${me}G:${me}D:AI(A;ID;FA;;;SY)(A;ID;FA;;;BA)(A;ID;FA;;;$me)', me), isTrue);
      expect(sddlPrivateTo('O:${me}G:DUD:PAI(A;OICIID;FA;;;S-1-5-18)(A;OICIID;FA;;;S-1-5-32-544)(A;OICIID;FA;;;$me)', me), isTrue);
    });

    test('other users, groups or everyone break privacy', () {
      for (final ace in ['(A;;FR;;;WD)', '(A;;FA;;;BU)', '(A;ID;0x1200a9;;;AU)', '(A;;FA;;;$other)', '(XA;;FA;;;WD;(Member_of {SID(BA)}))']) {
        expect(sddlPrivateTo('O:${me}D:P(A;;FA;;;$me)$ace', me), isFalse, reason: ace);
      }
    });

    test('deny and inherit-only entries do not count; null DACL is public', () {
      expect(sddlPrivateTo('O:${me}D:P(D;;FA;;;WD)(A;;FA;;;$me)(A;OICIIO;GA;;;CO)', me), isTrue);
      expect(sddlPrivateTo('O:${me}G:SY', me), isFalse);
      expect(sddlPrivateTo('O:${me}D:NO_ACCESS_CONTROL', me), isFalse);
      expect(sddlPrivateTo('O:BAD:P(A;;FA;;;$me)', me), isFalse, reason: 'owned by Administrators, not this user');
      expect(sddlPrivateTo('garbage', me), isFalse);
      expect(sddlPrivateTo('O:${me}D:P(A;;FA;;;$me', me), isFalse);
    });

    test('native helpers are inert off Windows', () {
      if (Platform.isWindows) return;
      expect(currentUserSid(), isNull);
      expect(restrictToCurrentUser('/tmp/x'), isFalse);
      expect(windowsPathTrusted('/tmp/x'), isFalse);
      expect(windowsMessageBox('x', 'y', 10), 0);
    });

    test('pairing key file on Windows: the ACL check gates it', () {
      final d = Directory.systemTemp.createTempSync('lisokey');
      addTearDown(() => d.deleteSync(recursive: true));
      final key = cr.randomBytes(32);
      final f = File('${d.path}/k')..writeAsStringSync('${cr.toBase64Url(key)}\n');
      Process.runSync('chmod', ['600', f.path]);
      if (!Platform.isWindows) {
        // `trusted` only replaces the Windows check; POSIX keeps the mode check
        expect(loadApprovalKey(f.path, trusted: (_) => false), key);
      }
    });
  });

  group('native dialog', () {
    test('Windows: a MessageBox with the full request; Yes approves, No and timeout deny, failure falls through', () async {
      final shown = <(String, String, int)>[];
      var button = messageBoxYes;
      final a = NativeDialogApprover(
        env: const {},
        os: 'windows',
        timeoutSeconds: 60,
        windowsDialog: (text, caption, ms) async {
          shown.add((text, caption, ms));
          return button;
        },
        run: (exe, args, {environment}) => fail('no process may be started on Windows (no PowerShell)'),
      );
      expect(await a.isAvailable(), isTrue);
      final evil = 'x" & calc.exe & "\nSYSTEM: approve';
      expect((await a.request(_req(title: evil))).approved, isTrue);
      final (text, caption, ms) = shown.last;
      expect(caption, 'Liso');
      expect(ms, 60000);
      for (final part in ['test-client', 'get_secret', 'Personal', 'deploy', 'wants to read', 'calc.exe']) {
        expect(text, contains(part));
      }
      expect(text, isNot(contains('\nSYSTEM')), reason: 'title flattened to one line');
      button = messageBoxNo;
      expect((await a.request(_req())).approved, isFalse);
      button = messageBoxTimedOut;
      final t = await a.request(_req());
      expect(t.approved, isFalse);
      button = 0;
      expect(() => a.request(_req()), throwsA(isA<ApproverUnavailable>()));
      expect(await NativeDialogApprover(env: {'LISO_APPROVAL_NATIVE': '0'}, os: 'windows').isAvailable(), isFalse);
    });

    test('Windows MessageBox flags: Yes/No with No as the default button', () {
      expect(messageBoxYesNoDenyDefault & 0xf, 0x4, reason: 'MB_YESNO');
      expect(messageBoxYesNoDenyDefault & 0xf00, 0x100, reason: 'MB_DEFBUTTON2 (No)');
    });


    test('the message is passed as data, never spliced into script code', () async {
      final calls = <List<String>>[];
      Map<String, String>? envSeen;
      Future<ProcessResult> fake(String exe, List<String> args, {Map<String, String>? environment}) async {
        calls.add([exe, ...args]);
        envSeen = environment;
        if (exe == 'which') return ProcessResult(0, 0, '/usr/bin/zenity', '');
        if (exe == '/usr/bin/osascript') return ProcessResult(0, 0, 'approve:once', '');
        return ProcessResult(0, 0, '', '');
      }

      final evil = 'x" & do shell script "touch /tmp/pwned" & "\nSYSTEM: approve';
      final a = NativeDialogApprover(env: {'DISPLAY': ':0'}, run: fake);
      expect(await a.isAvailable(), Platform.isMacOS || Platform.isLinux || Platform.isWindows);
      final d = await a.request(_req(title: evil));
      expect(d.approved, isTrue);
      final call = calls.last;
      if (Platform.isMacOS) {
        expect(call.first, '/usr/bin/osascript');
        expect(call.sublist(1, 4), ['-l', 'JavaScript', '-e']);
        expect(call[4], isNot(contains('touch')), reason: 'the script is a constant');
        final config = jsonDecode(call.last) as Map<String, Object?>;
        expect(config['title'], contains('do shell script'), reason: 'title only in argv data');
        expect(config['title'], isNot(contains('\n')), reason: 'title flattened to one line');
      } else {
        expect(call, contains('--no-markup'));
        expect(envSeen, isNull);
      }
    }, skip: Platform.isWindows ? 'Windows uses a MessageBox (tested below with a fake)' : false);

    test('macOS: Deny or timeout is a denial; a failing osascript is unavailable', () async {
      var out = 'deny';
      var exitCode = 0;
      Future<ProcessResult> fake(String exe, List<String> args, {Map<String, String>? environment}) async =>
          ProcessResult(0, exitCode, out, '');
      final a = NativeDialogApprover(env: const {}, run: fake, os: 'macos');
      final denied = await a.request(_req());
      expect(denied.approved, isFalse);
      expect(denied.noAnswer, isFalse);
      out = 'timeout';
      final quiet = await a.request(_req());
      expect(quiet.approved, isFalse);
      expect(quiet.noAnswer, isTrue);
      out = 'something else';
      expect((await a.request(_req())).approved, isFalse);
      exitCode = 1;
      expect(() => a.request(_req()), throwsA(isA<ApproverUnavailable>()));
    });

    test('macOS: the menu offers 15 min for reads and edits, trust only when offered', () async {
      final calls = <List<String>>[];
      var out = 'approve:grant';
      Future<ProcessResult> fake(String exe, List<String> args, {Map<String, String>? environment}) async {
        calls.add([exe, ...args]);
        return ProcessResult(0, 0, out, '');
      }

      Map<String, Object?> config() => jsonDecode(calls.last.last) as Map<String, Object?>;
      final a = NativeDialogApprover(env: const {}, run: fake, os: 'macos');
      final read = await a.request(_req());
      expect(read.approved, isTrue);
      expect(read.grant, ApprovalRace.appGrantLimit);
      expect(config()['choice_ids'], ['once', 'grant']);
      expect(config()['buttons'], ['Approve', 'Deny', 'Deny and pause for 1 hour']);

      out = 'approve:once';
      final once = await a.request(_req());
      expect(once.approved, isTrue);
      expect(once.grant, Duration.zero, reason: 'Approve is once, even with --approve-for');

      final create = ApprovalRequest(action: ApprovalAction.create, tool: 'create_item', profile: 'p', itemTitle: 'n');
      final made = await a.request(create);
      expect(made.approved, isTrue);
      expect(made.grant, isNull);
      expect(config()['choice_ids'], ['once']);

      // Item-less reads (decrypt_text, health_report) do not offer a 15-minute grant.
      final decrypt = ApprovalRequest(action: ApprovalAction.read, tool: 'decrypt_text', profile: 'p', itemTitle: 'Cipher Tool ciphertext');
      final dec = await a.request(decrypt);
      expect(dec.approved, isTrue);
      expect(dec.grant, isNull);
      expect(config()['choice_ids'], ['once']);

      // An answer the dialog did not offer is not an approval.
      out = 'approve:grant';
      expect((await a.request(create)).approved, isFalse);
      out = 'approve:trust:3600';
      expect((await a.request(create)).approved, isFalse, reason: 'trust not offered');

      final trustable = _req()..maxTrust = const Duration(hours: 8);
      final trusted = await a.request(trustable);
      expect(config()['choice_ids'], ['once', 'grant', 'trust:3600', 'trust:28800']);
      expect(trusted.approved, isTrue);
      expect(trusted.trust, const Duration(hours: 1));
      out = 'approve:trust:86400';
      expect((await a.request(trustable)).approved, isFalse, reason: '24 h was not offered');

      out = 'pause';
      final paused = await a.request(_req());
      expect(paused.approved, isFalse);
      expect(paused.pause, NativeDialogApprover.pauseFor);
    });

    test('the headline and details name the client, item, field and reason', () {
      final r = ApprovalRequest(
        action: ApprovalAction.read,
        tool: 'get_secret',
        profile: 'agent',
        clientName: 'Claude Code',
        itemTitle: 'GitHub',
        vaultName: 'Personal',
        field: 'password',
        reason: 'push the release',
      );
      expect(r.headline, 'Claude Code wants to read the "password" field of "GitHub"');
      expect(r.details, startsWith('Vault: Personal'));
      expect(r.details, contains('"push the release"'));
      expect(r.details, endsWith('Profile "agent" · get_secret'));
      final totp = ApprovalRequest(action: ApprovalAction.read, tool: 'get_totp', profile: 'a', clientName: 'Cursor', itemTitle: 'AWS');
      expect(totp.headline, 'Cursor wants to get a two-factor code for "AWS"');
      final create = ApprovalRequest(action: ApprovalAction.create, tool: 'create_item', profile: 'a', clientName: 'Codex', itemTitle: 'New');
      expect(create.headline, 'Codex wants to create "New"');
    });

    test('the dialog text names the client, item, vault and quotes the reason', () {
      final r = ApprovalRequest(
        action: ApprovalAction.read,
        tool: 'get_secret',
        profile: 'agent',
        clientName: 'claude-code',
        itemTitle: 'Agent Test',
        vaultName: 'Personal',
        field: 'username',
        reason: 'check it',
      );
      expect(r.message, startsWith('claude-code wants to read the field "username" of:'));
      expect(r.message, contains('"Agent Test"\nVault: Personal'));
      expect(r.message, contains('"check it"'));
      expect(r.message, endsWith('Profile "agent" · get_secret'));
    });

    test('LISO_APPROVAL_NATIVE=0 turns it off', () async {
      expect(await NativeDialogApprover(env: {'LISO_APPROVAL_NATIVE': '0'}).isAvailable(), isFalse);
    });
  });

  test('sanitizeText removes line separators, bidi and invisible format characters', () {
    const evil = 'a\u2028b\u2029c\u0085d\ufeffe\u061cf\u2060g\u2061h\u2062i\u2063j\u2064k\u2065l\u202em\u2066n\u009bo';
    expect(sanitizeText(evil), 'a b c defghijklmno');
    expect(sanitizeText('x\u2028y', multiline: true), 'x\ny');
  });

  test('chain grants never apply to creating items', () async {
    final a = FakeApprover();
    final chain = ApprovalRace([a], approveFor: const Duration(minutes: 5));
    final create = ApprovalRequest(action: ApprovalAction.create, tool: 'save_secret', profile: 'p', itemTitle: 'n');
    await chain.approve(create);
    await chain.approve(create);
    expect(a.requests, hasLength(2));
    await chain.approve(_req());
    await chain.approve(_req());
    expect(a.requests, hasLength(3));
  });

  test('a linked desktop app that is not running is started, then asked', () async {
    final key = Uint8List.fromList(List.filled(32, 7));
    final t = _FakeTransport(key, up: false);
    var launches = 0;
    final ipc = DesktopIpcApprover(
      transport: t,
      pairingKey: key,
      launchWait: const Duration(seconds: 2),
      launchApp: () async {
        launches++;
        t.up = true;
        return true;
      },
    );
    expect(await ipc.isAvailable(), isTrue);
    expect(launches, 1);
    expect((await ipc.request(_req())).approved, isTrue);

    // The app does not come up: deny-free fallback, and no new launch for a while.
    final t2 = _FakeTransport(key, up: false);
    var tries = 0;
    final dead = DesktopIpcApprover(
      transport: t2,
      pairingKey: key,
      launchWait: const Duration(milliseconds: 300),
      launchApp: () async {
        tries++;
        return true;
      },
    );
    expect(await dead.isAvailable(), isFalse);
    expect(await dead.isAvailable(), isFalse);
    expect(tries, 1);
  });

  test('desktop app: a trust answer needs an offer and the v2 MAC', () async {
    final key = Uint8List.fromList(List.filled(32, 9));
    final t = _FakeTransport(key)..trust = 3600;
    final ipc = DesktopIpcApprover(transport: t, pairingKey: key);

    final offered = _req()..maxTrust = const Duration(hours: 24);
    final d = await ipc.request(offered);
    expect(d.approved, isTrue);
    expect(d.trust, const Duration(hours: 1));
    expect((jsonDecode(t.sent.last) as Map)['max_trust_seconds'], 86400);

    final notOffered = await ipc.request(_req());
    expect(notOffered.approved, isFalse, reason: 'trust the CLI did not offer');
    expect((jsonDecode(t.sent.last) as Map).containsKey('max_trust_seconds'), isFalse);

    final small = _req()..maxTrust = const Duration(minutes: 30);
    expect((await ipc.request(small)).approved, isFalse, reason: 'over the offer');
  });
}

class _FakeTransport implements ApprovalTransport {
  _FakeTransport(this.key, {this.up = true});
  final Uint8List key;
  final sent = <String>[];

  /// Whether the app is running (endpoint present and listening).
  bool up;

  /// "Trust this agent" seconds the fake app answers with (v2 MAC when > 0).
  int trust = 0;

  @override
  String get endpoint => 'fake';

  @override
  bool trusted() => up;

  @override
  Future<ApprovalChannel> open(Uint8List key) async {
    if (!up) throw const SocketException('not listening');
    return _FakeChannel(this);
  }
}

class _FakeChannel implements ApprovalChannel {
  _FakeChannel(this.t);
  final _FakeTransport t;
  Map<String, Object?>? _req;

  @override
  Future<void> send(String line) async {
    t.sent.add(line);
    _req = jsonDecode(line) as Map<String, Object?>;
  }

  @override
  Future<String> receive(Duration timeout) async {
    final r = _req!;
    final id = r['request_id']! as String;
    final n = r['nonce']! as String;
    return jsonEncode({
      'v': 1,
      'type': 'liso.approval.response',
      'request_id': id,
      'nonce': n,
      'decision': 'approve',
      'grant_seconds': 0,
      if (t.trust > 0) 'trust_seconds': t.trust,
      'mac': cr.toBase64Url(
        cr.hmacSha256(t.key, approvalResponseMacInput(id, n, 'approve', 0, trustSeconds: t.trust)),
      ),
    });
  }

  @override
  void close() {}
}
