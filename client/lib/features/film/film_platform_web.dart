// SPDX-License-Identifier: AGPL-3.0-only
import 'package:web/web.dart' as web;

/// Whether this browser's video element says it plays WebM (VP9 + Opus) for sure. "maybe" is
/// not enough: Safari answers "maybe" and then fails some WebM files, so it gets the MP4.
bool browserPlaysWebm() {
  try {
    final v = web.HTMLVideoElement();
    return v.canPlayType('video/webm; codecs="vp9, opus"') == 'probably';
  } on Object {
    return false;
  }
}
