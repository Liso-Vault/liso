// SPDX-License-Identifier: AGPL-3.0-only
// The intro film's remote config: parsing film.json, caching it, and picking the file per
// platform and screen.
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:liso/features/film/film_config.dart';
import 'package:liso/features/film/film_service.dart';
import 'package:liso/state/providers.dart';
import 'package:material_ui/material_ui.dart' show Size;

import 'helpers.dart';

const _m = 'https://media.lisovault.com/film';

Map<String, Object?> _sample({
  int schema = 1,
  bool enabled = true,
  bool webm = true,
  bool hevc = true,
}) => {
  'schema': schema,
  'enabled': enabled,
  'version': 'v5',
  'duration_s': 102,
  'updated': '2026-12-04',
  'landscape': {
    'width': 1920,
    'height': 1080,
    'mp4': '$_m/a1-1920x1080.mp4',
    'webm': webm ? '$_m/a1-1920x1080.webm' : null,
    'hevc': hevc ? '$_m/a1-1920x1080-hevc.mp4' : null,
    'poster': '$_m/a1-1920x1080-poster.jpg',
    'bitrate': 6000, // unknown field
  },
  'portrait': {
    'width': 1080,
    'height': 1920,
    'mp4': '$_m/b2-1080x1920.mp4',
    'webm': webm ? '$_m/b2-1080x1920.webm' : null,
    'hevc': hevc ? '$_m/b2-1080x1920-hevc.mp4' : null,
    'poster': '$_m/b2-1080x1920-poster.jpg',
  },
  'youtube': null,
  'chapters': [
    {'t': 0, 'title': 'Intro'},
  ], // unknown field
};

FilmConfig _parse(Object? json) => FilmConfig.tryParse(jsonEncode(json))!;

const _phone = Size(390, 844);
const _phoneLandscape = Size(844, 390);
const _desktop = Size(1440, 900);

void main() {
  group('FilmConfig.tryParse', () {
    test('reads a valid config and ignores unknown fields', () {
      final c = _parse(_sample());
      expect(c.schema, 1);
      expect(c.enabled, isTrue);
      expect(c.available, isTrue);
      expect(c.version, 'v5');
      expect(c.durationSeconds, 102);
      expect(c.durationLabel, '1:42');
      expect(c.landscape!.mp4, Uri.parse('$_m/a1-1920x1080.mp4'));
      expect(c.landscape!.webm, Uri.parse('$_m/a1-1920x1080.webm'));
      expect(c.landscape!.hevc, Uri.parse('$_m/a1-1920x1080-hevc.mp4'));
      expect(c.landscape!.poster, Uri.parse('$_m/a1-1920x1080-poster.jpg'));
      expect(c.landscape!.aspectRatio, closeTo(16 / 9, 0.001));
      expect(c.portrait!.mp4, Uri.parse('$_m/b2-1080x1920.mp4'));
      expect(c.portrait!.aspectRatio, closeTo(9 / 16, 0.001));
    });

    test('round-trips through the device cache', () {
      final c = _parse(_sample());
      final again = FilmConfig.tryParse(c.encode())!;
      expect(again.encode(), c.encode());
    });

    test('optional fields may be missing or null', () {
      final c = _parse({
        'schema': 1,
        'landscape': {'mp4': '$_m/x.mp4', 'webm': null},
      });
      expect(c.enabled, isTrue, reason: 'enabled defaults to true');
      expect(c.available, isTrue);
      expect(c.portrait, isNull);
      expect(c.landscape!.webm, isNull);
      expect(c.landscape!.hevc, isNull);
      expect(c.landscape!.poster, isNull);
      expect(c.landscape!.width, 1920);
      expect(c.landscape!.height, 1080);
      expect(c.durationSeconds, kBundledFilm.durationSeconds);
    });

    test('a cut without mp4, or with a non-https link, is dropped', () {
      expect(
        FilmConfig.tryParse(
          jsonEncode({
            'schema': 1,
            'landscape': {'webm': '$_m/x.webm'},
          }),
        ),
        isNull,
      );
      expect(
        FilmConfig.tryParse(
          jsonEncode({
            'schema': 1,
            'landscape': {'mp4': 'http://media.lisovault.com/x.mp4'},
          }),
        ),
        isNull,
      );
      final c = _parse({
        'schema': 1,
        'landscape': {
          'mp4': '$_m/x.mp4',
          'poster': 'javascript:alert(1)',
          'hevc': 'file:///etc/passwd',
        },
      });
      expect(c.landscape!.poster, isNull);
      expect(c.landscape!.hevc, isNull);
    });

    test('enabled:false hides the film, with or without cuts', () {
      final off = _parse(_sample(enabled: false));
      expect(off.enabled, isFalse);
      expect(off.available, isFalse);
      final bare = _parse({'schema': 1, 'enabled': false});
      expect(bare.available, isFalse);
      // Honoured at a newer schema too.
      expect(_parse({'schema': 7, 'enabled': false}).available, isFalse);
    });

    test('bad JSON and wrong shapes give null (keep the previous copy)', () {
      for (final text in [
        '',
        '{',
        'null',
        '[]',
        '"film"',
        '{"enabled":true}',
        '{"schema":"1","landscape":{"mp4":"$_m/x.mp4"}}',
        '{"schema":0,"landscape":{"mp4":"$_m/x.mp4"}}',
        '<!DOCTYPE html><html>404</html>',
      ]) {
        expect(FilmConfig.tryParse(text), isNull, reason: text);
      }
      expect(
        FilmConfig.tryParse('{"schema":1,"pad":"${'x' * 70000}"}'),
        isNull,
        reason: 'over the size cap',
      );
    });

    test('schema 2: same shape is read, unknown shape falls back', () {
      final same = _parse(_sample(schema: 2));
      expect(same.schema, 2);
      expect(same.available, isTrue);
      expect(
        FilmConfig.tryParse(
          jsonEncode({
            'schema': 2,
            'enabled': true,
            'cuts': [
              {'ratio': '16:9', 'url': '$_m/x.mp4'},
            ],
          }),
        ),
        isNull,
      );
    });

    test(
      'youtube.channel: read on YouTube hosts only, cached, kept when disabled',
      () {
        Map<String, Object?> withYt(Object? yt, {bool enabled = true}) => {
          ..._sample(enabled: enabled),
          'youtube': yt,
        };
        final ok = FilmConfig.fromJson(
          withYt({
            'channel': 'https://www.youtube.com/@lisovault',
            'film': 'https://www.youtube.com/watch?v=cffQp1UAcog',
          }),
        )!;
        expect(
          ok.youtubeChannel,
          Uri.parse('https://www.youtube.com/@lisovault'),
        );
        expect(
          FilmConfig.tryParse(ok.encode())!.youtubeChannel,
          ok.youtubeChannel,
        );
        expect(FilmConfig.fromJson(withYt(null))!.youtubeChannel, isNull);
        expect(
          FilmConfig.fromJson(withYt('https://www.youtube.com/@lisovault'))!
              .youtubeChannel,
          isNull,
        );
        for (final bad in [
          'http://www.youtube.com/@lisovault',
          'https://evil.example/@lisovault',
          'https://youtube.com.evil.example/x',
          'javascript:alert(1)',
        ]) {
          expect(
            FilmConfig.fromJson(withYt({'channel': bad}))!.youtubeChannel,
            isNull,
            reason: bad,
          );
        }
        final off = FilmConfig.fromJson(
          withYt({'channel': 'https://youtu.be/cffQp1UAcog'}, enabled: false),
        )!;
        expect(off.available, isFalse);
        expect(off.youtubeChannel, Uri.parse('https://youtu.be/cffQp1UAcog'));
        expect(kBundledFilm.youtubeChannel?.host, 'www.youtube.com');
      },
    );

    test('the bundled fallback is usable and https-only', () {
      expect(kBundledFilm.available, isTrue);
      expect(kBundledFilm.durationLabel, '2:04');
      for (final cut in [kBundledFilm.landscape!, kBundledFilm.portrait!]) {
        expect(cut.mp4.scheme, 'https');
        expect(cut.mp4.host, 'media.lisovault.com');
      }
      expect(kFilmConfigUrl, 'https://lisovault.com/app/film.json');
    });
  });

  group('Apple cut (no crypto scene on the App Store)', () {
    test('Apple devices see no film until film.json has an apple cut', () {
      final c = FilmConfig.tryParse(jsonEncode(_sample()))!;
      expect(c.available, isTrue);
      final apple = c.forTarget(FilmTarget.apple);
      expect(apple.available, isFalse);
      expect(apple.youtubeChannel, isNull);
      expect(c.forTarget(FilmTarget.android).available, isTrue);
      expect(kBundledFilm.forTarget(FilmTarget.apple).available, isFalse);
    });

    test('Apple devices play only the apple cut, and it round-trips', () {
      final json = _sample();
      json['apple'] = {
        'landscape': {
          'width': 1920,
          'height': 1080,
          'mp4': 'https://media.lisovault.com/film/apple-1920x1080.mp4',
        },
      };
      final c = FilmConfig.tryParse(jsonEncode(json))!;
      final apple = c.forTarget(FilmTarget.apple);
      expect(apple.available, isTrue);
      expect('${apple.landscape!.mp4}', contains('apple-1920x1080'));
      expect(apple.portrait, isNull);
      expect(FilmConfig.tryParse(c.encode())!.appleLandscape, isNotNull);
      expect(
        '${c.forTarget(FilmTarget.web).landscape!.mp4}',
        isNot(contains('apple')),
      );
    });
  });

  group('filmUpright', () {
    test('only an upright phone-width screen gets the 9:16 cut', () {
      expect(filmUpright(_phone), isTrue);
      expect(filmUpright(const Size(600, 960)), isTrue);
      expect(filmUpright(_phoneLandscape), isFalse);
      expect(filmUpright(const Size(601, 1000)), isFalse, reason: 'tablet');
      expect(filmUpright(const Size(820, 1180)), isFalse, reason: 'iPad');
      expect(filmUpright(_desktop), isFalse);
      expect(filmUpright(const Size(500, 500)), isFalse, reason: 'square');
    });
  });

  group('chooseFilm', () {
    final full = _parse(_sample());
    final plain = _parse(_sample(webm: false, hevc: false));

    test('iOS/macOS: HEVC when offered, else H.264; never WebM', () {
      final a = chooseFilm(full, target: FilmTarget.apple, screen: _desktop)!;
      expect(a.video, full.landscape!.hevc);
      expect(a.candidates, [full.landscape!.hevc, full.landscape!.mp4]);
      final b = chooseFilm(
        plain,
        target: FilmTarget.apple,
        screen: _desktop,
        webmSupported: true,
      )!;
      expect(b.video, plain.landscape!.mp4);
      expect(b.candidates, [plain.landscape!.mp4]);
      expect(b.inApp, isTrue);
    });

    test('Android: H.264 even when WebM and HEVC are offered', () {
      final c = chooseFilm(full, target: FilmTarget.android, screen: _phone)!;
      expect(c.video, full.portrait!.mp4);
      expect(c.portrait, isTrue);
      expect(c.inApp, isTrue);
    });

    test('web: WebM only when the browser plays it, else H.264', () {
      final yes = chooseFilm(
        full,
        target: FilmTarget.web,
        screen: _desktop,
        webmSupported: true,
      )!;
      expect(yes.video, full.landscape!.webm);
      expect(yes.candidates.last, full.landscape!.mp4);
      final no = chooseFilm(full, target: FilmTarget.web, screen: _desktop)!;
      expect(no.video, full.landscape!.mp4);
      final none = chooseFilm(
        plain,
        target: FilmTarget.web,
        screen: _desktop,
        webmSupported: true,
      )!;
      expect(none.video, plain.landscape!.mp4);
    });

    test('Windows/Linux: the H.264 file opens in the browser', () {
      final c = chooseFilm(full, target: FilmTarget.browser, screen: _desktop)!;
      expect(c.inApp, isFalse);
      expect(c.mp4, full.landscape!.mp4);
    });

    test('orientation: upright phone gets portrait, else landscape', () {
      final p = chooseFilm(full, target: FilmTarget.android, screen: _phone)!;
      expect(p.mp4, full.portrait!.mp4);
      expect(p.poster, full.portrait!.poster);
      expect(p.aspectRatio, closeTo(9 / 16, 0.001));
      final l = chooseFilm(
        full,
        target: FilmTarget.android,
        screen: _phoneLandscape,
      )!;
      expect(l.mp4, full.landscape!.mp4);
      expect(l.portrait, isFalse);
    });

    test('a missing cut falls back to the other one', () {
      final landscapeOnly = _parse({
        'schema': 1,
        'landscape': {'mp4': '$_m/l.mp4'},
      });
      expect(
        chooseFilm(
          landscapeOnly,
          target: FilmTarget.android,
          screen: _phone,
        )!.mp4,
        Uri.parse('$_m/l.mp4'),
      );
      final portraitOnly = _parse({
        'schema': 1,
        'portrait': {'mp4': '$_m/p.mp4'},
      });
      expect(
        chooseFilm(
          portraitOnly,
          target: FilmTarget.android,
          screen: _desktop,
        )!.mp4,
        Uri.parse('$_m/p.mp4'),
      );
    });

    test('nothing to play when switched off', () {
      expect(
        chooseFilm(
          _parse(_sample(enabled: false)),
          target: FilmTarget.apple,
          screen: _phone,
        ),
        isNull,
      );
    });
  });

  group('FilmConfigNotifier', () {
    Future<(ProviderContainer, List<Uri>)> make(
      List<String?> responses, {
      Map<String, Object> prefs = const {},
    }) async {
      final p = await testPrefs(prefs);
      final calls = <Uri>[];
      var i = 0;
      final c = ProviderContainer(
        overrides: [
          prefsProvider.overrideWithValue(p),
          filmConfigFetchProvider.overrideWithValue((uri) async {
            calls.add(uri);
            return i < responses.length ? responses[i++] : null;
          }),
        ],
      );
      addTearDown(c.dispose);
      return (c, calls);
    }

    test(
      'first launch uses the bundled copy, then caches a fetched one',
      () async {
        final (c, calls) = await make([jsonEncode(_sample())]);
        expect(c.read(filmConfigProvider).encode(), kBundledFilm.encode());
        final got = await c.read(filmConfigProvider.notifier).refresh();
        expect(calls, [Uri.parse(kFilmConfigUrl)]);
        expect(got.landscape!.mp4, Uri.parse('$_m/a1-1920x1080.mp4'));
        expect(c.read(filmConfigProvider).encode(), got.encode());
        final prefs = c.read(prefsProvider);
        expect(prefs.filmConfigCache, got.encode());
        expect(prefs.filmConfigFetchedAt, greaterThan(0));
        // Fresh copy: no second request.
        await c.read(filmConfigProvider.notifier).refresh();
        expect(calls, hasLength(1));
      },
    );

    test('the saved copy is used on the next launch', () async {
      final saved = _parse(_sample(enabled: false)).encode();
      final (c, calls) = await make(
        const [],
        prefs: {
          'film_config': saved,
          'film_config_fetched_at': DateTime.now().millisecondsSinceEpoch,
        },
      );
      expect(c.read(filmConfigProvider).available, isFalse);
      await c.read(filmConfigProvider.notifier).refresh();
      expect(calls, isEmpty);
    });

    test('a failed or broken fetch keeps the last good copy', () async {
      final saved = _parse(_sample()).encode();
      final (c, calls) = await make(
        ['<html>oops</html>'],
        prefs: {'film_config': saved, 'film_config_fetched_at': 1},
      );
      final got = await c.read(filmConfigProvider.notifier).refresh();
      expect(calls, hasLength(1));
      expect(got.encode(), saved);
      expect(c.read(prefsProvider).filmConfigFetchedAt, 1);
      // Not retried right away after a failure.
      await c.read(filmConfigProvider.notifier).refresh();
      expect(calls, hasLength(1));
    });

    test('enabled:false from the website switches the film off', () async {
      final (c, _) = await make([
        jsonEncode({'schema': 1, 'enabled': false}),
      ]);
      expect(c.read(filmConfigProvider).available, isTrue);
      await c.read(filmConfigProvider.notifier).refresh();
      expect(c.read(filmConfigProvider).available, isFalse);
      expect(
        FilmConfig.tryParse(c.read(prefsProvider).filmConfigCache)!.available,
        isFalse,
      );
    });

    test('concurrent refreshes share one request', () async {
      final (c, calls) = await make([jsonEncode(_sample())]);
      final n = c.read(filmConfigProvider.notifier);
      await Future.wait([n.refresh(), n.refresh(), n.refresh()]);
      expect(calls, hasLength(1));
    });
  });
}
