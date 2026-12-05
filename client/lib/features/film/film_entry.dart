// SPDX-License-Identifier: AGPL-3.0-only
// The intro film's two entry points: a card in the empty vault (new users, closed only by ✕) and a
// permanent row in Settings. Both are hidden when film.json says `enabled: false`, and both
// only show after unlock (never on the lock screen or during setup).
import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:material_ui/material_ui.dart';

import '../../l10n/l10n.dart';
import '../../state/providers.dart';
import '../../ui/snack.dart';
import '../settings/settings_tiles.dart';
import 'film_player.dart';
import 'film_service.dart';

/// Refreshes a stale film config once the entry point is on screen (never during build).
void _refreshSoon(WidgetRef ref) {
  WidgetsBinding.instance.addPostFrameCallback((_) {
    unawaited(
      ref
          .read(filmConfigProvider.notifier)
          .refresh(maxAge: kFilmConfigBackgroundAge),
    );
  });
}

/// "Watch the 1:42 tour" under the empty vault's Add Item button. It stays after the film plays
/// (so it can be rewatched) and goes for good only when the user closes it with ✕.
class FilmTourCard extends ConsumerStatefulWidget {
  const FilmTourCard({super.key});

  @override
  ConsumerState<FilmTourCard> createState() => _FilmTourCardState();
}

class _FilmTourCardState extends ConsumerState<FilmTourCard> {
  late bool _done = ref.read(prefsProvider).filmTourDone;

  @override
  void initState() {
    super.initState();
    if (!_done) _refreshSoon(ref);
  }

  void _finish() {
    ref.read(prefsProvider).filmTourDone = true;
    if (mounted) setState(() => _done = true);
  }

  Future<void> _open() async {
    // Watching never takes the card away; only the ✕ does.
    await showFilm(context, ref);
  }

  @override
  Widget build(BuildContext context) {
    final film = ref.watch(filmConfigProvider);
    if (_done || !film.available) return const SizedBox.shrink();
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Padding(
      padding: const EdgeInsets.only(top: 20),
      child: Material(
        key: const Key('film.tour_card'),
        color: scheme.surfaceContainerHigh,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: BorderSide(color: scheme.outlineVariant.withValues(alpha: 0.5)),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          key: const Key('film.tour_open'),
          onTap: _open,
          child: Padding(
            padding: const EdgeInsetsDirectional.fromSTEB(12, 10, 4, 10),
            child: Row(
              children: [
                Container(
                  width: 36,
                  height: 36,
                  decoration: BoxDecoration(
                    color: scheme.primary,
                    shape: BoxShape.circle,
                  ),
                  alignment: Alignment.center,
                  child: Icon(
                    Symbols.play_arrow_rounded,
                    size: 22,
                    fill: 1,
                    color: scheme.onPrimary,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        t(
                          'film_tour_title',
                          args: {'duration': film.durationLabel},
                        ),
                        style: theme.textTheme.bodyMedium?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        t('film_tour_desc'),
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                IconButton(
                  key: const Key('film.tour_dismiss'),
                  tooltip: t('dismiss'),
                  visualDensity: VisualDensity.compact,
                  icon: Icon(
                    Symbols.close_rounded,
                    size: 18,
                    color: scheme.onSurfaceVariant,
                  ),
                  onPressed: _finish,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Settings → "Watch the Intro Film". The parent shows it only while
/// `ref.watch(filmConfigProvider).available`.
class FilmSettingsRow extends ConsumerStatefulWidget {
  const FilmSettingsRow({super.key, required this.pane});

  /// Settings is a side pane (wide screens): no subtitle, like the other rows.
  final bool pane;

  @override
  ConsumerState<FilmSettingsRow> createState() => _FilmSettingsRowState();
}

class _FilmSettingsRowState extends ConsumerState<FilmSettingsRow> {
  @override
  void initState() {
    super.initState();
    _refreshSoon(ref);
  }

  @override
  Widget build(BuildContext context) {
    final film = ref.watch(filmConfigProvider);
    return SettingsRow(
      tileKey: const Key('settings.film'),
      icon: Symbols.play_circle_rounded,
      title: t('film_watch_intro'),
      subtitle: widget.pane
          ? null
          : t('film_watch_intro_desc', args: {'duration': film.durationLabel}),
      badgeColor: SettingsAccent.violet(context),
      pane: widget.pane,
      onTap: () => showFilm(context, ref),
    );
  }
}

/// Settings → "Liso on YouTube": opens the channel from film.json outside the app. Hidden when
/// the config has no channel.
class YouTubeSettingsRow extends ConsumerWidget {
  const YouTubeSettingsRow({super.key, required this.pane});

  /// Settings is a side pane (wide screens): no subtitle, like the other rows.
  final bool pane;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final channel = ref.watch(filmConfigProvider).youtubeChannel;
    if (channel == null) return const SizedBox.shrink();
    return SettingsRow(
      tileKey: const Key('settings.youtube'),
      icon: Symbols.smart_display_rounded,
      title: t('youtube_channel'),
      subtitle: pane ? null : t('youtube_channel_desc'),
      badgeColor: SettingsAccent.violet(context),
      pane: pane,
      onTap: () async {
        if (!await openFilmInBrowser(channel) && context.mounted) {
          showSnack(context, t('youtube_open_failed'));
        }
      },
    );
  }
}
