// SPDX-License-Identifier: AGPL-3.0-only
import 'dart:js_interop';
import 'dart:typed_data';

import 'package:web/web.dart' as web;

import 'preview_media_source.dart';

final Set<String> _live = {};

class _BlobSource implements PreviewMediaSource {
  _BlobSource(this._url);
  final String _url;

  @override
  Uri get uri => Uri.parse(_url);

  @override
  Future<void> dispose() async {
    if (_live.remove(_url)) web.URL.revokeObjectURL(_url);
  }
}

Future<PreviewMediaSource> createPreviewMediaSource(
  Uint8List bytes, {
  required String name,
  required String mime,
}) async {
  final blob = web.Blob([bytes.toJS].toJS, web.BlobPropertyBag(type: mime));
  final url = web.URL.createObjectURL(blob);
  _live.add(url);
  return _BlobSource(url);
}

Future<void> purgePreviewMedia() async {
  for (final url in _live) {
    web.URL.revokeObjectURL(url);
  }
  _live.clear();
}
