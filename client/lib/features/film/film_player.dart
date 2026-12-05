// SPDX-License-Identifier: AGPL-3.0-only
// The intro film, full screen in the app's own player (adapted from Casama's IntroFilmPlayer):
// poster while it loads, play/pause, scrubbing, sound, replay at the end, close, and on failure
// Try Again or Open in Browser. Esc closes, Space pauses, arrows skip 5 s. Nothing plays until the
// user taps a film entry point.
import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:video_player/video_player.dart';

import '../../l10n/l10n.dart';
import '../../ui/snack.dart';
import 'film_config.dart';
import 'film_service.dart';

/// Opens [uri] in the system browser. False when nothing could open it.
Future<bool> openFilmInBrowser(Uri uri) async {
  try {
    return await launchUrl(uri, mode: LaunchMode.externalApplication);
  } on Object {
    return false;
  }
}

/// Makes the player for a film file (tests swap it; null = the real video_player).
final filmControllerFactoryProvider =
    Provider<VideoPlayerController Function(Uri film)?>((ref) => null);

/// Plays the film: in the app's player, or in the browser on Windows and Linux. Refreshes a
/// stale config first (short timeout, falls back to the saved copy). Says whether it got going,
/// so the empty vault's card stays when it couldn't (offline, say).
Future<bool> showFilm(BuildContext context, WidgetRef ref) async {
  final target = currentFilmTarget();
  final screen = MediaQuery.sizeOf(context);
  if (target == FilmTarget.browser) {
    final config = await ref.read(filmConfigProvider.notifier).refresh();
    final choice = chooseFilm(config, target: target, screen: screen);
    if (choice == null) return false;
    final opened = await openFilmInBrowser(choice.mp4);
    if (!opened && context.mounted) showSnack(context, t('film_failed'));
    return opened;
  }
  final notifier = ref.read(filmConfigProvider.notifier);
  final controllerFor = ref.read(filmControllerFactoryProvider);
  Uri? youtube;
  final played = await Navigator.of(context, rootNavigator: true).push<bool>(
    PageRouteBuilder<bool>(
      opaque: true,
      transitionDuration: const Duration(milliseconds: 220),
      reverseTransitionDuration: const Duration(milliseconds: 180),
      pageBuilder: (_, _, _) => FilmPlayerScreen(
        controllerFor: controllerFor,
        youtubeChannel: () => youtube,
        resolve: () async {
          final config = await notifier.refresh();
          youtube = config.youtubeChannel;
          return chooseFilm(
            config,
            target: target,
            screen: screen,
            webmSupported: browserPlaysWebm(),
          );
        },
      ),
      transitionsBuilder: (_, animation, _, child) =>
          FadeTransition(opacity: animation, child: child),
    ),
  );
  return played ?? false;
}

/// Full screen on black (the film is dark in every theme). Pops true once it played.
class FilmPlayerScreen extends StatefulWidget {
  const FilmPlayerScreen({
    super.key,
    required this.resolve,
    this.controllerFor,
    this.youtubeChannel,
  });

  /// The file to play (null: nothing to play, so the screen closes).
  final Future<FilmChoice?> Function() resolve;

  /// Tests pass a player of their own.
  final VideoPlayerController Function(Uri film)? controllerFor;

  /// Liso's YouTube channel from film.json, for the end screen's "More on YouTube" (opens
  /// outside the app). Null hides the button.
  final Uri? Function()? youtubeChannel;

  @override
  State<FilmPlayerScreen> createState() => _FilmPlayerScreenState();
}

class _FilmPlayerScreenState extends State<FilmPlayerScreen> {
  FilmChoice? _choice;
  VideoPlayerController? _c;
  var _failed = false;
  var _ended = false;
  var _controls = true;
  var _played = false;
  var _disposed = false;
  Timer? _hide;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    final old = _c;
    old?.removeListener(_tick);
    if (mounted) {
      setState(() {
        _c = null;
        _failed = false;
        _ended = false;
        _controls = true;
      });
    }
    await old?.dispose();
    final choice = _choice ??= await widget.resolve();
    if (_disposed || !mounted) return;
    if (choice == null) {
      Navigator.of(context).pop(false);
      return;
    }
    setState(() {});
    // The preferred format first, then the H.264 file if that one fails.
    for (final uri in choice.candidates) {
      final c =
          widget.controllerFor?.call(uri) ??
          VideoPlayerController.networkUrl(uri);
      try {
        await c.initialize().timeout(const Duration(seconds: 20));
      } on Object {
        await c.dispose();
        continue;
      }
      if (_disposed) {
        await c.dispose();
        return;
      }
      c.addListener(_tick);
      setState(() => _c = c);
      await _start(c);
      return;
    }
    if (!_disposed) setState(() => _failed = true);
  }

  /// Starts with sound. A browser that no longer counts the tap as a user gesture refuses; then
  /// the film waits paused on its first frame for one more tap on Play.
  Future<void> _start(VideoPlayerController c) async {
    try {
      await c.play();
      _played = true;
      _scheduleHide();
    } on Object {
      if (mounted) setState(() => _controls = true);
    }
  }

  void _tick() {
    final c = _c;
    if (c == null || _disposed) return;
    final v = c.value;
    if (v.hasError) {
      c.removeListener(_tick);
      setState(() {
        _c = null;
        _failed = true;
      });
      unawaited(c.dispose());
      return;
    }
    if (v.isPlaying) _played = true;
    final total = v.duration.inMilliseconds;
    final ended =
        total > 0 && !v.isPlaying && v.position.inMilliseconds >= total - 300;
    setState(() {
      if (ended != _ended) {
        _ended = ended;
        if (ended) _controls = true;
      }
    });
  }

  void _scheduleHide() {
    _hide?.cancel();
    _hide = Timer(const Duration(milliseconds: 2500), () {
      if (mounted && (_c?.value.isPlaying ?? false)) {
        setState(() => _controls = false);
      }
    });
  }

  void _toggleControls() {
    setState(() => _controls = !_controls);
    if (_controls) _scheduleHide();
  }

  Future<void> _playPause() async {
    final c = _c;
    if (c == null) return;
    if (_ended) {
      await c.seekTo(Duration.zero);
      await _start(c);
    } else if (c.value.isPlaying) {
      await c.pause();
      _hide?.cancel();
      if (mounted) setState(() => _controls = true);
    } else {
      await _start(c);
    }
  }

  Future<void> _seekBy(int seconds) async {
    final c = _c;
    if (c == null) return;
    final v = c.value;
    var to = v.position + Duration(seconds: seconds);
    if (to < Duration.zero) to = Duration.zero;
    if (to > v.duration) to = v.duration;
    await c.seekTo(to);
    if (mounted) setState(() => _controls = true);
    _scheduleHide();
  }

  Future<void> _toggleSound() async {
    final c = _c;
    if (c == null) return;
    await c.setVolume(c.value.volume > 0 ? 0 : 1);
    _scheduleHide();
  }

  void _close() => Navigator.of(context).pop(_played);

  Future<void> _openInBrowser() async {
    final uri = _choice?.mp4;
    if (uri == null) return;
    await _c?.pause();
    final ok = await openFilmInBrowser(uri);
    if (!ok && mounted) showSnack(context, t('film_failed'));
  }

  @override
  void dispose() {
    _disposed = true;
    _hide?.cancel();
    _c?.removeListener(_tick);
    unawaited(_c?.dispose());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = _c;
    final choice = _choice;
    final playing = c?.value.isPlaying ?? false;
    final muted = (c?.value.volume ?? 1) == 0;
    final text = Theme.of(context).textTheme;
    Widget round(
      IconData icon,
      String tip,
      VoidCallback onTap, {
      Key? key,
      double size = 22,
    }) => IconButton(
      key: key,
      tooltip: tip,
      onPressed: onTap,
      icon: Icon(icon, size: size, color: Colors.white),
      style: IconButton.styleFrom(
        backgroundColor: Colors.black.withValues(alpha: 0.45),
        padding: EdgeInsets.all(size > 24 ? 16 : 8),
      ),
    );
    final outlined = OutlinedButton.styleFrom(
      foregroundColor: Colors.white,
      backgroundColor: Colors.black.withValues(alpha: 0.45),
      side: const BorderSide(color: Colors.white54),
    );
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.escape): _close,
        const SingleActivator(LogicalKeyboardKey.space): _playPause,
        const SingleActivator(LogicalKeyboardKey.keyK): _playPause,
        const SingleActivator(LogicalKeyboardKey.arrowLeft): () => _seekBy(-5),
        const SingleActivator(LogicalKeyboardKey.arrowRight): () => _seekBy(5),
        const SingleActivator(LogicalKeyboardKey.keyM): _toggleSound,
      },
      child: Focus(
        autofocus: true,
        child: Scaffold(
          key: const Key('film.player'),
          backgroundColor: Colors.black,
          body: Stack(
            fit: StackFit.expand,
            children: [
              if (c != null) ...[
                Center(
                  child: AspectRatio(
                    aspectRatio: c.value.aspectRatio > 0
                        ? c.value.aspectRatio
                        : (choice?.aspectRatio ?? 16 / 9),
                    child: VideoPlayer(c),
                  ),
                ),
                // Its own layer over the picture: on the web the video element takes taps given
                // to a parent.
                Positioned.fill(
                  child: GestureDetector(
                    key: const Key('film.surface'),
                    behavior: HitTestBehavior.opaque,
                    onTap: _toggleControls,
                  ),
                ),
              ] else if (_failed)
                Center(
                  child: SafeArea(
                    child: Padding(
                      padding: const EdgeInsets.all(32),
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 420),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Icon(
                              Symbols.wifi_off_rounded,
                              size: 40,
                              color: Colors.white70,
                            ),
                            const SizedBox(height: 16),
                            Text(
                              t('film_failed'),
                              key: const Key('film.failed'),
                              textAlign: TextAlign.center,
                              style: text.titleMedium?.copyWith(
                                color: Colors.white,
                              ),
                            ),
                            const SizedBox(height: 20),
                            Wrap(
                              spacing: 8,
                              runSpacing: 8,
                              alignment: WrapAlignment.center,
                              children: [
                                FilledButton.icon(
                                  key: const Key('film.retry'),
                                  onPressed: _load,
                                  icon: const Icon(
                                    Symbols.refresh_rounded,
                                    size: 18,
                                  ),
                                  label: Text(t('try_again')),
                                ),
                                if (choice != null)
                                  OutlinedButton.icon(
                                    key: const Key('film.browser'),
                                    style: outlined,
                                    onPressed: _openInBrowser,
                                    icon: const Icon(
                                      Symbols.open_in_new_rounded,
                                      size: 18,
                                    ),
                                    label: Text(t('film_open_in_browser')),
                                  ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                )
              else ...[
                // Loading: the poster, dimmed, under a spinner.
                if (choice?.poster != null)
                  Center(
                    child: AspectRatio(
                      aspectRatio: choice!.aspectRatio,
                      child: Opacity(
                        opacity: 0.6,
                        child: Image.network(
                          '${choice.poster}',
                          key: const Key('film.poster'),
                          fit: BoxFit.contain,
                          errorBuilder: (_, _, _) => const SizedBox.shrink(),
                        ),
                      ),
                    ),
                  ),
                const Center(
                  child: CircularProgressIndicator(color: Colors.white),
                ),
              ],
              // The controls fade out while it plays and come back on a tap, a pause or the end.
              if (c != null)
                IgnorePointer(
                  ignoring: !_controls,
                  child: AnimatedOpacity(
                    opacity: _controls ? 1 : 0,
                    duration: const Duration(milliseconds: 200),
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        Align(
                          // The end buttons sit low, so the film's last frame stays clear.
                          alignment: _ended
                              ? const Alignment(0, 0.78)
                              : Alignment.center,
                          child: _ended
                              ? Wrap(
                                  spacing: 8,
                                  runSpacing: 8,
                                  alignment: WrapAlignment.center,
                                  children: [
                                    FilledButton.icon(
                                      key: const Key('film.replay'),
                                      onPressed: _playPause,
                                      icon: const Icon(
                                        Symbols.replay_rounded,
                                        size: 18,
                                      ),
                                      label: Text(t('film_replay')),
                                    ),
                                    if (widget.youtubeChannel?.call()
                                        case final yt?)
                                      OutlinedButton.icon(
                                        key: const Key('film.youtube'),
                                        style: outlined,
                                        onPressed: () async {
                                          if (!await openFilmInBrowser(yt) &&
                                              context.mounted) {
                                            showSnack(
                                              context,
                                              t('youtube_open_failed'),
                                            );
                                          }
                                        },
                                        icon: const Icon(
                                          Symbols.smart_display_rounded,
                                          size: 18,
                                        ),
                                        label: Text(t('film_more_on_youtube')),
                                      ),
                                    OutlinedButton.icon(
                                      key: const Key('film.done'),
                                      style: outlined,
                                      onPressed: _close,
                                      icon: const Icon(
                                        Symbols.close_rounded,
                                        size: 18,
                                      ),
                                      label: Text(t('close')),
                                    ),
                                  ],
                                )
                              : round(
                                  playing
                                      ? Symbols.pause_rounded
                                      : Symbols.play_arrow_rounded,
                                  playing
                                      ? t('preview_pause')
                                      : t('preview_play'),
                                  _playPause,
                                  key: const Key('film.play_pause'),
                                  size: 36,
                                ),
                        ),
                        Positioned(
                          left: 0,
                          right: 0,
                          bottom: 0,
                          child: SafeArea(
                            top: false,
                            child: Padding(
                              padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                              child: Row(
                                children: [
                                  _Clock(c.value.position),
                                  const SizedBox(width: 12),
                                  Expanded(
                                    child: VideoProgressIndicator(
                                      c,
                                      key: const Key('film.scrubber'),
                                      allowScrubbing: true,
                                      padding: const EdgeInsets.symmetric(
                                        vertical: 14,
                                      ),
                                      colors: const VideoProgressColors(
                                        playedColor: Colors.white,
                                        bufferedColor: Colors.white38,
                                        backgroundColor: Colors.white12,
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 12),
                                  _Clock(c.value.duration),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              // Close and sound stay reachable at all times (sound once there's a player).
              Positioned(
                top: 0,
                left: 0,
                right: 0,
                child: SafeArea(
                  bottom: false,
                  child: Padding(
                    padding: const EdgeInsets.all(8),
                    child: Row(
                      children: [
                        round(
                          Symbols.close_rounded,
                          t('close'),
                          _close,
                          key: const Key('film.close'),
                        ),
                        const Spacer(),
                        if (c != null)
                          round(
                            muted
                                ? Symbols.volume_off_rounded
                                : Symbols.volume_up_rounded,
                            muted ? t('preview_unmute') : t('preview_mute'),
                            _toggleSound,
                            key: const Key('film.sound'),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Clock extends StatelessWidget {
  const _Clock(this.d);
  final Duration d;

  @override
  Widget build(BuildContext context) {
    final m = d.inMinutes;
    final s = d.inSeconds.remainder(60).toString().padLeft(2, '0');
    return Text(
      '$m:$s',
      style: const TextStyle(
        color: Colors.white,
        fontSize: 12,
        fontFeatures: [FontFeature.tabularFigures()],
      ),
    );
  }
}
