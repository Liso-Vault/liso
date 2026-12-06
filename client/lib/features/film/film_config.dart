// SPDX-License-Identifier: AGPL-3.0-only
// The intro film's remote config (`film.json`) and the choice of file for this device. Pure Dart
// (no Flutter plugins), so the parsing and the format rules are unit-tested on the VM.
import 'dart:convert';
import 'dart:ui' show Size;

/// The one place the app looks for the film's config: a static JSON file on the website, fetched
/// with a plain GET (no identifiers, cookies or extra headers) only when a film entry point is
/// about to show or is tapped. Self-hosted and offline builds fall back to [kBundledFilm]; a
/// failed fetch is silent.
const String kFilmConfigUrl = 'https://lisovault.com/app/film.json';

/// The newest `schema` this build fully understands. Newer schemas are read when they keep the
/// same shape (a `landscape` or `portrait` cut with an `mp4`); otherwise the app keeps its last
/// good copy or [kBundledFilm].
const int kFilmSchema = 1;

/// Built-in copy for the first launch, offline use, self-hosted builds and failed fetches.
/// The media URLs are content-hashed and immutable, so a new film version means new URLs in
/// `film.json`; these only need updating when a release should carry the newer film offline.
final FilmConfig kBundledFilm = FilmConfig(
  schema: 1,
  enabled: true,
  version: 'v5',
  durationSeconds: 102,
  landscape: FilmCut(
    width: 1920,
    height: 1080,
    mp4: Uri.parse(
      'https://media.lisovault.com/film/liso-film-v5-af42837f-1920x1080.mp4',
    ),
    webm: Uri.parse(
      'https://media.lisovault.com/film/liso-film-v5-a55ccff8-1920x1080.webm',
    ),
    hevc: Uri.parse(
      'https://media.lisovault.com/film/liso-film-v5-7f1d2da6-1920x1080-hevc.mp4',
    ),
    poster: Uri.parse(
      'https://media.lisovault.com/film/liso-film-v5-4977f275-1920x1080-poster.jpg',
    ),
  ),
  portrait: FilmCut(
    width: 1080,
    height: 1920,
    mp4: Uri.parse(
      'https://media.lisovault.com/film/liso-film-v5-05cae996-1080x1920.mp4',
    ),
    webm: Uri.parse(
      'https://media.lisovault.com/film/liso-film-v5-fa1653a2-1080x1920.webm',
    ),
    hevc: Uri.parse(
      'https://media.lisovault.com/film/liso-film-v5-a2118d7a-1080x1920-hevc.mp4',
    ),
    poster: Uri.parse(
      'https://media.lisovault.com/film/liso-film-v5-f87592c1-1080x1920-poster.jpg',
    ),
  ),
  youtubeChannel: Uri.parse('https://www.youtube.com/@lisovault'),
);

/// Largest `film.json` the app reads (it is a few hundred bytes).
const int kFilmConfigMaxBytes = 64 * 1024;

/// One encode of the film (16:9 or 9:16). `mp4` (H.264) plays everywhere and is required; the
/// others are optional and used only where they play reliably.
class FilmCut {
  const FilmCut({
    required this.width,
    required this.height,
    required this.mp4,
    this.webm,
    this.hevc,
    this.poster,
  });

  final int width;
  final int height;
  final Uri mp4;
  final Uri? webm;
  final Uri? hevc;
  final Uri? poster;

  double get aspectRatio => width > 0 && height > 0 ? width / height : 16 / 9;

  /// Null when [json] has no usable `mp4`. Unknown fields are ignored.
  static FilmCut? parse(Object? json, {required bool portrait}) {
    if (json is! Map) return null;
    final mp4 = _httpsUri(json['mp4']);
    if (mp4 == null) return null;
    final w = _positiveInt(json['width']);
    final h = _positiveInt(json['height']);
    final ok = w != null && h != null;
    return FilmCut(
      width: ok ? w : (portrait ? 1080 : 1920),
      height: ok ? h : (portrait ? 1920 : 1080),
      mp4: mp4,
      webm: _httpsUri(json['webm']),
      hevc: _httpsUri(json['hevc']),
      poster: _httpsUri(json['poster']),
    );
  }

  Map<String, Object?> toJson() => {
    'width': width,
    'height': height,
    'mp4': '$mp4',
    'webm': webm?.toString(),
    'hevc': hevc?.toString(),
    'poster': poster?.toString(),
  };
}

/// The parsed `film.json`.
class FilmConfig {
  const FilmConfig({
    required this.schema,
    required this.enabled,
    required this.version,
    required this.durationSeconds,
    this.landscape,
    this.portrait,
    this.appleLandscape,
    this.applePortrait,
    this.youtubeChannel,
  });

  final int schema;

  /// False hides every film entry point (the website's kill switch).
  final bool enabled;
  final String version;
  final int durationSeconds;
  final FilmCut? landscape;
  final FilmCut? portrait;

  /// The cuts for iPhone, iPad and Mac (`apple.landscape` / `apple.portrait`): a cut without any
  /// crypto scene (App Store; see `cryptoFeaturesAvailable`). Apple devices play only these, and
  /// show no film when film.json has none.
  final FilmCut? appleLandscape;
  final FilmCut? applePortrait;

  /// The config as [target] sees it: on [FilmTarget.apple] the main cuts are replaced by the
  /// Apple cuts (none means no film there) and the YouTube channel link is dropped.
  FilmConfig forTarget(FilmTarget target) => target != FilmTarget.apple
      ? this
      : FilmConfig(
          schema: schema,
          enabled: enabled,
          version: version,
          durationSeconds: durationSeconds,
          landscape: appleLandscape,
          portrait: applePortrait,
          appleLandscape: appleLandscape,
          applePortrait: applePortrait,
          // The channel's films include the crypto scene: no link from the Apple apps.
          youtubeChannel: null,
        );

  /// Liso's YouTube channel (`youtube.channel`), opened outside the app from Settings and the
  /// film's end screen. The film itself never plays from YouTube. Null hides those links.
  final Uri? youtubeChannel;

  /// Whether the film can be offered at all: switched on and at least one cut.
  bool get available => enabled && (landscape != null || portrait != null);

  /// `1:42` for 102 seconds.
  String get durationLabel {
    final m = durationSeconds ~/ 60;
    final s = (durationSeconds % 60).toString().padLeft(2, '0');
    return '$m:$s';
  }

  /// Parses `film.json`'s text. Null for anything that isn't a usable config (bad JSON, no
  /// schema, a newer schema with an unknown shape), so the caller keeps its previous copy.
  /// `enabled: false` is honoured at any schema, even without cuts.
  static FilmConfig? tryParse(String text) {
    if (text.length > kFilmConfigMaxBytes) return null;
    try {
      return fromJson(jsonDecode(text));
    } on FormatException {
      return null;
    }
  }

  static FilmConfig? fromJson(Object? json) {
    if (json is! Map) return null;
    final schema = _positiveInt(json['schema']);
    if (schema == null) return null;
    final enabled = json['enabled'] is bool ? json['enabled'] as bool : true;
    final version = json['version'] is String ? json['version'] as String : '';
    final duration =
        _positiveInt(json['duration_s']) ?? kBundledFilm.durationSeconds;
    final youtube = json['youtube'];
    final channel = youtube is Map ? _youtubeUri(youtube['channel']) : null;
    if (!enabled) {
      return FilmConfig(
        schema: schema,
        enabled: false,
        version: version,
        durationSeconds: duration,
        youtubeChannel: channel,
      );
    }
    final landscape = FilmCut.parse(json['landscape'], portrait: false);
    final portrait = FilmCut.parse(json['portrait'], portrait: true);
    if (landscape == null && portrait == null) return null;
    final apple = json['apple'];
    final appleLandscape = apple is Map
        ? FilmCut.parse(apple['landscape'], portrait: false)
        : null;
    final applePortrait = apple is Map
        ? FilmCut.parse(apple['portrait'], portrait: true)
        : null;
    return FilmConfig(
      schema: schema,
      enabled: true,
      version: version,
      durationSeconds: duration,
      landscape: landscape,
      portrait: portrait,
      appleLandscape: appleLandscape,
      applePortrait: applePortrait,
      youtubeChannel: channel,
    );
  }

  Map<String, Object?> toJson() => {
    'schema': schema,
    'enabled': enabled,
    'version': version,
    'duration_s': durationSeconds,
    'landscape': landscape?.toJson(),
    'portrait': portrait?.toJson(),
    if (appleLandscape != null || applePortrait != null)
      'apple': {
        'landscape': appleLandscape?.toJson(),
        'portrait': applePortrait?.toJson(),
      },
    'youtube': youtubeChannel == null ? null : {'channel': '$youtubeChannel'},
  };

  String encode() => jsonEncode(toJson());
}

/// Where the film plays on this device.
enum FilmTarget {
  /// iOS and macOS (AVPlayer): HEVC when offered, else H.264. AVPlayer can't play WebM.
  apple,

  /// Android (ExoPlayer): H.264. WebM/VP9 support varies by device, so it isn't used.
  android,

  /// Flutter web (an HTML video element): WebM when the browser says it plays it, else H.264.
  web,

  /// Windows and Linux, which have no video_player implementation: the browser plays it.
  browser,
}

/// A phone held upright gets the 9:16 cut; everything else 16:9 (the website's film rule).
bool filmUpright(Size screen) =>
    screen.height > screen.width && screen.width <= 600;

/// The file to play for a target and screen.
class FilmChoice {
  const FilmChoice({
    required this.video,
    required this.mp4,
    required this.poster,
    required this.portrait,
    required this.aspectRatio,
    required this.inApp,
  });

  /// The preferred file for this platform.
  final Uri video;

  /// The H.264 file, tried when [video] is another format and fails, and the one opened in a
  /// browser.
  final Uri mp4;
  final Uri? poster;
  final bool portrait;
  final double aspectRatio;

  /// False on targets without an in-app player: open [mp4] in the browser.
  final bool inApp;

  /// The files to try in order: [video], then [mp4] when it differs.
  List<Uri> get candidates => video == mp4 ? [video] : [video, mp4];
}

/// Picks the cut (upright phones get portrait when the config has it) and the format for
/// [target]. Null when the config offers nothing to play.
FilmChoice? chooseFilm(
  FilmConfig config, {
  required FilmTarget target,
  required Size screen,
  bool webmSupported = false,
}) {
  if (!config.available) return null;
  final wantPortrait = filmUpright(screen);
  final cut = wantPortrait
      ? (config.portrait ?? config.landscape)
      : (config.landscape ?? config.portrait);
  if (cut == null) return null;
  final video = switch (target) {
    FilmTarget.apple => cut.hevc ?? cut.mp4,
    FilmTarget.web when webmSupported => cut.webm ?? cut.mp4,
    _ => cut.mp4,
  };
  return FilmChoice(
    video: video,
    mp4: cut.mp4,
    poster: cut.poster,
    portrait: cut.height > cut.width,
    aspectRatio: cut.aspectRatio,
    inApp: target != FilmTarget.browser,
  );
}

Uri? _httpsUri(Object? v) {
  if (v is! String || v.isEmpty) return null;
  final u = Uri.tryParse(v);
  if (u == null || u.scheme != 'https' || u.host.isEmpty) return null;
  return u;
}

/// An https link on YouTube's own hosts only, so a tampered config can't send people elsewhere.
Uri? _youtubeUri(Object? v) {
  final u = _httpsUri(v);
  const hosts = {'youtube.com', 'www.youtube.com', 'm.youtube.com', 'youtu.be'};
  return u != null && hosts.contains(u.host) ? u : null;
}

int? _positiveInt(Object? v) => switch (v) {
  final int i when i > 0 => i,
  final double d when d > 0 && d == d.roundToDouble() => d.toInt(),
  _ => null,
};
