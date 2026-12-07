// SPDX-License-Identifier: AGPL-3.0-only
import 'dart:async';
import 'dart:collection';
import 'dart:io' show Directory, File;
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show kIsWeb, visibleForTesting;
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';

/// Tier 3 opt-in website icon loader (strictly OFF by default in Appearance settings).
///
/// Only sends the bare public hostname (never paths, queries, or credentials; zero cookies)
/// to DuckDuckGo's icon endpoint (`icons.duckduckgo.com/ip3/<host>.ico`) for sites not
/// already covered by the offline [BrandCatalog]. Caches images locally in the OS temp dir.
class FaviconService {
  FaviconService._();

  static final FaviconService instance = FaviconService._();

  static const int _maxMemEntries = 256;
  static const int _maxBytes = 128 * 1024;
  static const Duration _timeout = Duration(seconds: 5);

  static const Set<String> _privateSuffixes = {
    '.local',
    '.internal',
    '.lan',
    '.home',
    '.arpa',
    '.test',
    '.invalid',
    '.example',
    '.localhost',
  };

  final LinkedHashMap<String, Uint8List?> _mem = LinkedHashMap();
  final Map<String, Future<Uint8List?>> _inFlight = {};
  Directory? _cacheDir;
  http.Client? _clientOverride;

  /// Injects a test HTTP client and optional cache directory (tests only).
  @visibleForTesting
  void configureForTest({http.Client? client, Directory? cacheDir}) {
    _clientOverride = client;
    _cacheDir = cacheDir;
    _mem.clear();
    _inFlight.clear();
  }

  /// Extracts a safe public hostname suitable for an opt-in favicon lookup, or null for
  /// local/private/non-web URLs (`localhost`, IP addresses, `.local`, `android://`, etc.).
  static String? publicHost(Iterable<String> urls) {
    for (final raw in urls) {
      final u = raw.trim();
      if (u.isEmpty || u.startsWith('android://')) continue;
      final withScheme = u.contains('://') ? u : 'https://$u';
      final uri = Uri.tryParse(withScheme);
      if (uri == null) continue;
      if (uri.scheme != 'http' && uri.scheme != 'https') continue;
      var host = uri.host.toLowerCase().replaceAll(RegExp(r'\.+$'), '');
      if (host.startsWith('www.')) host = host.substring(4);
      if (!_isPublicHostname(host)) continue;
      return host;
    }
    return null;
  }

  static bool _isPublicHostname(String host) {
    if (host.isEmpty || host.length > 253) return false;
    if (!host.contains('.') || host == 'localhost') return false;
    // Reject IPv4 and IPv6 literals.
    if (RegExp(r'^[\d.]+$').hasMatch(host) || host.contains(':')) return false;
    // Only allow safe DNS characters.
    if (!RegExp(r'^[a-z0-9.-]+$').hasMatch(host)) return false;
    for (final suffix in _privateSuffixes) {
      if (host.endsWith(suffix)) return false;
    }
    return true;
  }

  /// Direct privacy-endpoint URL for a validated public host (also used by web `Image.network`).
  static Uri endpointFor(String host) =>
      Uri.https('icons.duckduckgo.com', '/ip3/$host.ico');

  /// Synchronous memory cache lookup (`containsKey` distinguishes "miss" from "cached 404").
  bool hasCached(String host) => _mem.containsKey(host);

  Uint8List? peek(String host) => _mem[host];

  /// Fetches (or returns cached) favicon bytes for a validated public [host].
  Future<Uint8List?> fetch(String host) {
    if (_mem.containsKey(host)) {
      return Future.value(_mem[host]);
    }
    return _inFlight[host] ??= _fetchInternal(host).whenComplete(() {
      _inFlight.remove(host);
    });
  }

  Future<Uint8List?> _fetchInternal(String host) async {
    // 1. Check native disk cache first.
    final diskFile = await _fileFor(host);
    if (diskFile != null) {
      try {
        if (await diskFile.exists()) {
          final bytes = await diskFile.readAsBytes();
          if (_looksLikeImage(bytes)) {
            _putMem(host, bytes);
            return bytes;
          }
        }
      } on Object {
        // Ignore unreadable cache file; refetch below.
      }
    }

    // 2. Fetch bare host icon with no cookies or credentials.
    final client = _clientOverride ?? http.Client();
    final ownsClient = _clientOverride == null;
    try {
      final resp = await client.get(endpointFor(host)).timeout(_timeout);
      if (resp.statusCode != 200 ||
          resp.bodyBytes.isEmpty ||
          resp.bodyBytes.length > _maxBytes ||
          !_looksLikeImage(resp.bodyBytes)) {
        _putMem(host, null);
        return null;
      }
      final bytes = resp.bodyBytes;
      _putMem(host, bytes);
      if (diskFile != null) {
        try {
          await diskFile.parent.create(recursive: true);
          await diskFile.writeAsBytes(bytes, flush: false);
        } on Object {
          // Best-effort disk cache.
        }
      }
      return bytes;
    } on Object {
      _putMem(host, null);
      return null;
    } finally {
      if (ownsClient) client.close();
    }
  }

  void _putMem(String host, Uint8List? bytes) {
    _mem.remove(host);
    _mem[host] = bytes;
    while (_mem.length > _maxMemEntries) {
      _mem.remove(_mem.keys.first);
    }
  }

  Future<File?> _fileFor(String host) async {
    if (kIsWeb) return null;
    try {
      final dir =
          _cacheDir ??
          Directory('${(await getTemporaryDirectory()).path}/liso_favicons');
      _cacheDir = dir;
      final safe = host.replaceAll(RegExp(r'[^a-z0-9.-]'), '_');
      return File('${dir.path}/$safe.img');
    } on Object {
      return null;
    }
  }

  /// Basic magic-byte check so HTML error pages are never handed to Flutter's image decoder.
  static bool _looksLikeImage(Uint8List b) {
    if (b.length < 4) return false;
    // PNG: 89 50 4E 47
    if (b[0] == 0x89 && b[1] == 0x50 && b[2] == 0x4E && b[3] == 0x47) {
      return true;
    }
    // ICO: 00 00 01 00
    if (b[0] == 0x00 && b[1] == 0x00 && b[2] == 0x01 && b[3] == 0x00) {
      return true;
    }
    // JPEG: FF D8 FF
    if (b[0] == 0xFF && b[1] == 0xD8 && b[2] == 0xFF) return true;
    // GIF: 47 49 46 38
    if (b[0] == 0x47 && b[1] == 0x49 && b[2] == 0x46 && b[3] == 0x38) {
      return true;
    }
    // WebP: RIFF....WEBP
    if (b.length >= 12 &&
        b[0] == 0x52 &&
        b[1] == 0x49 &&
        b[2] == 0x46 &&
        b[3] == 0x46 &&
        b[8] == 0x57 &&
        b[9] == 0x45 &&
        b[10] == 0x42 &&
        b[11] == 0x50) {
      return true;
    }
    return false;
  }

  /// Clears both in-memory and on-disk favicon caches (e.g. when user disables Website Icons).
  Future<void> clearCache() async {
    _mem.clear();
    _inFlight.clear();
    if (kIsWeb) return;
    try {
      final dir =
          _cacheDir ??
          Directory('${(await getTemporaryDirectory()).path}/liso_favicons');
      if (await dir.exists()) {
        await dir.delete(recursive: true);
      }
    } on Object {
      // Ignore cleanup errors.
    }
  }
}
