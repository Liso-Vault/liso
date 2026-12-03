// SPDX-License-Identifier: AGPL-3.0-only
// Pictures, SVG, PDF and audio/video previews, ported from Casama's preview_body, chat_pdf and
// chat_video. Images and PDFs render from memory (PDFium reads the in-memory bytes); SVGs are
// drawn by flutter_svg, which ignores external references (only `data:` images); the media
// player streams from memory through a loopback server or blob URL (see preview_media_source.dart).
import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart'
    show kIsWeb, defaultTargetPlatform, TargetPlatform;
import 'package:flutter/services.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pdfrx/pdfrx.dart';
import 'package:video_player/video_player.dart';

import '../../../l10n/l10n.dart';
import '../../../ui/dialogs.dart';
import 'code_view.dart';
import 'preview_common.dart';
import 'preview_media_source.dart';

/// Off under `flutter test`, where PDFium and the media plugins are not loaded.
final bool mediaPluginsAvailable =
    kIsWeb || !Platform.environment.containsKey('FLUTTER_TEST');

/// video_player has implementations for Android, iOS, macOS and the web only.
bool get inlinePlayerSupported =>
    kIsWeb ||
    defaultTargetPlatform == TargetPlatform.android ||
    defaultTargetPlatform == TargetPlatform.iOS ||
    defaultTargetPlatform == TargetPlatform.macOS;

String formatClock(Duration d) {
  final h = d.inHours;
  final m = d.inMinutes.remainder(60);
  final s = d.inSeconds.remainder(60).toString().padLeft(2, '0');
  return h > 0 ? '$h:${m.toString().padLeft(2, '0')}:$s' : '$m:$s';
}

// ---------------------------------------------------------------------------
// Images
// ---------------------------------------------------------------------------

class ZoomableImage extends StatefulWidget {
  const ZoomableImage({super.key, required this.bytes, required this.onError});
  final Uint8List bytes;
  final WidgetBuilder onError;

  @override
  State<ZoomableImage> createState() => _ZoomableImageState();
}

class _ZoomableImageState extends State<ZoomableImage> {
  int _turns = 0;
  final _ctl = TransformationController();

  @override
  void dispose() {
    _ctl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final compact = PreviewScope.compactOf(context);
    return Stack(
      children: [
        Positioned.fill(
          child: InteractiveViewer(
            transformationController: _ctl,
            maxScale: 8,
            child: Center(
              child: RotatedBox(
                quarterTurns: _turns,
                child: Image.memory(
                  widget.bytes,
                  key: const Key('preview.image'),
                  fit: BoxFit.contain,
                  gaplessPlayback: true,
                  errorBuilder: (c, _, _) => widget.onError(c),
                ),
              ),
            ),
          ),
        ),
        if (!compact)
          PositionedDirectional(
            bottom: 14,
            end: 14,
            child: Row(
              children: [
                IconButton.filledTonal(
                  tooltip: t('preview_reset_zoom'),
                  onPressed: () => _ctl.value = Matrix4.identity(),
                  icon: const Icon(Symbols.fit_screen_rounded),
                ),
                const SizedBox(width: 8),
                IconButton.filledTonal(
                  tooltip: t('preview_rotate'),
                  onPressed: () => setState(() => _turns = (_turns + 1) % 4),
                  icon: const Icon(Symbols.rotate_right_rounded),
                ),
              ],
            ),
          ),
      ],
    );
  }
}

class SvgPreview extends StatefulWidget {
  const SvgPreview({super.key, required this.bytes, required this.onError});
  final Uint8List bytes;
  final WidgetBuilder onError;

  @override
  State<SvgPreview> createState() => _SvgPreviewState();
}

class _SvgPreviewState extends State<SvgPreview> {
  bool _source = false;

  @override
  Widget build(BuildContext context) {
    final compact = PreviewScope.compactOf(context);
    final text = decodePreviewText(widget.bytes);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (!compact)
          PreviewStrip(
            modes: PreviewModeSwitch(
              left: t('preview_rendered'),
              right: t('preview_source'),
              rightSelected: _source,
              onChanged: (v) => setState(() => _source = v),
            ),
          ),
        Expanded(
          child: _source
              ? CodeView(
                  text: text.text,
                  language: 'xml',
                  truncated: text.truncated,
                )
              : InteractiveViewer(
                  maxScale: 8,
                  child: Center(
                    child: Padding(
                      padding: const EdgeInsets.all(16),
                      child: SvgPicture.memory(
                        widget.bytes,
                        key: const Key('preview.svg'),
                        fit: BoxFit.contain,
                        errorBuilder: (c, _, _) => widget.onError(c),
                      ),
                    ),
                  ),
                ),
        ),
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// PDF
// ---------------------------------------------------------------------------

class PdfPreview extends StatefulWidget {
  const PdfPreview({super.key, required this.bytes, required this.onError});
  final Uint8List bytes;
  final WidgetBuilder onError;

  @override
  State<PdfPreview> createState() => _PdfPreviewState();
}

class _PdfPreviewState extends State<PdfPreview> {
  final _ctl = PdfViewerController();
  int _page = 1;
  int _pages = 0;

  // A name for PDFium's in-memory document cache; never the file name.
  late final String _source = 'liso-preview-${identityHashCode(this)}';

  Future<void> _go(int page) async {
    if (!_ctl.isReady || page < 1 || page > _pages) return;
    await _ctl.goToPage(pageNumber: page);
  }

  Future<void> _jump() async {
    final v = await textInputDialog(
      context,
      title: t('preview_go_to_page'),
      label: '1 – $_pages',
      initial: '$_page',
      confirmLabel: t('open'),
      keyboardType: TextInputType.number,
      inputFormatters: [FilteringTextInputFormatter.digitsOnly],
      textInputAction: TextInputAction.go,
    );
    final n = int.tryParse(v?.trim() ?? '');
    if (n != null) await _go(n);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final compact = PreviewScope.compactOf(context);
    final viewer = PdfViewer.data(
      widget.bytes,
      key: const Key('preview.pdf'),
      sourceName: _source,
      controller: _ctl,
      maxSizeToCacheOnMemory: widget.bytes.length,
      passwordProvider: () => textInputDialog(
        context,
        title: t('preview_pdf_password'),
        label: t('password'),
        obscure: true,
        confirmLabel: t('open'),
      ),
      params: PdfViewerParams(
        backgroundColor: scheme.surfaceContainerHighest,
        errorBannerBuilder: (c, _, _, _) => widget.onError(c),
        // Links never open by themselves: internal ones jump, web ones ask first.
        linkHandlerParams: PdfLinkHandlerParams(
          onLinkTap: (link) {
            final url = link.url;
            if (url != null) {
              unawaited(confirmOpenLink(context, url.toString()));
            } else if (link.dest != null) {
              unawaited(_ctl.goToDest(link.dest));
            }
          },
        ),
        onViewerReady: (doc, ctl) {
          if (mounted) {
            setState(() {
              _pages = doc.pages.length;
              _page = ctl.pageNumber ?? 1;
            });
          }
        },
        onPageChanged: (p) {
          if (p != null && mounted) setState(() => _page = p);
        },
      ),
    );
    if (compact) return viewer;
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.equal, meta: true): () =>
            _ctl.zoomUp(),
        const SingleActivator(LogicalKeyboardKey.equal, control: true): () =>
            _ctl.zoomUp(),
        const SingleActivator(LogicalKeyboardKey.minus, meta: true): () =>
            _ctl.zoomDown(),
        const SingleActivator(LogicalKeyboardKey.minus, control: true): () =>
            _ctl.zoomDown(),
      },
      child: Focus(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(child: viewer),
            PreviewStrip(
              modes: TextButton(
                onPressed: _pages > 1 ? _jump : null,
                child: Text(
                  t(
                    'preview_page_of',
                    args: {'page': '$_page', 'pages': '$_pages'},
                  ),
                ),
              ),
              trailing: [
                StripButton(
                  icon: Symbols.chevron_left_rounded,
                  tooltip: t('preview_previous_page'),
                  onPressed: _page > 1 ? () => _go(_page - 1) : null,
                ),
                StripButton(
                  icon: Symbols.chevron_right_rounded,
                  tooltip: t('preview_next_page'),
                  onPressed: _page < _pages ? () => _go(_page + 1) : null,
                ),
                StripButton(
                  icon: Symbols.zoom_out_rounded,
                  tooltip: t('preview_zoom_out'),
                  onPressed: () => _ctl.isReady ? _ctl.zoomDown() : null,
                ),
                StripButton(
                  icon: Symbols.zoom_in_rounded,
                  tooltip: t('preview_zoom_in'),
                  onPressed: () => _ctl.isReady ? _ctl.zoomUp() : null,
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Audio and video
// ---------------------------------------------------------------------------

class MediaPlayerView extends StatefulWidget {
  const MediaPlayerView({
    super.key,
    required this.bytes,
    required this.name,
    required this.mime,
    required this.video,
    required this.onError,
  });
  final Uint8List bytes;
  final String name;
  final String mime;
  final bool video;
  final WidgetBuilder onError;

  @override
  State<MediaPlayerView> createState() => _MediaPlayerViewState();
}

class _MediaPlayerViewState extends State<MediaPlayerView> {
  PreviewMediaSource? _source;
  VideoPlayerController? _ctl;
  bool _failed = false;
  bool _disposed = false;
  bool _controls = true;
  Timer? _hide;

  @override
  void initState() {
    super.initState();
    _init();
  }

  Future<void> _init() async {
    try {
      final source = await createPreviewMediaSource(
        widget.bytes,
        name: widget.name,
        mime: widget.mime,
      );
      if (_disposed) {
        await source.dispose();
        return;
      }
      _source = source;
      final ctl = VideoPlayerController.networkUrl(source.uri);
      _ctl = ctl;
      ctl.addListener(_changed);
      await ctl.initialize();
      if (_disposed) return;
      setState(() {});
    } on Object {
      if (!_disposed) setState(() => _failed = true);
    }
  }

  void _changed() {
    final c = _ctl;
    if (c == null || _disposed) return;
    if (c.value.hasError && !_failed) {
      setState(() => _failed = true);
    } else {
      setState(() {});
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _hide?.cancel();
    final ctl = _ctl;
    final source = _source;
    ctl?.removeListener(_changed);
    // Release the player first, then stop the loopback server / revoke the blob.
    unawaited(() async {
      try {
        await ctl?.dispose();
      } finally {
        await source?.dispose();
      }
    }());
    super.dispose();
  }

  void _scheduleHide() {
    _hide?.cancel();
    if (!widget.video) return;
    _hide = Timer(const Duration(seconds: 3), () {
      if (mounted && (_ctl?.value.isPlaying ?? false)) {
        setState(() => _controls = false);
      }
    });
  }

  Future<void> _playPause() async {
    final c = _ctl;
    if (c == null) return;
    final v = c.value;
    if (v.isPlaying) {
      await c.pause();
    } else {
      if (v.duration > Duration.zero && v.position >= v.duration) {
        await c.seekTo(Duration.zero);
      }
      await c.play();
    }
    _scheduleHide();
  }

  @override
  Widget build(BuildContext context) {
    if (_failed) return widget.onError(context);
    final c = _ctl;
    if (c == null || !c.value.isInitialized) {
      return const Center(child: CircularProgressIndicator());
    }
    final v = c.value;
    final scheme = Theme.of(context).colorScheme;
    final total = v.duration.inMilliseconds.toDouble();
    final pos = v.position.inMilliseconds.clamp(0, total.toInt()).toDouble();
    final onDark = widget.video ? Colors.white : scheme.onSurface;

    final bar = Row(
      children: [
        IconButton(
          key: const Key('preview.media.play'),
          tooltip: v.isPlaying ? t('preview_pause') : t('preview_play'),
          color: onDark,
          onPressed: _playPause,
          icon: Icon(
            v.isPlaying ? Symbols.pause_rounded : Symbols.play_arrow_rounded,
            fill: 1,
          ),
        ),
        Text(
          '${formatClock(v.position)} / ${formatClock(v.duration)}',
          style: Theme.of(context).textTheme.labelSmall?.copyWith(
            color: onDark,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
        Expanded(
          child: Slider(
            value: pos,
            max: total <= 0 ? 1 : total,
            onChanged: total <= 0
                ? null
                : (x) => c.seekTo(Duration(milliseconds: x.round())),
          ),
        ),
        IconButton(
          tooltip: v.volume == 0 ? t('preview_unmute') : t('preview_mute'),
          color: onDark,
          onPressed: () => c.setVolume(v.volume == 0 ? 1 : 0),
          icon: Icon(
            v.volume == 0
                ? Symbols.volume_off_rounded
                : Symbols.volume_up_rounded,
          ),
        ),
        PopupMenuButton<double>(
          tooltip: t('preview_speed'),
          icon: Icon(Symbols.speed_rounded, color: onDark),
          onSelected: c.setPlaybackSpeed,
          itemBuilder: (_) => [
            for (final s in const [0.5, 0.75, 1.0, 1.25, 1.5, 2.0])
              CheckedPopupMenuItem(
                value: s,
                checked: v.playbackSpeed == s,
                child: Text('$s×'),
              ),
          ],
        ),
      ],
    );

    if (!widget.video) {
      return Center(
        key: const Key('preview.audio'),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 560),
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  Symbols.music_note_rounded,
                  size: 72,
                  color: scheme.primary,
                ),
                const SizedBox(height: 16),
                PreviewCard(
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                  child: bar,
                ),
              ],
            ),
          ),
        ),
      );
    }

    final show = _controls || !v.isPlaying;
    return ColoredBox(
      key: const Key('preview.video'),
      color: Colors.black,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () {
          setState(() => _controls = !_controls);
          if (_controls) _scheduleHide();
        },
        child: Stack(
          fit: StackFit.expand,
          children: [
            Center(
              child: AspectRatio(
                aspectRatio: v.aspectRatio <= 0 ? 16 / 9 : v.aspectRatio,
                child: VideoPlayer(c),
              ),
            ),
            AnimatedOpacity(
              opacity: show ? 1 : 0,
              duration: const Duration(milliseconds: 200),
              child: IgnorePointer(
                ignoring: !show,
                child: Align(
                  alignment: Alignment.bottomCenter,
                  child: DecoratedBox(
                    decoration: const BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [Colors.transparent, Colors.black54],
                      ),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(4, 24, 4, 4),
                      child: bar,
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
