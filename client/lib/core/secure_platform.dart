// SPDX-License-Identifier: AGPL-3.0-only
import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Native helpers on the `com.liso.app/secure` channel: `MainActivity.kt` (Android),
/// `AppDelegate.swift` (iOS) and `MainFlutterWindow.swift` (macOS). Other platforms fall back to
/// Flutter APIs.
abstract final class SecurePlatform {
  static const MethodChannel _ch = MethodChannel('com.liso.app/secure');

  static bool get _android => !kIsWeb && Platform.isAndroid;

  /// Windows: the "screen lock" unlock is Windows Hello (face, fingerprint or Windows Hello PIN).
  static bool get windowsHello => !kIsWeb && Platform.isWindows;

  /// Label of the screen-lock unlock button.
  static String get screenLockKey =>
      windowsHello ? 'unlock_with_windows_hello' : 'unlock_with_screen_lock';

  /// Platforms with a native sensitive copy and clear-if-ours.
  static bool get nativeClipboard =>
      !kIsWeb && (Platform.isAndroid || Platform.isIOS || Platform.isMacOS);

  /// Android FLAG_SECURE: no screenshots, no recents thumbnail.
  static Future<void> setSecureScreen(bool on) async {
    if (!_android) return;
    try {
      await _ch.invokeMethod<void>('setSecure', on);
    } on MissingPluginException {
      // tests and non-Android hosts
    }
  }

  /// Copies [text] marked sensitive and returns a native token for [clearIfOurs], or null
  /// when the platform has no native helper (then the caller compares the text itself).
  /// - Android: `EXTRA_IS_SENSITIVE` (hidden from the clipboard preview) and a native clear
  ///   after [clearAfterSeconds] that also runs while the app is in the background.
  /// - iOS: `UIPasteboard.setItems` with `.localOnly` (no Universal Clipboard) and
  ///   `.expirationDate` (the system removes it even while Liso is suspended).
  /// - macOS: `org.nspasteboard.ConcealedType` / `TransientType` (clipboard managers skip it).
  static Future<int?> copySensitive(
    String text, {
    int clearAfterSeconds = 0,
  }) async {
    if (nativeClipboard) {
      try {
        final token = await _ch.invokeMethod<int>('copySensitive', {
          'text': text,
          'clearAfterSeconds': clearAfterSeconds,
        });
        return token ?? 0;
      } on MissingPluginException {
        // fall through
      }
    }
    await Clipboard.setData(ClipboardData(text: text));
    return null;
  }

  /// Registers a handler invoked when the host OS locks the screen or puts the machine to
  /// sleep (L2b: macOS `com.apple.screenIsLocked` / `NSWorkspace` sleep notifications, Windows
  /// `WTS_SESSION_LOCK` / `PBT_APMSUSPEND`). Pass null to clear.
  static void setOsLockHandler(VoidCallback? onLock) {
    if (onLock == null) {
      _ch.setMethodCallHandler(null);
      return;
    }
    _ch.setMethodCallHandler((call) async {
      if (call.method == 'osLocked') onLock();
    });
  }

  /// Clears the clipboard if it still holds Liso's copy identified by [token] (Apple
  /// `changeCount`, which can be read without the iOS paste prompt; Android tracks its own copy).
  /// Returns null when there is no native helper.
  static Future<bool?> clearIfOurs(int token) async {
    if (!nativeClipboard) return null;
    try {
      return await _ch.invokeMethod<bool>('clearIfOurs', token) ?? false;
    } on MissingPluginException {
      return null;
    }
  }
}

/// Temporarily suppresses lock-on-background while an in-app OS sheet (file picker, print
/// dialog, biometric/passkey prompt, store purchase sheet) takes focus and pauses the host
/// activity on mobile. Nested calls are ref-counted; inactivity auto-lock still applies.
abstract final class BackgroundLockSuppressor {
  static int _depth = 0;

  static bool get isSuppressed => _depth > 0;

  static Future<T> run<T>(Future<T> Function() action) async {
    _depth++;
    try {
      return await action();
    } finally {
      _depth--;
    }
  }
}

/// Clipboard with auto-clear (PLAN §5.7, L3): clears after [seconds] only if the clipboard still
/// holds what Liso put there, plus on app resume (when the deadline passed while suspended) and
/// on lock.
///
/// Limits: Android 10+ blocks clipboard reads in the background, so a native clear that fires
/// while Liso is in the background cannot always tell Liso's copy from a newer copy made in
/// another app; it clears unless it saw the clipboard change. iOS relies on `expirationDate`
/// while suspended. Windows, Linux and the web only clear while the app runs and can read the
/// clipboard back.
class SecureClipboard {
  SecureClipboard({required this.seconds, DateTime Function()? now})
    : _now = now ?? DateTime.now;

  int seconds;
  final DateTime Function() _now;
  Timer? _timer;
  String? _last;
  int? _token;
  DateTime? _deadline;

  Future<void> copy(String text, {bool sensitive = true}) async {
    _timer?.cancel();
    if (!sensitive) {
      await Clipboard.setData(ClipboardData(text: text));
      return;
    }
    final clearAfter = seconds > 0 ? seconds : 0;
    _token = await SecurePlatform.copySensitive(
      text,
      clearAfterSeconds: clearAfter,
    );
    if (clearAfter <= 0) {
      _last = null;
      _deadline = null;
      return;
    }
    _last = text;
    _deadline = _now().add(Duration(seconds: clearAfter));
    _timer = Timer(Duration(seconds: clearAfter), clearIfUnchanged);
  }

  /// Call on app resume: Dart timers do not run while iOS suspends the app.
  Future<void> onResume() async {
    final d = _deadline;
    if (d != null && !_now().isBefore(d)) await clearIfUnchanged();
  }

  /// Call on lock: the copied secret should not outlive the session.
  Future<void> onLock() => clearIfUnchanged();

  Future<void> clearIfUnchanged() async {
    _timer?.cancel();
    final last = _last;
    final token = _token;
    _last = null;
    _token = null;
    _deadline = null;
    if (last == null) return;
    if (token != null && await SecurePlatform.clearIfOurs(token) != null) {
      return;
    }
    try {
      final now = await Clipboard.getData(Clipboard.kTextPlain);
      if (now?.text == last) {
        await Clipboard.setData(const ClipboardData(text: ''));
      }
    } on Object {
      // clipboard unavailable
    }
  }

  void dispose() => _timer?.cancel();
}
