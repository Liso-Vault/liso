// SPDX-License-Identifier: AGPL-3.0-only
import 'dart:io' show Platform;

import '../liso_push.dart';

/// iOS, macOS and Android talk to the native plugin over `liso/push`; Windows and Linux get
/// the no-op (the desktop app relies on its live socket).
LisoPush createDefaultLisoPush() {
  if (Platform.isIOS || Platform.isMacOS || Platform.isAndroid) {
    return MethodChannelLisoPush();
  }
  return const NoopLisoPush();
}
