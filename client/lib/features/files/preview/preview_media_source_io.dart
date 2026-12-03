// SPDX-License-Identifier: AGPL-3.0-only
import 'dart:io';
import 'dart:typed_data';

import 'package:path_provider/path_provider.dart';

import '../../../core/file_types.dart';
import 'preview_media_server.dart';
import 'preview_media_source.dart';

class _LoopbackSource implements PreviewMediaSource {
  _LoopbackSource(this._server) : uri = _server.uri;
  final LoopbackMediaServer _server;

  @override
  final Uri uri;

  @override
  Future<void> dispose() => _server.stop();
}

Future<PreviewMediaSource> createPreviewMediaSource(
  Uint8List bytes, {
  required String name,
  required String mime,
}) async => _LoopbackSource(
  await LoopbackMediaServer.start(bytes, mime: mime, ext: fileExtOf(name)),
);

Future<void> purgePreviewMedia() async {
  await LoopbackMediaServer.stopAll();
  // Legacy cleanup: builds before the loopback server wrote media previews to
  // `<temp>/liso_preview/`. Delete any leftovers. Removable one release after 2.0.0 (71).
  try {
    final tmp = await getTemporaryDirectory();
    final legacy = Directory(
      '${tmp.path}${Platform.pathSeparator}liso_preview',
    );
    if (await legacy.exists()) await legacy.delete(recursive: true);
  } on Object {
    // no temp directory on this platform, or nothing to delete
  }
}
