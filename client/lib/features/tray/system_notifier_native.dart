// SPDX-License-Identifier: AGPL-3.0-only
// Desktop system notifications. Only created on macOS, Windows and Linux (the native library
// is not built for Android and iOS): macOS through packages/liso_push, Linux over D-Bus,
// Windows through libnativeapi (MIT).
import 'dart:io' show Platform;

import 'package:liso_push/liso_push.dart';
import 'package:nativeapi/nativeapi.dart' as na;

import 'system_notifier.dart';
import 'system_notifier_darwin.dart';
import 'system_notifier_linux.dart';

SystemNotifier createPlatformNotifier() {
  if (Platform.isMacOS) return DarwinSystemNotifier(LisoPush.instance);
  if (Platform.isLinux) return createLinuxNotifier();
  return NativeSystemNotifier();
}

class NativeSystemNotifier implements SystemNotifier {
  bool? _supported;
  bool _initialized = false;

  @override
  bool get isSupported {
    final s = _supported;
    if (s != null) return s;
    try {
      return _supported = na.NotificationManager.instance.isSupported();
    } on Object {
      return _supported = false;
    }
  }

  bool _init() {
    if (_initialized) return true;
    if (!isSupported) return false;
    try {
      _initialized = na.NotificationManager.instance.initialize();
    } on Object {
      _initialized = false;
    }
    if (!_initialized) _supported = false;
    return _initialized;
  }

  @override
  Future<bool> show({
    required String tag,
    required String title,
    required String body,
  }) async {
    if (!_init()) return false;
    try {
      return na.NotificationManager.instance.show(title, body, tag, '');
    } on Object {
      return false;
    }
  }

  @override
  Stream<String> get taps => const Stream.empty();

  @override
  Future<void> remove(String tag) async {
    if (!_initialized) return;
    try {
      na.NotificationManager.instance.remove(tag);
    } on Object {
      // already gone
    }
  }
}
