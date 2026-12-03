// SPDX-License-Identifier: AGPL-3.0-only
// Where the audio/video player reads decrypted bytes from.
//
// Every viewer works from the in-memory Uint8List; nothing is written to disk. The platform
// players (AVPlayer, ExoPlayer) need a URL, so:
//  * Native: a loopback HTTP server (preview_media_server.dart) serves the bytes from memory at
//    `http://127.0.0.1:<random port>/<random 32-byte token>`. It stops when the preview closes
//    ([PreviewMediaSource.dispose]) and every live one stops on vault lock
//    ([purgePreviewMedia], called from the app's lock listener).
//  * Web: an in-memory `blob:` URL, revoked on dispose and on lock.
import 'dart:typed_data';

import 'preview_media_source_io.dart'
    if (dart.library.js_interop) 'preview_media_source_web.dart'
    as impl;

/// A playable location for decrypted media. Call [dispose] when the player is gone.
abstract class PreviewMediaSource {
  /// `http://127.0.0.1:…` on native platforms, `blob:` URL on the web.
  Uri get uri;

  Future<void> dispose();
}

/// Serves (native) or wraps (web) [bytes] so a player can open them.
Future<PreviewMediaSource> createPreviewMediaSource(
  Uint8List bytes, {
  required String name,
  required String mime,
}) => impl.createPreviewMediaSource(bytes, name: name, mime: mime);

/// Stops every media source (vault lock, app start) and deletes temp files left by older
/// builds. Never throws.
Future<void> purgePreviewMedia() => impl.purgePreviewMedia();
