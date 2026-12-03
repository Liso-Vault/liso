// SPDX-License-Identifier: AGPL-3.0-only
// Calendar (.ics), contact (.vcf), subtitle (.srt/.vtt), email (.eml), font specimen and
// Lottie views. Ported from Casama's rich_extra_views.dart; the email reader is new and local
// (Casama used its server), and no view sends anything over the network.
import 'dart:math';

import 'package:flutter/services.dart';
import 'package:lottie/lottie.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:material_ui/material_ui.dart';

import '../../../l10n/l10n.dart';
import '../../../ui/widgets.dart';
import 'email_parser.dart';
import 'file_icons.dart';
import 'preview_common.dart';

String _unfold(String text) => text.replaceAll(RegExp(r'\r?\n[ \t]'), '');

String _icsValue(String v) => v
    .replaceAll(r'\n', '\n')
    .replaceAll(r'\N', '\n')
    .replaceAll(r'\,', ',')
    .replaceAll(r'\;', ';')
    .replaceAll(r'\\', r'\');

/// `20240131T090000Z` → `2024-01-31 09:00 UTC`; anything else unchanged.
String formatIcsDate(String v) {
  final m = RegExp(r'^(\d{4})(\d{2})(\d{2})(?:T(\d{2})(\d{2})(\d{2})?(Z)?)?$')
      .firstMatch(v.trim());
  if (m == null) return v;
  final date = '${m.group(1)}-${m.group(2)}-${m.group(3)}';
  if (m.group(4) == null) return date;
  return '$date ${m.group(4)}:${m.group(5)}${m.group(7) != null ? ' UTC' : ''}';
}

List<Map<String, String>> parseIcsEvents(String text) {
  final events = <Map<String, String>>[];
  Map<String, String>? cur;
  for (final raw in _unfold(text).split(RegExp(r'\r?\n'))) {
    final line = raw.trim();
    if (line == 'BEGIN:VEVENT') {
      cur = {};
    } else if (line == 'END:VEVENT') {
      if (cur != null && events.length < 5000) events.add(cur);
      cur = null;
    } else if (cur != null && line.contains(':')) {
      final i = line.indexOf(':');
      final key = line.substring(0, i).split(';').first.toUpperCase();
      final val = _icsValue(line.substring(i + 1));
      cur[key] = cur.containsKey(key) ? '${cur[key]}\n$val' : val;
    }
  }
  return events;
}

class CalendarView extends StatelessWidget {
  const CalendarView({super.key, required this.text});
  final String text;

  @override
  Widget build(BuildContext context) {
    final events = parseIcsEvents(text);
    if (events.isEmpty) return _RawText(text: text);
    final theme = Theme.of(context);
    return ListView.separated(
      key: const Key('preview.calendar'),
      padding: const EdgeInsets.all(12),
      itemCount: events.length,
      separatorBuilder: (_, _) => const SizedBox(height: 10),
      itemBuilder: (_, i) {
        final e = events[i];
        String? organizer = e['ORGANIZER'];
        if (organizer != null &&
            organizer.toLowerCase().startsWith('mailto:')) {
          organizer = organizer.substring(7);
        }
        return PreviewCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(
                    Symbols.calendar_month_rounded,
                    color: theme.colorScheme.primary,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      e['SUMMARY'] ?? tp('preview_event_n', i + 1),
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              if (e['DTSTART'] != null)
                MetaRow(
                  label: t('preview_starts'),
                  value: formatIcsDate(e['DTSTART']!),
                ),
              if (e['DTEND'] != null)
                MetaRow(
                  label: t('preview_ends'),
                  value: formatIcsDate(e['DTEND']!),
                ),
              if (e['LOCATION'] != null)
                MetaRow(label: t('preview_location'), value: e['LOCATION']!),
              if (organizer != null)
                MetaRow(label: t('preview_organizer'), value: organizer),
              if (e['DESCRIPTION'] != null) ...[
                const SizedBox(height: 8),
                SelectableText(
                  e['DESCRIPTION']!,
                  style: theme.textTheme.bodySmall,
                ),
              ],
            ],
          ),
        );
      },
    );
  }
}

List<Map<String, List<String>>> parseVcards(String text) {
  final cards = <Map<String, List<String>>>[];
  Map<String, List<String>>? cur;
  for (final raw in _unfold(text).split(RegExp(r'\r?\n'))) {
    final line = raw.trim();
    if (line.toUpperCase() == 'BEGIN:VCARD') {
      cur = {};
    } else if (line.toUpperCase() == 'END:VCARD') {
      if (cur != null && cards.length < 5000) cards.add(cur);
      cur = null;
    } else if (cur != null && line.contains(':')) {
      final i = line.indexOf(':');
      var key = line.substring(0, i).split(';').first.toUpperCase();
      if (key.contains('.')) key = key.split('.').last; // item1.EMAIL
      if (key == 'PHOTO' || key == 'LOGO' || key == 'SOUND') continue;
      final val = _icsValue(line.substring(i + 1).trim());
      if (val.isNotEmpty) (cur[key] ??= []).add(val);
    }
  }
  return cards;
}

class ContactView extends StatelessWidget {
  const ContactView({super.key, required this.text});
  final String text;

  @override
  Widget build(BuildContext context) {
    final cards = parseVcards(text);
    if (cards.isEmpty) return _RawText(text: text);
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return ListView.separated(
      key: const Key('preview.contact'),
      padding: const EdgeInsets.all(12),
      itemCount: cards.length,
      separatorBuilder: (_, _) => const SizedBox(height: 10),
      itemBuilder: (_, i) {
        final c = cards[i];
        final name =
            c['FN']?.first ??
            c['N']?.first.split(';').where((s) => s.isNotEmpty).join(' ') ??
            tp('preview_contact_n', i + 1);
        final sub = [
          ...?c['TITLE'],
          ...?c['ORG']?.map((o) => o.replaceAll(';', ' ')),
        ];
        return PreviewCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  CircleAvatar(
                    radius: 18,
                    backgroundColor: scheme.primary.withValues(alpha: 0.14),
                    child: Icon(
                      Symbols.person_rounded,
                      size: 18,
                      color: scheme.primary,
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          name,
                          style: theme.textTheme.titleSmall?.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        if (sub.isNotEmpty)
                          Text(
                            sub.join(' · '),
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: scheme.onSurfaceVariant,
                            ),
                          ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              for (final v in c['TEL'] ?? const <String>[])
                MetaRow(label: t('preview_phone'), value: v, copyable: true),
              for (final v in c['EMAIL'] ?? const <String>[])
                MetaRow(label: t('preview_email'), value: v, copyable: true),
              for (final v in c['URL'] ?? const <String>[])
                MetaRow(label: t('preview_web'), value: v, copyable: true),
              for (final v in c['ADR'] ?? const <String>[])
                MetaRow(
                  label: t('preview_address'),
                  value: v
                      .split(';')
                      .where((s) => s.trim().isNotEmpty)
                      .join(', '),
                ),
              for (final v in c['BDAY'] ?? const <String>[])
                MetaRow(label: t('preview_birthday'), value: formatIcsDate(v)),
              for (final v in c['NOTE'] ?? const <String>[])
                MetaRow(label: t('notes'), value: v),
            ],
          ),
        );
      },
    );
  }
}

List<({String time, String text})> parseSubtitles(String text) {
  final cues = <({String time, String text})>[];
  for (final b in text.replaceAll('\r\n', '\n').split(RegExp(r'\n{2,}'))) {
    final lines = b
        .trim()
        .split('\n')
        .map((l) => l.trim())
        .where((l) => l.isNotEmpty)
        .toList();
    if (lines.isEmpty || lines.first.startsWith('WEBVTT')) continue;
    final ti = lines.indexWhere((l) => l.contains('-->'));
    if (ti < 0) continue;
    final caption = lines
        .skip(ti + 1)
        .join('\n')
        .replaceAll(RegExp(r'<[^>]+>'), '');
    if (caption.isNotEmpty) cues.add((time: lines[ti], text: caption));
  }
  return cues;
}

class SubtitleView extends StatefulWidget {
  const SubtitleView({super.key, required this.text});
  final String text;

  @override
  State<SubtitleView> createState() => _SubtitleViewState();
}

class _SubtitleViewState extends State<SubtitleView> {
  late final _cues = parseSubtitles(widget.text);
  String _q = '';

  @override
  Widget build(BuildContext context) {
    if (_cues.isEmpty) return _RawText(text: widget.text);
    final theme = Theme.of(context);
    final compact = PreviewScope.compactOf(context);
    final shown = _q.isEmpty
        ? _cues
        : _cues.where((c) => c.text.toLowerCase().contains(_q)).toList();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (!compact)
          PreviewStrip(
            modes: PreviewSearchField(
              hint: tp('preview_search_cues', _cues.length),
              onChanged: (v) => setState(() => _q = v.trim().toLowerCase()),
            ),
            trailing: [
              StripButton(
                icon: Symbols.content_copy_rounded,
                tooltip: t('preview_copy_all'),
                onPressed: () => copyPreviewText(
                  context,
                  _cues.map((c) => c.text).join('\n'),
                ),
              ),
            ],
          ),
        Expanded(
          child: SelectionArea(
            child: ListView.builder(
              key: const Key('preview.subtitles'),
              padding: const EdgeInsets.all(12),
              itemCount: shown.length,
              itemBuilder: (_, i) {
                final c = shown[i];
                return Padding(
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      SizedBox(
                        width: 110,
                        child: Text(
                          c.time.split('-->').first.trim(),
                          style: monoStyle(
                            context,
                            size: 11.5,
                            color: theme.colorScheme.primary,
                          ),
                        ),
                      ),
                      Expanded(
                        child: Text(c.text, style: theme.textTheme.bodyMedium),
                      ),
                    ],
                  ),
                );
              },
            ),
          ),
        ),
      ],
    );
  }
}

class EmailView extends StatelessWidget {
  const EmailView({super.key, required this.email});
  final ParsedEmail email;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final h = email.headers;
    final open = PreviewScope.maybeOf(context)?.onOpenNested;
    return SelectionArea(
      child: ListView(
        key: const Key('preview.email'),
        padding: const EdgeInsets.all(12),
        children: [
          PreviewCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (h['subject'] != null)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: Text(
                      h['subject']!,
                      style: theme.textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                if (h['from'] != null)
                  MetaRow(label: t('preview_from'), value: h['from']!),
                if (h['to'] != null)
                  MetaRow(label: t('preview_to'), value: h['to']!),
                if (h['cc'] != null)
                  MetaRow(label: t('preview_cc'), value: h['cc']!),
                if (h['date'] != null)
                  MetaRow(label: t('preview_date'), value: h['date']!),
              ],
            ),
          ),
          if (email.attachments.isNotEmpty) ...[
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final a in email.attachments)
                  ActionChip(
                    avatar: Icon(fileIconFor(a.mime, a.name), size: 18),
                    label: Text('${a.name} · ${formatBytes(a.bytes.length)}'),
                    onPressed: open == null
                        ? null
                        : () => open(a.name, a.bytes),
                  ),
              ],
            ),
          ],
          if (email.fromHtml) ...[
            const SizedBox(height: 8),
            PreviewNotice(t('preview_html_as_text')),
          ],
          const SizedBox(height: 12),
          Text(
            email.body,
            style: theme.textTheme.bodyMedium?.copyWith(height: 1.5),
          ),
        ],
      ),
    );
  }
}

class FontSpecimenView extends StatefulWidget {
  const FontSpecimenView({super.key, required this.bytes});
  final Uint8List bytes;

  @override
  State<FontSpecimenView> createState() => _FontSpecimenViewState();
}

class _FontSpecimenViewState extends State<FontSpecimenView> {
  // Fonts loaded with FontLoader stay registered for the app's lifetime; a random family name
  // keeps the file name out of the engine's font registry.
  late final String _family =
      'liso_preview_${Random.secure().nextInt(1 << 32)}';
  bool? _ok;
  final _sample = TextEditingController();

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _sample.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final loader = FontLoader(_family)
        ..addFont(Future.value(ByteData.sublistView(widget.bytes)));
      await loader.load();
      if (mounted) setState(() => _ok = true);
    } on Object {
      if (mounted) setState(() => _ok = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_ok == null) return const Center(child: CircularProgressIndicator());
    final theme = Theme.of(context);
    final sample = _sample.text.isEmpty
        ? t('preview_font_sample')
        : _sample.text;
    const sizes = [14.0, 20.0, 28.0, 40.0, 56.0];
    return ListView(
      key: const Key('preview.font'),
      padding: const EdgeInsets.all(16),
      children: [
        if (!PreviewScope.compactOf(context))
          TextField(
            controller: _sample,
            textCapitalization: TextCapitalization.sentences,
            textInputAction: TextInputAction.done,
            decoration: InputDecoration(labelText: t('preview_type_sample')),
            onChanged: (_) => setState(() {}),
          ),
        const SizedBox(height: 16),
        Text(
          _glyphs,
          style: TextStyle(fontFamily: _family, fontSize: 22, height: 1.4),
        ),
        const SizedBox(height: 16),
        for (final s in sizes) ...[
          Text(
            t('preview_font_size', args: {'size': '${s.toInt()}'}),
            style: theme.textTheme.labelSmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          Text(
            sample,
            style: TextStyle(fontFamily: _family, fontSize: s, height: 1.3),
          ),
          const SizedBox(height: 12),
        ],
      ],
    );
  }
}

const _glyphs =
    'ABCDEFGHIJKLMNOPQRSTUVWXYZ\nabcdefghijklmnopqrstuvwxyz\n0123456789 !?&@#%';

class LottieView extends StatefulWidget {
  const LottieView({super.key, required this.bytes, required this.onError});
  final Uint8List bytes;
  final WidgetBuilder onError;

  @override
  State<LottieView> createState() => _LottieViewState();
}

class _LottieViewState extends State<LottieView>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ctl = AnimationController(vsync: this);
  bool _playing = true;

  @override
  void dispose() {
    _ctl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Column(
    children: [
      Expanded(
        child: Center(
          child: Lottie.memory(
            widget.bytes,
            key: const Key('preview.lottie'),
            controller: _ctl,
            errorBuilder: (c, _, _) => widget.onError(c),
            onLoaded: (comp) => _ctl
              ..duration = comp.duration
              ..repeat(),
          ),
        ),
      ),
      Padding(
        padding: const EdgeInsets.all(8),
        child: FilledButton.tonalIcon(
          onPressed: () => setState(() {
            _playing = !_playing;
            _playing ? _ctl.repeat() : _ctl.stop();
          }),
          icon: Icon(
            _playing ? Symbols.pause_rounded : Symbols.play_arrow_rounded,
          ),
          label: Text(_playing ? t('preview_pause') : t('preview_play')),
        ),
      ),
    ],
  );
}

class _RawText extends StatelessWidget {
  const _RawText({required this.text});
  final String text;

  @override
  Widget build(BuildContext context) => SingleChildScrollView(
    padding: const EdgeInsets.all(12),
    child: SelectableText(text, style: monoStyle(context)),
  );
}
