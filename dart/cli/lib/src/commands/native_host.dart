// SPDX-License-Identifier: Apache-2.0
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:liso_crypto/liso_crypto.dart' as cr;
import 'package:path/path.dart' as p;

import '../command.dart';
import '../config.dart' show restrictPermissions;
import '../mcp/approval.dart' show DesktopIpcApprover;
import 'mcp_setup.dart' show shellQuote;

/// Native messaging host identifier expected by `apps/extension/src/lib/desktop-bridge.ts`.
const String nativeHostName = 'com.liso.app.bridge';

/// Human-readable description placed in Chrome/Firefox native messaging host manifests.
const String nativeHostDescription =
    'Liso Desktop native messaging host for browser extension biometric unlock';

/// Wire protocol version reported by `ping`.
const int nativeHostProtocolVersion = 1;

/// Maximum native messaging frame payload size enforced by Chrome/Firefox (1 MiB).
const int nativeHostMaxMessageBytes = 1024 * 1024;

/// Default Firefox WebExtension add-on ID (`apps/extension/wxt.config.ts`).
const String defaultFirefoxAddonId = 'extension@lisovault.com';

// ---------------------------------------------------------------- binary framing

/// Chrome / Firefox Native Messaging 4-byte little-endian length-prefixed JSON framing.
class NativeMessagingFraming {
  const NativeMessagingFraming._();

  static const int maxMessageBytes = nativeHostMaxMessageBytes;

  /// Encodes [message] as a 4-byte little-endian unsigned length prefix + UTF-8 JSON object.
  static Uint8List encode(
    Map<String, Object?> message, {
    int maxBytes = maxMessageBytes,
  }) {
    final payload = Uint8List.fromList(utf8.encode(jsonEncode(message)));
    if (payload.isEmpty || payload.length > maxBytes) {
      throw FormatException(
        'native messaging payload size ${payload.length} out of bounds (1..$maxBytes)',
      );
    }
    final frame = Uint8List(4 + payload.length);
    ByteData.sublistView(frame, 0, 4).setUint32(0, payload.length, Endian.little);
    frame.setRange(4, frame.length, payload);
    return frame;
  }

  /// Decodes a single complete native messaging frame into a JSON object map.
  static Map<String, Object?> decode(
    Uint8List frame, {
    int maxBytes = maxMessageBytes,
  }) {
    if (frame.length < 4) {
      throw const FormatException('truncated native messaging header');
    }
    final length = ByteData.sublistView(frame, 0, 4).getUint32(0, Endian.little);
    if (length == 0 || length > maxBytes) {
      throw FormatException('invalid native messaging length: $length');
    }
    if (frame.length < 4 + length) {
      throw const FormatException('truncated native messaging body');
    }
    return _decodeJsonObject(Uint8List.sublistView(frame, 4, 4 + length));
  }
}

Map<String, Object?> _decodeJsonObject(Uint8List bytes) {
  final String text;
  try {
    text = utf8.decode(bytes);
  } on FormatException {
    throw const FormatException('invalid UTF-8 in native message');
  }
  final Object? parsed;
  try {
    parsed = jsonDecode(text);
  } on FormatException {
    throw const FormatException('invalid JSON in native message');
  }
  if (parsed is! Map<String, Object?>) {
    throw const FormatException('native message must be a JSON object');
  }
  return parsed;
}

/// Stateful reader for sequential native messaging frames over a byte [Stream].
class NativeMessageReader {
  NativeMessageReader(
    Stream<List<int>> input, {
    this.maxBytes = nativeHostMaxMessageBytes,
  }) : _iter = StreamIterator<List<int>>(input);

  final StreamIterator<List<int>> _iter;
  final int maxBytes;
  final List<int> _buffer = <int>[];
  bool _eof = false;

  /// Reads the next framed JSON object, or returns `null` on clean EOF before a header.
  Future<Map<String, Object?>?> readNext() async {
    if (!await _fill(4)) {
      if (_buffer.isEmpty) return null;
      throw const FormatException('truncated native messaging header');
    }
    final header = Uint8List.fromList(_buffer.sublist(0, 4));
    _buffer.removeRange(0, 4);
    final length = ByteData.sublistView(header, 0, 4).getUint32(0, Endian.little);
    if (length == 0 || length > maxBytes) {
      throw FormatException('invalid native messaging length: $length');
    }
    if (!await _fill(length)) {
      throw const FormatException('truncated native messaging body');
    }
    final payload = Uint8List.fromList(_buffer.sublist(0, length));
    _buffer.removeRange(0, length);
    return _decodeJsonObject(payload);
  }

  Future<bool> _fill(int needed) async {
    while (_buffer.length < needed && !_eof) {
      if (await _iter.moveNext()) {
        _buffer.addAll(_iter.current);
      } else {
        _eof = true;
      }
    }
    return _buffer.length >= needed;
  }

  Future<void> cancel() => _iter.cancel();
}

/// Reads a single native messaging frame from [input]. Returns `null` on clean EOF.
Future<Map<String, Object?>?> readNativeMessage(
  Stream<List<int>> input, {
  int maxBytes = nativeHostMaxMessageBytes,
}) async {
  final reader = NativeMessageReader(input, maxBytes: maxBytes);
  try {
    return await reader.readNext();
  } finally {
    await reader.cancel();
  }
}

// ---------------------------------------------------------------- request handler

/// Result of an unlock attempt requested by the browser extension.
class NativeHostUnlockResult {
  const NativeHostUnlockResult({
    required this.ok,
    this.amk,
    this.error,
  });

  final bool ok;

  /// Base64url-encoded 32-byte Account Master Key (preferred by `desktop-bridge.ts`).
  final String? amk;

  /// Machine-readable error code when [ok] is false.
  final String? error;
}

/// Backend hooks for [handleNativeHostRequest], injectable for unit tests.
class NativeHostBackend {
  const NativeHostBackend({
    required this.isUnlocked,
    required this.isDesktopRunning,
    required this.requestUnlock,
  });

  final Future<bool> Function() isUnlocked;
  final Future<bool> Function() isDesktopRunning;
  final Future<NativeHostUnlockResult> Function() requestUnlock;
}

/// Dispatches one decoded native messaging request into a JSON-encodable response map.
///
/// Accepts both `op` (used by `apps/extension/src/lib/desktop-bridge.ts`: `"ping"`,
/// `"unlock_request"`) and `type` (`"ping"`, `"status"`, `"unlock"`).
/// Never throws and never includes secrets in error payloads.
Future<Map<String, Object?>> handleNativeHostRequest(
  Map<String, Object?> req, {
  required NativeHostBackend backend,
  String version = '2.0.0',
}) async {
  final rawOp = req['op'] ?? req['type'];
  final op = rawOp is String ? rawOp.trim().toLowerCase() : '';

  switch (op) {
    case 'ping':
      final unlocked = await _safeBool(backend.isUnlocked);
      return {
        'ok': true,
        'protocol': nativeHostProtocolVersion,
        'app': 'liso',
        'version': version,
        'unlocked': unlocked,
      };

    case 'status':
      final unlocked = await _safeBool(backend.isUnlocked);
      final desktopRunning = await _safeBool(backend.isDesktopRunning);
      return {
        'ok': true,
        'unlocked': unlocked,
        'desktop_running': desktopRunning,
      };

    case 'unlock':
    case 'unlock_request':
      try {
        final result = await backend.requestUnlock();
        if (result.ok) {
          return {
            'ok': true,
            'unlocked': true,
            if (result.amk != null && result.amk!.isNotEmpty) 'amk': result.amk,
          };
        }
        final code =
            result.error != null && result.error!.isNotEmpty ? result.error! : 'desktop_unlock_failed';
        return {'ok': false, 'error': code};
      } on Object {
        return {'ok': false, 'error': 'desktop_unlock_failed'};
      }

    default:
      return {
        'ok': false,
        'error': op.isEmpty ? 'missing_request_type' : 'unknown_request_type',
      };
  }
}

Future<bool> _safeBool(Future<bool> Function() fn) async {
  try {
    return await fn();
  } on Object {
    return false;
  }
}

/// Runs the stdin/stdout native messaging loop until EOF or framing error.
///
/// Writes only framed binary responses to [output] and safe diagnostics to [diagnostics].
Future<int> runNativeHostLoop({
  required Stream<List<int>> input,
  required StreamSink<List<int>> output,
  required NativeHostBackend backend,
  StringSink? diagnostics,
  String version = '2.0.0',
}) async {
  final reader = NativeMessageReader(input);
  try {
    while (true) {
      final Map<String, Object?>? req;
      try {
        req = await reader.readNext();
      } on FormatException catch (e) {
        diagnostics?.writeln('liso native-host: framing error (${e.message})');
        output.add(
          NativeMessagingFraming.encode({'ok': false, 'error': 'invalid_message'}),
        );
        return 1;
      }
      if (req == null) return 0;
      final response = await handleNativeHostRequest(
        req,
        backend: backend,
        version: version,
      );
      output.add(NativeMessagingFraming.encode(response));
    }
  } finally {
    await reader.cancel();
  }
}

// ---------------------------------------------------------------- manifest builders & paths

/// Target browser family for native messaging manifests.
enum NativeHostBrowserKind { chromium, firefox }

/// A single browser native messaging manifest installation target.
class NativeHostTarget {
  const NativeHostTarget({
    required this.browser,
    required this.kind,
    required this.manifestPath,
    this.windowsRegistryKey,
  });

  final String browser;
  final NativeHostBrowserKind kind;
  final String manifestPath;
  final String? windowsRegistryKey;
}

/// Builds a Chrome / Chromium / Brave / Edge native messaging host manifest.
Map<String, Object?> buildChromeManifest({
  required String binaryPath,
  required List<String> allowedOrigins,
  String hostName = nativeHostName,
}) {
  final normalized = <String>[
    for (final raw in allowedOrigins)
      if (raw.trim().isNotEmpty) _normalizeChromeOrigin(raw.trim()),
  ];
  return {
    'name': hostName,
    'description': nativeHostDescription,
    'path': binaryPath,
    'type': 'stdio',
    'allowed_origins': normalized,
  };
}

String _normalizeChromeOrigin(String originOrId) {
  if (originOrId.startsWith('chrome-extension://')) {
    return originOrId.endsWith('/') ? originOrId : '$originOrId/';
  }
  return 'chrome-extension://$originOrId/';
}

/// Builds a Firefox native messaging host manifest.
Map<String, Object?> buildFirefoxManifest({
  required String binaryPath,
  required List<String> allowedExtensions,
  String hostName = nativeHostName,
}) {
  return {
    'name': hostName,
    'description': nativeHostDescription,
    'path': binaryPath,
    'type': 'stdio',
    'allowed_extensions': [
      for (final ext in allowedExtensions)
        if (ext.trim().isNotEmpty) ext.trim(),
    ],
  };
}

/// Returns standard native messaging host manifest paths for Chrome, Chromium, Brave, Edge,
/// and Firefox on `macos`, `linux`, or `windows`.
List<NativeHostTarget> nativeHostManifestPaths({
  required String platform,
  required String home,
  String hostName = nativeHostName,
}) {
  final normalizedPlatform = platform.trim().toLowerCase();
  final fileName = '$hostName.json';

  switch (normalizedPlatform) {
    case 'macos':
      final ctx = p.Context(style: p.Style.posix);
      final appSupport = ctx.join(home, 'Library', 'Application Support');
      return [
        NativeHostTarget(
          browser: 'chrome',
          kind: NativeHostBrowserKind.chromium,
          manifestPath: ctx.join(appSupport, 'Google', 'Chrome', 'NativeMessagingHosts', fileName),
        ),
        NativeHostTarget(
          browser: 'chromium',
          kind: NativeHostBrowserKind.chromium,
          manifestPath: ctx.join(appSupport, 'Chromium', 'NativeMessagingHosts', fileName),
        ),
        NativeHostTarget(
          browser: 'brave',
          kind: NativeHostBrowserKind.chromium,
          manifestPath: ctx.join(
            appSupport,
            'BraveSoftware',
            'Brave-Browser',
            'NativeMessagingHosts',
            fileName,
          ),
        ),
        NativeHostTarget(
          browser: 'edge',
          kind: NativeHostBrowserKind.chromium,
          manifestPath: ctx.join(appSupport, 'Microsoft Edge', 'NativeMessagingHosts', fileName),
        ),
        NativeHostTarget(
          browser: 'firefox',
          kind: NativeHostBrowserKind.firefox,
          manifestPath: ctx.join(appSupport, 'Mozilla', 'NativeMessagingHosts', fileName),
        ),
      ];

    case 'linux':
      final ctx = p.Context(style: p.Style.posix);
      final config = ctx.join(home, '.config');
      return [
        NativeHostTarget(
          browser: 'chrome',
          kind: NativeHostBrowserKind.chromium,
          manifestPath: ctx.join(config, 'google-chrome', 'NativeMessagingHosts', fileName),
        ),
        NativeHostTarget(
          browser: 'chromium',
          kind: NativeHostBrowserKind.chromium,
          manifestPath: ctx.join(config, 'chromium', 'NativeMessagingHosts', fileName),
        ),
        NativeHostTarget(
          browser: 'brave',
          kind: NativeHostBrowserKind.chromium,
          manifestPath: ctx.join(
            config,
            'BraveSoftware',
            'Brave-Browser',
            'NativeMessagingHosts',
            fileName,
          ),
        ),
        NativeHostTarget(
          browser: 'edge',
          kind: NativeHostBrowserKind.chromium,
          manifestPath: ctx.join(config, 'microsoft-edge', 'NativeMessagingHosts', fileName),
        ),
        NativeHostTarget(
          browser: 'firefox',
          kind: NativeHostBrowserKind.firefox,
          manifestPath: ctx.join(home, '.mozilla', 'native-messaging-hosts', fileName),
        ),
      ];

    case 'windows':
      final ctx = p.Context(style: p.Style.windows);
      final base = ctx.join(home, 'AppData', 'Local', 'Liso', 'NativeMessagingHosts');
      return [
        NativeHostTarget(
          browser: 'chrome',
          kind: NativeHostBrowserKind.chromium,
          manifestPath: ctx.join(base, '$hostName.chrome.json'),
          windowsRegistryKey: 'HKCU\\Software\\Google\\Chrome\\NativeMessagingHosts\\$hostName',
        ),
        NativeHostTarget(
          browser: 'chromium',
          kind: NativeHostBrowserKind.chromium,
          manifestPath: ctx.join(base, '$hostName.chromium.json'),
          windowsRegistryKey: 'HKCU\\Software\\Chromium\\NativeMessagingHosts\\$hostName',
        ),
        NativeHostTarget(
          browser: 'brave',
          kind: NativeHostBrowserKind.chromium,
          manifestPath: ctx.join(base, '$hostName.brave.json'),
          windowsRegistryKey:
              'HKCU\\Software\\BraveSoftware\\Brave-Browser\\NativeMessagingHosts\\$hostName',
        ),
        NativeHostTarget(
          browser: 'edge',
          kind: NativeHostBrowserKind.chromium,
          manifestPath: ctx.join(base, '$hostName.edge.json'),
          windowsRegistryKey: 'HKCU\\Software\\Microsoft\\Edge\\NativeMessagingHosts\\$hostName',
        ),
        NativeHostTarget(
          browser: 'firefox',
          kind: NativeHostBrowserKind.firefox,
          manifestPath: ctx.join(base, '$hostName.firefox.json'),
          windowsRegistryKey: 'HKCU\\Software\\Mozilla\\NativeMessagingHosts\\$hostName',
        ),
      ];

    default:
      throw ArgumentError.value(platform, 'platform', 'expected macos, linux, or windows');
  }
}

String _currentPlatformKey() {
  if (Platform.isMacOS) return 'macos';
  if (Platform.isWindows) return 'windows';
  return 'linux';
}

String _wrapperScriptPath(String configDir, {required bool windows}) =>
    p.join(configDir, 'native-host', windows ? 'liso-native-host.cmd' : 'liso-native-host.sh');

String _wrapperScriptContent(String binaryPath, {required bool windows}) {
  if (windows) {
    final escaped = binaryPath.replaceAll('"', '""');
    return '@echo off\r\n"$escaped" native-host run %*\r\n';
  }
  return '#!/bin/sh\nexec ${shellQuote(binaryPath)} native-host run "\$@"\n';
}

void _writeManifestFile(String path, Map<String, Object?> manifest) {
  final f = File(path);
  f.parent.createSync(recursive: true);
  final text = '${const JsonEncoder.withIndent('  ').convert(manifest)}\n';
  f.writeAsStringSync(text, flush: true);
  if (!Platform.isWindows) {
    try {
      Process.runSync('chmod', ['644', f.path]);
    } on Object {
      // best effort
    }
  }
}

void _writeWrapperScript(String path, String content, {required bool windows}) {
  final f = File(path);
  f.parent.createSync(recursive: true);
  f.writeAsStringSync(content, flush: true);
  if (windows) {
    restrictPermissions(f.path);
  } else {
    try {
      Process.runSync('chmod', ['700', f.path]);
    } on Object {
      // best effort
    }
  }
}

// ---------------------------------------------------------------- CLI commands

/// `liso native-host run|install` — Browser extension Native Messaging host.
class NativeHostCommand extends LisoGroup {
  NativeHostCommand() {
    addSubcommand(_NativeHostRunCommand());
    addSubcommand(_NativeHostInstallCommand());
  }

  @override
  String get name => 'native-host';

  @override
  String get description =>
      'Run or register the Chrome/Firefox Native Messaging host for the Liso browser extension.';
}

class _NativeHostRunCommand extends LisoCommand {
  @override
  String get name => 'run';

  @override
  String get description =>
      'Serve framed Native Messaging JSON messages on stdin/stdout (invoked by the browser).';

  @override
  Future<int> run() async {
    bool desktopRunning() => DesktopIpcApprover(
      socketPath: DesktopIpcApprover.defaultSocketPath(
        ctx.paths.approvalRunDir,
        ctx.io.env,
      ),
      pairingKey: null,
    ).socketTrusted();

    final backend = NativeHostBackend(
      isDesktopRunning: () async => desktopRunning(),
      isUnlocked: () async {
        if (ctx.sessionText == null) return false;
        try {
          final l = await ctx.unlocked();
          return l.isUnlocked;
        } on Object {
          return false;
        }
      },
      requestUnlock: () async {
        try {
          final l = await ctx.unlocked();
          final amk = cr.toBase64Url(l.keys.amk);
          return NativeHostUnlockResult(ok: true, amk: amk);
        } on Object {
          final running = desktopRunning();
          return NativeHostUnlockResult(
            ok: false,
            error: running ? 'locked' : 'desktop_unavailable',
          );
        }
      },
    );

    final input = ctx.overrides.mcpInput ?? stdin;
    final output = ctx.overrides.mcpOutput ?? stdout;
    final code = await runNativeHostLoop(
      input: input,
      output: output,
      backend: backend,
      diagnostics: ctx.io.err,
    );
    if (identical(output, stdout)) {
      await stdout.flush();
    }
    return code;
  }
}

class _NativeHostInstallCommand extends LisoCommand {
  _NativeHostInstallCommand() {
    argParser
      ..addMultiOption(
        'chrome-id',
        help: 'Chromium/Chrome/Brave/Edge extension ID (or chrome-extension://<id>/ origin).',
        valueHelp: 'EXT_ID',
      )
      ..addOption(
        'firefox-id',
        defaultsTo: defaultFirefoxAddonId,
        help: 'Firefox add-on ID allowed to connect.',
        valueHelp: 'ADDON_ID',
      )
      ..addOption(
        'binary',
        help: 'Path to the liso binary (default: current executable).',
        valueHelp: 'PATH',
      )
      ..addFlag(
        'dry-run',
        negatable: false,
        help: 'Print manifest paths and JSON without writing files.',
      )
      ..addFlag(
        'uninstall',
        negatable: false,
        help: 'Remove installed native messaging host manifests and wrapper script.',
      );
  }

  @override
  String get name => 'install';

  @override
  String get description =>
      'Install (or uninstall) the Native Messaging host manifests for Chrome, Chromium, Brave, Edge, and Firefox.';

  @override
  Future<int> run() async {
    final platform = _currentPlatformKey();
    final isWindows = platform == 'windows';
    final home = isWindows
        ? (ctx.io.env['USERPROFILE'] ?? Platform.environment['USERPROFILE'] ?? '.')
        : (ctx.io.env['HOME'] ?? Platform.environment['HOME'] ?? '.');
    final dryRun = flag('dry-run');
    final uninstall = flag('uninstall');
    final targets = nativeHostManifestPaths(platform: platform, home: home);
    final wrapperPath = _wrapperScriptPath(ctx.configDir, windows: isWindows);

    if (uninstall) {
      final removed = <String>[];
      for (final t in targets) {
        final f = File(t.manifestPath);
        if (f.existsSync()) {
          if (!dryRun) f.deleteSync();
          removed.add(t.manifestPath);
        }
      }
      final wrapperFile = File(wrapperPath);
      if (wrapperFile.existsSync()) {
        if (!dryRun) wrapperFile.deleteSync();
        removed.add(wrapperPath);
      }
      out.result(
        {'ok': true, 'dry_run': dryRun, 'removed': removed},
        () {
          if (removed.isEmpty) {
            out.say('No native messaging host files found.');
            return;
          }
          for (final path in removed) {
            out.say('${dryRun ? "would remove" : "removed"} $path');
          }
        },
      );
      return 0;
    }

    final binaryPath = opt('binary') ?? Platform.resolvedExecutable;
    final chromeIds = multi('chrome-id');
    final firefoxId = opt('firefox-id') ?? defaultFirefoxAddonId;

    final entries = <Map<String, Object?>>[];
    if (!dryRun) {
      _writeWrapperScript(
        wrapperPath,
        _wrapperScriptContent(binaryPath, windows: isWindows),
        windows: isWindows,
      );
    }

    for (final t in targets) {
      final Map<String, Object?> manifest;
      if (t.kind == NativeHostBrowserKind.chromium) {
        if (chromeIds.isEmpty) continue;
        manifest = buildChromeManifest(
          binaryPath: wrapperPath,
          allowedOrigins: chromeIds,
        );
      } else {
        manifest = buildFirefoxManifest(
          binaryPath: wrapperPath,
          allowedExtensions: [firefoxId],
        );
      }
      if (!dryRun) {
        _writeManifestFile(t.manifestPath, manifest);
      }
      entries.add({
        'browser': t.browser,
        'path': t.manifestPath,
        if (t.windowsRegistryKey != null) 'registry_key': t.windowsRegistryKey,
        'manifest': manifest,
      });
    }

    out.result(
      {
        'ok': true,
        'dry_run': dryRun,
        'host': nativeHostName,
        'wrapper': wrapperPath,
        'targets': entries,
      },
      () {
        for (final e in entries) {
          out.say('${dryRun ? "[dry-run] " : ""}${e['browser']}: ${e['path']}');
          if (dryRun) {
            out.say(const JsonEncoder.withIndent('  ').convert(e['manifest']));
          }
        }
        if (chromeIds.isEmpty) {
          out.note('note: pass --chrome-id <extension-id> to also register Chrome/Chromium/Brave/Edge manifests.');
        }
      },
    );
    return 0;
  }
}
