// SPDX-License-Identifier: AGPL-3.0-only
// Archive browser (zip, tar, tar.gz/tgz, tar.bz2, tar.xz, gz, bz2, xz), ported from Casama's
// archive_view.dart without its server listing for 7z/rar. Archives are only listed: nothing is
// extracted to disk. Opening one entry decompresses just that entry into memory, with caps on
// entry count, declared sizes and actual decompressed output against zip bombs.
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/file_types.dart';
import '../../../l10n/l10n.dart';
import '../../../ui/snack.dart';
import '../../../ui/widgets.dart';
import 'file_icons.dart';
import 'preview_common.dart';
import '../../../ui/edge_fade.dart';

const int kArchiveEntryCap = 20000;

/// Most bytes a compressed stream (the tar inside .tgz, or a lone .gz) may inflate to.
const int kArchiveStreamCap = 256 * 1024 * 1024;

/// Largest entry that can be opened from inside an archive.
const int kArchiveEntryOpenCap = 32 * 1024 * 1024;

class ArchiveEntry {
  const ArchiveEntry(this.path, this.size, this.isDir);
  final String path;
  final int size;
  final bool isDir;
  String get name =>
      path.split('/').where((s) => s.isNotEmpty).lastOrNull ?? path;
}

class ArchiveListing {
  const ArchiveListing(this.entries, {this.truncated = false});
  final List<ArchiveEntry> entries;
  final bool truncated;
}

class PreviewLimitException implements Exception {
  const PreviewLimitException();
}

/// An in-memory output that refuses to grow past [cap] (stops decompression bombs).
class CappedOutputStream extends OutputMemoryStream {
  CappedOutputStream(this.cap);
  final int cap;

  void _check(int more) {
    if (length + more > cap) throw const PreviewLimitException();
  }

  @override
  void writeByte(int value) {
    _check(1);
    super.writeByte(value);
  }

  @override
  void writeBytes(List<int> bytes, {int? length}) {
    _check(length ?? bytes.length);
    super.writeBytes(bytes, length: length);
  }

  @override
  void writeStream(InputStream stream) {
    _check(stream.length);
    super.writeStream(stream);
  }
}

String sanitizeArchivePath(String raw) {
  final normalized = raw.replaceAll('\\', '/').replaceFirst(RegExp(r'^/+'), '');
  final parts = normalized
      .split('/')
      .where((p) => p.isNotEmpty && p != '.')
      .toList();
  if (parts.any((p) => p == '..')) return '';
  return parts.join('/');
}

Uint8List _inflate(Uint8List bytes, String codec, int cap) {
  final out = CappedOutputStream(cap);
  final input = InputMemoryStream(bytes);
  switch (codec) {
    case 'gz':
      GZipDecoder().decodeStream(input, out);
    case 'bz2':
      BZip2Decoder().decodeStream(input, out);
    case 'xz':
      XZDecoder().decodeStream(input, out);
  }
  return out.getBytes();
}

(String?, String) _layers(String ext) => switch (ext) {
  'zip' || 'jar' || 'apk' => (null, 'zip'),
  'tar' => (null, 'tar'),
  'tar.gz' || 'tgz' => ('gz', 'tar'),
  'tar.bz2' || 'tbz2' => ('bz2', 'tar'),
  'tar.xz' || 'txz' => ('xz', 'tar'),
  'gz' => ('gz', 'single'),
  'bz2' => ('bz2', 'single'),
  'xz' => ('xz', 'single'),
  _ => (null, 'unknown'),
};

Archive _decodeContainer(
  Uint8List bytes,
  String container, {
  bool storeData = false,
}) => container == 'zip'
    ? ZipDecoder().decodeBytes(bytes)
    : TarDecoder().decodeBytes(bytes, storeData: storeData);

/// Lists an archive's entries. Runs in a background isolate for large files.
ArchiveListing listArchive((Uint8List, String, String) input) {
  final (bytes, ext, name) = input;
  final (codec, container) = _layers(ext);
  if (container == 'unknown') throw const FormatException('archive');
  if (container == 'single') {
    final inner = _inflate(bytes, codec!, kArchiveStreamCap);
    final base = name.split('/').last;
    final innerName = base.contains('.')
        ? base.substring(0, base.lastIndexOf('.'))
        : base;
    return ArchiveListing([ArchiveEntry(innerName, inner.length, false)]);
  }
  final data = codec == null
      ? bytes
      : _inflate(bytes, codec, kArchiveStreamCap);
  final archive = _decodeContainer(data, container);
  final entries = <ArchiveEntry>[];
  var truncated = false;
  for (final f in archive) {
    if (entries.length >= kArchiveEntryCap) {
      truncated = true;
      break;
    }
    final clean = sanitizeArchivePath(f.name);
    if (clean.isEmpty) continue;
    entries.add(ArchiveEntry(clean, f.isFile ? f.size : 0, !f.isFile));
  }
  entries.sort((a, b) => a.path.compareTo(b.path));
  return ArchiveListing(entries, truncated: truncated);
}

/// Decompresses one entry into memory, refusing anything past [kArchiveEntryOpenCap].
Uint8List extractArchiveEntry((Uint8List, String, String) input) {
  final (bytes, ext, path) = input;
  final (codec, container) = _layers(ext);
  if (container == 'single') {
    return _inflate(bytes, codec!, kArchiveEntryOpenCap);
  }
  final data = codec == null
      ? bytes
      : _inflate(bytes, codec, kArchiveStreamCap);
  final archive = _decodeContainer(data, container, storeData: true);
  for (final f in archive) {
    if (!f.isFile || sanitizeArchivePath(f.name) != path) continue;
    if (f.size > kArchiveEntryOpenCap) throw const PreviewLimitException();
    final out = CappedOutputStream(kArchiveEntryOpenCap);
    f.writeContent(out);
    return out.getBytes();
  }
  throw const FormatException('entry');
}

class ArchiveView extends StatefulWidget {
  const ArchiveView({super.key, required this.bytes, required this.name});
  final Uint8List bytes;
  final String name;

  @override
  State<ArchiveView> createState() => _ArchiveViewState();
}

class _ArchiveViewState extends State<ArchiveView> {
  ArchiveListing? _listing;
  Object? _error;
  String _folder = '';
  String _query = '';
  String? _busy;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final listing = await parseOffThread(
        listArchive,
        (widget.bytes, fileExtOf(widget.name), widget.name),
        size: widget.bytes.length,
        inlineBelow: 64 * 1024,
      );
      if (mounted) setState(() => _listing = listing);
    } on Object catch (e) {
      if (mounted) setState(() => _error = e);
    }
  }

  Future<void> _open(ArchiveEntry e) async {
    final open = PreviewScope.maybeOf(context)?.onOpenNested;
    if (open == null) return;
    if (e.size > kArchiveEntryOpenCap) {
      showSnack(context, t('preview_entry_too_large'), kind: SnackKind.error);
      return;
    }
    setState(() => _busy = e.path);
    try {
      final bytes = await parseOffThread(
        extractArchiveEntry,
        (widget.bytes, fileExtOf(widget.name), e.path),
        size: widget.bytes.length,
        inlineBelow: 64 * 1024,
      );
      if (mounted) open(e.name, bytes);
    } on Object catch (err) {
      if (mounted) {
        showSnack(
          context,
          err is PreviewLimitException
              ? t('preview_entry_too_large')
              : t('preview_could_not_extract'),
          kind: SnackKind.error,
        );
      }
    } finally {
      if (mounted) setState(() => _busy = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_error != null) {
      return NoPreviewCard(
        name: widget.name,
        size: widget.bytes.length,
        message: _error is PreviewLimitException
            ? t('preview_archive_limits')
            : t('preview_archive_unreadable'),
      );
    }
    final listing = _listing;
    if (listing == null) {
      return const Center(child: CircularProgressIndicator());
    }
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final compact = PreviewScope.compactOf(context);
    final all = listing.entries;
    final files = all.where((e) => !e.isDir).length;
    final totalSize = all.fold<int>(0, (s, e) => s + math.max(0, e.size));

    final List<(String?, ArchiveEntry?)> visible;
    if (_query.isNotEmpty) {
      final q = _query.toLowerCase();
      visible = [
        for (final e in all)
          if (!e.isDir && e.path.toLowerCase().contains(q)) (null, e),
      ];
    } else {
      final prefix = _folder.isEmpty ? '' : '$_folder/';
      final folders = <String>{};
      final here = <ArchiveEntry>[];
      for (final e in all) {
        if (!e.path.startsWith(prefix)) continue;
        final rest = e.path.substring(prefix.length);
        if (rest.isEmpty) continue;
        final slash = rest.indexOf('/');
        if (slash >= 0) {
          folders.add(rest.substring(0, slash));
        } else if (e.isDir) {
          folders.add(rest);
        } else {
          here.add(e);
        }
      }
      visible = [
        for (final f in folders.toList()..sort()) (f, null),
        for (final e in here) (null, e),
      ];
    }
    final crumbs = _folder.isEmpty ? <String>[] : _folder.split('/');
    final canOpen = PreviewScope.maybeOf(context)?.onOpenNested != null;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              EdgeFade(
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: [
                      TextButton(
                        onPressed: () => setState(() => _folder = ''),
                        child: Text(widget.name.split('/').last),
                      ),
                      for (var i = 0; i < crumbs.length; i++) ...[
                        Icon(
                          Symbols.chevron_right_rounded,
                          size: 16,
                          color: scheme.onSurfaceVariant,
                        ),
                        TextButton(
                          onPressed: () => setState(
                            () => _folder = crumbs.sublist(0, i + 1).join('/'),
                          ),
                          child: Text(crumbs[i]),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
              if (!compact)
                Row(
                  children: [
                    Expanded(
                      child: PreviewSearchField(
                        hint: t('preview_filter_files'),
                        onChanged: (v) => setState(() => _query = v.trim()),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Text(
                      '${tp('preview_files_count', files)} · ${formatBytes(totalSize)}',
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
            ],
          ),
        ),
        Expanded(
          child: visible.isEmpty
              ? Center(child: Text(t('folder_empty')))
              : ListView.builder(
                  key: const Key('preview.archive'),
                  itemCount: visible.length,
                  itemBuilder: (_, i) {
                    final (folder, entry) = visible[i];
                    if (folder != null) {
                      return ListTile(
                        dense: true,
                        leading: Icon(
                          Symbols.folder_rounded,
                          color: scheme.primary,
                          fill: 1,
                        ),
                        title: Text(folder),
                        trailing: const Icon(Symbols.chevron_right_rounded),
                        onTap: () => setState(
                          () => _folder = _folder.isEmpty
                              ? folder
                              : '$_folder/$folder',
                        ),
                      );
                    }
                    final e = entry!;
                    final busy = _busy == e.path;
                    return ListTile(
                      dense: true,
                      leading: Icon(fileIconFor('', e.name)),
                      title: Text(
                        _query.isNotEmpty ? e.path : e.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      trailing: busy
                          ? const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : Text(
                              formatBytes(e.size),
                              style: theme.textTheme.labelSmall?.copyWith(
                                color: scheme.onSurfaceVariant,
                              ),
                            ),
                      onTap: canOpen && _busy == null ? () => _open(e) : null,
                    );
                  },
                ),
        ),
        if (listing.truncated)
          PreviewNotice(tp('preview_first_entries', kArchiveEntryCap)),
      ],
    );
  }
}
