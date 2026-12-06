// SPDX-License-Identifier: AGPL-3.0-only
// Fetches and caches the intro film's config (film.json). Privacy: one plain GET to the website,
// only when a film entry point shows (at most every [kFilmConfigBackgroundAge]) or is tapped
// (when the copy is older than [kFilmConfigMaxAge]). No identifiers, cookies or extra headers,
// nothing about the user or the vault, and failures are silent: the last good copy or
// [kBundledFilm] is used instead.
import 'dart:async';
import 'dart:convert';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform, kIsWeb;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;

import '../../state/providers.dart';
import 'film_config.dart';
import 'film_platform_stub.dart'
    if (dart.library.js_interop) 'film_platform_web.dart'
    as platform;

/// The website serves film.json with `max-age=300`: a tap refetches a copy older than that.
const Duration kFilmConfigMaxAge = Duration(minutes: 5);

/// An entry point on screen refreshes a copy older than this, quietly, so `enabled: false` and
/// new URLs reach the app without a release while keeping requests rare.
const Duration kFilmConfigBackgroundAge = Duration(hours: 6);

/// A slow network never holds the film up for long: the cached copy is used instead.
const Duration kFilmConfigTimeout = Duration(seconds: 4);

/// Returns film.json's text, or null when it couldn't be fetched.
typedef FilmConfigFetch = Future<String?> Function(Uri uri);

/// Plain GET: no headers beyond the HTTP client's defaults, no cookies (the web client sends
/// none cross-origin), a short timeout and a size cap. Off under `flutter test`.
Future<String?> fetchFilmConfigText(Uri uri) async {
  if (!kIsWeb && Platform.environment.containsKey('FLUTTER_TEST')) return null;
  final client = http.Client();
  try {
    final res = await client.get(uri).timeout(kFilmConfigTimeout);
    if (res.statusCode != 200 || res.bodyBytes.length > kFilmConfigMaxBytes) {
      return null;
    }
    return utf8.decode(res.bodyBytes);
  } on Object {
    return null;
  } finally {
    client.close();
  }
}

/// How film.json is fetched (tests swap it).
final filmConfigFetchProvider = Provider<FilmConfigFetch>(
  (ref) => fetchFilmConfigText,
);

/// The film config in use: the last good copy saved on this device, else [kBundledFilm].
final filmConfigProvider = NotifierProvider<FilmConfigNotifier, FilmConfig>(
  FilmConfigNotifier.new,
);

class FilmConfigNotifier extends Notifier<FilmConfig> {
  Future<FilmConfig>? _inFlight;

  /// Last fetch attempt in this session, successful or not: a failed fetch (offline, a
  /// self-hosted network that blocks the website) isn't retried for [kFilmConfigMaxAge].
  DateTime? _lastAttempt;

  @override
  FilmConfig build() {
    final cached = ref.read(prefsProvider).filmConfigCache;
    return ((cached.isEmpty ? null : FilmConfig.tryParse(cached)) ??
            kBundledFilm)
        .forTarget(currentFilmTarget());
  }

  /// Fetches film.json when the saved copy is older than [maxAge]; returns the config to use.
  /// Never throws.
  Future<FilmConfig> refresh({Duration maxAge = kFilmConfigMaxAge}) {
    final prefs = ref.read(prefsProvider);
    final at = DateTime.fromMillisecondsSinceEpoch(prefs.filmConfigFetchedAt);
    final now = DateTime.now();
    if (now.difference(at) < maxAge) return Future.value(state);
    final last = _lastAttempt;
    if (_inFlight == null &&
        last != null &&
        now.difference(last) < kFilmConfigMaxAge) {
      return Future.value(state);
    }
    _lastAttempt = now;
    return _inFlight ??= _fetch().whenComplete(() => _inFlight = null);
  }

  Future<FilmConfig> _fetch() async {
    String? text;
    try {
      text = await ref.read(filmConfigFetchProvider)(Uri.parse(kFilmConfigUrl));
    } on Object {
      text = null;
    }
    if (!ref.mounted) return kBundledFilm.forTarget(currentFilmTarget());
    final parsed = text == null ? null : FilmConfig.tryParse(text);
    if (parsed == null) return state;
    ref.read(prefsProvider)
      ..filmConfigCache = parsed.encode()
      ..filmConfigFetchedAt = DateTime.now().millisecondsSinceEpoch;
    final mine = parsed.forTarget(currentFilmTarget());
    state = mine;
    return mine;
  }
}

/// This device's player: AVPlayer (iOS, macOS), ExoPlayer (Android), the browser's video
/// element (web), or none (Windows, Linux: the film opens in the browser).
FilmTarget currentFilmTarget() {
  if (kIsWeb) return FilmTarget.web;
  return switch (defaultTargetPlatform) {
    TargetPlatform.iOS || TargetPlatform.macOS => FilmTarget.apple,
    TargetPlatform.android => FilmTarget.android,
    _ => FilmTarget.browser,
  };
}

/// Whether the web app's browser plays WebM for sure (always false on native).
bool browserPlaysWebm() => platform.browserPlaysWebm();
