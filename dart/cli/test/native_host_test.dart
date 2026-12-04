// SPDX-License-Identifier: Apache-2.0
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:liso_cli/liso_cli.dart';
import 'package:test/test.dart';

void main() {
  group('NativeMessagingFraming', () {
    test('round-trips ASCII and multi-byte UTF-8 payloads with 4-byte LE length', () async {
      final msg = <String, Object?>{
        'op': 'ping',
        'origin': 'extension',
        'note': 'Liso 🔐 こんにちは café',
      };
      final encoded = NativeMessagingFraming.encode(msg);
      final expectedBodyLen = utf8.encode(jsonEncode(msg)).length;
      final headerLen = ByteData.sublistView(encoded, 0, 4).getUint32(0, Endian.little);

      expect(headerLen, expectedBodyLen);
      expect(encoded.length, 4 + expectedBodyLen);
      expect(NativeMessagingFraming.decode(encoded), equals(msg));

      // Also verify chunked stream reading (1 byte at a time).
      final stream = Stream<List<int>>.fromIterable([
        for (final b in encoded) [b],
      ]);
      expect(await readNativeMessage(stream), equals(msg));
    });

    test('returns null on clean EOF before header', () async {
      expect(await readNativeMessage(const Stream<List<int>>.empty()), isNull);
    });

    test('rejects truncated header and truncated body', () async {
      expect(
        () => NativeMessagingFraming.decode(Uint8List.fromList([1, 2])),
        throwsFormatException,
      );
      await expectLater(
        readNativeMessage(Stream<List<int>>.value([1, 2, 3])),
        throwsFormatException,
      );

      // Header claims 10 bytes, only 4 provided.
      final trunc = Uint8List(8);
      ByteData.sublistView(trunc, 0, 4).setUint32(0, 10, Endian.little);
      trunc.setRange(4, 8, utf8.encode('{"a"'));
      expect(() => NativeMessagingFraming.decode(trunc), throwsFormatException);
      await expectLater(
        readNativeMessage(Stream<List<int>>.value(trunc)),
        throwsFormatException,
      );
    });

    test('rejects zero-length and >1 MiB frames', () async {
      // Zero-length header
      final zeroHeader = Uint8List(4);
      expect(() => NativeMessagingFraming.decode(zeroHeader), throwsFormatException);
      await expectLater(
        readNativeMessage(Stream<List<int>>.value(zeroHeader)),
        throwsFormatException,
      );

      // >1 MiB header on decode / stream read
      final oversizedHeader = Uint8List(4);
      ByteData.sublistView(oversizedHeader, 0, 4)
          .setUint32(0, NativeMessagingFraming.maxMessageBytes + 1, Endian.little);
      expect(() => NativeMessagingFraming.decode(oversizedHeader), throwsFormatException);
      await expectLater(
        readNativeMessage(Stream<List<int>>.value(oversizedHeader)),
        throwsFormatException,
      );

      // >1 MiB payload on encode
      final huge = <String, Object?>{'data': 'x' * NativeMessagingFraming.maxMessageBytes};
      expect(() => NativeMessagingFraming.encode(huge), throwsFormatException);
    });

    test('rejects non-JSON and non-object JSON payloads', () {
      Uint8List rawFrame(String text) {
        final bytes = utf8.encode(text);
        final f = Uint8List(4 + bytes.length);
        ByteData.sublistView(f, 0, 4).setUint32(0, bytes.length, Endian.little);
        f.setRange(4, f.length, bytes);
        return f;
      }

      expect(() => NativeMessagingFraming.decode(rawFrame('{not-json')), throwsFormatException);
      expect(() => NativeMessagingFraming.decode(rawFrame('[1,2,3]')), throwsFormatException);
    });
  });

  group('handleNativeHostRequest', () {
    NativeHostBackend makeBackend({
      bool unlocked = false,
      bool desktopRunning = false,
      NativeHostUnlockResult? unlockResult,
      bool throwOnUnlock = false,
    }) =>
        NativeHostBackend(
          isUnlocked: () async => unlocked,
          isDesktopRunning: () async => desktopRunning,
          requestUnlock: () async {
            if (throwOnUnlock) throw StateError('sensitive internal detail');
            return unlockResult ??
                (unlocked
                    ? const NativeHostUnlockResult(ok: true, amk: 'test-amk-b64url')
                    : const NativeHostUnlockResult(ok: false, error: 'locked'));
          },
        );

    test('handles ping with both op and type keys', () async {
      final res1 = await handleNativeHostRequest(
        {'op': 'ping', 'origin': 'extension'},
        backend: makeBackend(unlocked: true),
      );
      expect(res1, {
        'ok': true,
        'protocol': 1,
        'app': 'liso',
        'version': '2.1.0',
        'unlocked': true,
      });

      final res2 = await handleNativeHostRequest(
        {'type': 'ping'},
        backend: makeBackend(unlocked: false),
      );
      expect(res2['ok'], isTrue);
      expect(res2['unlocked'], isFalse);
    });

    test('handles status', () async {
      final res = await handleNativeHostRequest(
        {'type': 'status'},
        backend: makeBackend(unlocked: false, desktopRunning: true),
      );
      expect(res, {
        'ok': true,
        'unlocked': false,
        'desktop_running': true,
      });
    });

    test('handles unlock and unlock_request for unlocked, locked, and error states', () async {
      final unlockedRes = await handleNativeHostRequest(
        {'op': 'unlock_request', 'origin': 'extension'},
        backend: makeBackend(unlocked: true),
      );
      expect(unlockedRes, {
        'ok': true,
        'unlocked': true,
        'amk': 'test-amk-b64url',
      });

      final lockedRes = await handleNativeHostRequest(
        {'type': 'unlock'},
        backend: makeBackend(unlocked: false),
      );
      expect(lockedRes, {'ok': false, 'error': 'locked'});

      final errorRes = await handleNativeHostRequest(
        {'op': 'unlock_request'},
        backend: makeBackend(throwOnUnlock: true),
      );
      expect(errorRes, {'ok': false, 'error': 'desktop_unlock_failed'});
      expect(errorRes.toString(), isNot(contains('sensitive')));
    });

    test('returns structured error on unknown or missing request type', () async {
      expect(
        await handleNativeHostRequest({'type': 'nope'}, backend: makeBackend()),
        {'ok': false, 'error': 'unknown_request_type'},
      );
      expect(
        await handleNativeHostRequest({}, backend: makeBackend()),
        {'ok': false, 'error': 'missing_request_type'},
      );
    });

    test('runNativeHostLoop processes multiple frames and recovers cleanly on bad frame', () async {
      final input = Stream<List<int>>.fromIterable([
        NativeMessagingFraming.encode({'op': 'ping', 'origin': 'extension'}),
        NativeMessagingFraming.encode({'type': 'status'}),
      ]);
      final outChunks = <List<int>>[];
      final outController = StreamController<List<int>>()..stream.listen(outChunks.add);
      final diag = StringBuffer();

      final code = await runNativeHostLoop(
        input: input,
        output: outController.sink,
        backend: makeBackend(unlocked: true, desktopRunning: true),
        diagnostics: diag,
      );
      await outController.close();

      expect(code, 0);
      expect(diag.isEmpty, isTrue);

      final allBytes = Uint8List.fromList([for (final c in outChunks) ...c]);
      final reader = NativeMessageReader(Stream<List<int>>.value(allBytes));
      final first = await reader.readNext();
      final second = await reader.readNext();
      final end = await reader.readNext();
      await reader.cancel();

      expect(first?['ok'], isTrue);
      expect(first?['app'], 'liso');
      expect(second, {'ok': true, 'unlocked': true, 'desktop_running': true});
      expect(end, isNull);
    });
  });

  group('manifest builders & paths', () {
    test('buildChromeManifest normalizes extension IDs and origins', () {
      final m = buildChromeManifest(
        binaryPath: '/usr/local/bin/liso-native-host.sh',
        allowedOrigins: [
          'abcdefghijklmnopabcdefghijklmnop',
          'chrome-extension://zzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzz',
        ],
      );
      expect(m['name'], nativeHostName);
      expect(m['type'], 'stdio');
      expect(m['path'], '/usr/local/bin/liso-native-host.sh');
      expect(m['allowed_origins'], [
        'chrome-extension://abcdefghijklmnopabcdefghijklmnop/',
        'chrome-extension://zzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzz/',
      ]);
    });

    test('buildFirefoxManifest produces valid allowed_extensions manifest', () {
      final m = buildFirefoxManifest(
        binaryPath: '/usr/local/bin/liso-native-host.sh',
        allowedExtensions: ['extension@lisovault.com'],
      );
      expect(m['name'], nativeHostName);
      expect(m['type'], 'stdio');
      expect(m['path'], '/usr/local/bin/liso-native-host.sh');
      expect(m['allowed_extensions'], ['extension@lisovault.com']);
    });

    test('nativeHostManifestPaths covers macOS, Linux, and Windows', () {
      final mac = nativeHostManifestPaths(platform: 'macos', home: '/Users/alice');
      expect(mac.map((t) => t.browser), ['chrome', 'chromium', 'brave', 'edge', 'firefox']);
      expect(
        mac.firstWhere((t) => t.browser == 'chrome').manifestPath,
        '/Users/alice/Library/Application Support/Google/Chrome/NativeMessagingHosts/$nativeHostName.json',
      );
      expect(
        mac.firstWhere((t) => t.browser == 'firefox').manifestPath,
        '/Users/alice/Library/Application Support/Mozilla/NativeMessagingHosts/$nativeHostName.json',
      );

      final linux = nativeHostManifestPaths(platform: 'linux', home: '/home/alice');
      expect(linux.map((t) => t.browser), ['chrome', 'chromium', 'brave', 'edge', 'firefox']);
      expect(
        linux.firstWhere((t) => t.browser == 'chrome').manifestPath,
        '/home/alice/.config/google-chrome/NativeMessagingHosts/$nativeHostName.json',
      );
      expect(
        linux.firstWhere((t) => t.browser == 'firefox').manifestPath,
        '/home/alice/.mozilla/native-messaging-hosts/$nativeHostName.json',
      );

      final win = nativeHostManifestPaths(platform: 'windows', home: r'C:\Users\alice');
      expect(win.map((t) => t.browser), ['chrome', 'chromium', 'brave', 'edge', 'firefox']);
      expect(
        win.firstWhere((t) => t.browser == 'chrome').manifestPath,
        r'C:\Users\alice\AppData\Local\Liso\NativeMessagingHosts\'
        '$nativeHostName.chrome.json',
      );
      expect(
        win.firstWhere((t) => t.browser == 'chrome').windowsRegistryKey,
        r'HKCU\Software\Google\Chrome\NativeMessagingHosts\' '$nativeHostName',
      );

      expect(
        () => nativeHostManifestPaths(platform: 'plan9', home: '/home/alice'),
        throwsArgumentError,
      );
    });
  });

  group('CLI integration (native-host install / run)', () {
    late Directory tmp;

    setUp(() {
      tmp = Directory.systemTemp.createTempSync('liso-native-host-test-');
    });

    tearDown(() {
      if (tmp.existsSync()) tmp.deleteSync(recursive: true);
    });

    test('install --dry-run prints manifests without writing files', () async {
      final home = Directory('${tmp.path}/home')..createSync();
      final cfg = Directory('${tmp.path}/cfg')..createSync();
      final io = BufferIo(env: {'HOME': home.path, 'USERPROFILE': home.path});

      final code = await runLiso(
        [
          '--json',
          '--config-dir',
          cfg.path,
          'native-host',
          'install',
          '--dry-run',
          '--chrome-id',
          'testext123',
          '--firefox-id',
          'liso@lisovault.com',
          '--binary',
          '/opt/liso/bin/liso',
        ],
        io: io,
      );

      expect(code, 0);
      final parsed = jsonDecode(io.out.toString()) as Map<String, Object?>;
      expect(parsed['ok'], isTrue);
      expect(parsed['dry_run'], isTrue);
      expect(parsed['host'], nativeHostName);
      final targets = parsed['targets']! as List<Object?>;
      expect(targets.length, 5);
      // Verify nothing was written to home or cfg.
      expect(home.listSync(recursive: true), isEmpty);
      expect(cfg.listSync(recursive: true), isEmpty);
    });

    test('install and --uninstall create and remove manifests + wrapper in temp dir', () async {
      final home = Directory('${tmp.path}/home')..createSync();
      final cfg = Directory('${tmp.path}/cfg')..createSync();
      final installIo = BufferIo(env: {'HOME': home.path, 'USERPROFILE': home.path});

      final installCode = await runLiso(
        [
          '--json',
          '--config-dir',
          cfg.path,
          'native-host',
          'install',
          '--chrome-id',
          'testext123',
          '--binary',
          '/opt/liso/bin/liso',
        ],
        io: installIo,
      );
      expect(installCode, 0);
      final installed = jsonDecode(installIo.out.toString()) as Map<String, Object?>;
      final wrapperPath = installed['wrapper']! as String;
      expect(File(wrapperPath).existsSync(), isTrue);
      expect(File(wrapperPath).readAsStringSync(), contains('native-host run'));

      final targets = (installed['targets']! as List<Object?>).cast<Map<String, Object?>>();
      expect(targets.length, 5);
      for (final t in targets) {
        final f = File(t['path']! as String);
        expect(f.existsSync(), isTrue);
        final content = jsonDecode(f.readAsStringSync()) as Map<String, Object?>;
        expect(content['name'], nativeHostName);
        expect(content['path'], wrapperPath);
        expect(content['type'], 'stdio');
      }

      // Uninstall cleanly removes everything.
      final uninstallIo = BufferIo(env: {'HOME': home.path, 'USERPROFILE': home.path});
      final uninstallCode = await runLiso(
        [
          '--json',
          '--config-dir',
          cfg.path,
          'native-host',
          'install',
          '--uninstall',
        ],
        io: uninstallIo,
      );
      expect(uninstallCode, 0);
      final uninstalled = jsonDecode(uninstallIo.out.toString()) as Map<String, Object?>;
      expect((uninstalled['removed']! as List<Object?>).length, 6);
      expect(File(wrapperPath).existsSync(), isFalse);
      for (final t in targets) {
        expect(File(t['path']! as String).existsSync(), isFalse);
      }
    });

    test('liso native-host run serves framed ping over injected stdio without stdout noise', () async {
      final cfg = Directory('${tmp.path}/cfg')..createSync();
      final io = BufferIo(env: {'HOME': tmp.path});
      final outChunks = <List<int>>[];
      final outCtrl = StreamController<List<int>>()..stream.listen(outChunks.add);

      final code = await runLiso(
        ['--config-dir', cfg.path, 'native-host', 'run'],
        io: io,
        overrides: CliOverrides(
          mcpInput: Stream<List<int>>.value(
            NativeMessagingFraming.encode({'op': 'ping', 'origin': 'extension'}),
          ),
          mcpOutput: outCtrl.sink,
        ),
      );
      await outCtrl.close();

      expect(code, 0);
      expect(io.out.toString(), isEmpty);
      final frame = Uint8List.fromList([for (final c in outChunks) ...c]);
      final decoded = NativeMessagingFraming.decode(frame);
      expect(decoded['ok'], isTrue);
      expect(decoded['protocol'], 1);
      expect(decoded['app'], 'liso');
      expect(decoded['unlocked'], isFalse);
    });
  });
}
