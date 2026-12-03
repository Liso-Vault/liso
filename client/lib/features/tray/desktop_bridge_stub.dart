// SPDX-License-Identifier: AGPL-3.0-only
// The web build: no tray, no native library (libnativeapi uses dart:ffi).
import 'desktop_bridge.dart';

DesktopBridge createPlatformBridge() => const NoDesktopBridge();

void claimSingleInstance(List<String> args) {}
