// SPDX-License-Identifier: AGPL-3.0-only
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'desktop_bridge.dart' show isDesktopPlatform;
import 'system_notifier_stub.dart'
    if (dart.library.ffi) 'system_notifier_native.dart'
    as impl;

/// System notifications (agent approval requests while the window is hidden). Tests pass a
/// fake. Per platform (system_notifier_native.dart):
/// - macOS: UNUserNotificationCenter through packages/liso_push (`showLocal`/`cancelLocal`);
/// - Linux: the freedesktop Notifications D-Bus API (system_notifier_linux.dart), a no-op
///   where no notification server runs;
/// - Windows: libnativeapi's NotificationManager (WinUI 3 builds; `isSupported` is false
///   elsewhere);
/// - everywhere else (web, phones, where the above fail): [NoSystemNotifier].
abstract interface class SystemNotifier {
  /// Whether [show] can post anything on this platform.
  bool get isSupported;

  /// Posts (or replaces, by [tag]) a notification. Returns false when nothing was posted.
  Future<bool> show({
    required String tag,
    required String title,
    required String body,
  });

  /// Removes the notification posted with [tag], if any.
  Future<void> remove(String tag);

  /// Tags of notifications the user clicked, where the platform reports it (macOS, Linux).
  /// The presenter brings the main window forward with the sheet.
  Stream<String> get taps;
}

class NoSystemNotifier implements SystemNotifier {
  const NoSystemNotifier();

  @override
  bool get isSupported => false;

  @override
  Future<bool> show({
    required String tag,
    required String title,
    required String body,
  }) async => false;

  @override
  Future<void> remove(String tag) async {}

  @override
  Stream<String> get taps => const Stream.empty();
}

/// The notifier for this platform.
SystemNotifier createSystemNotifier() => isDesktopPlatform
    ? impl.createPlatformNotifier()
    : const NoSystemNotifier();

/// The system notifier. Tests override it with a fake.
final systemNotifierProvider = Provider<SystemNotifier>(
  (_) => createSystemNotifier(),
);
