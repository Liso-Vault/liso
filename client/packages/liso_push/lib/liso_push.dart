// SPDX-License-Identifier: AGPL-3.0-only
//
// Liso push wake-ups for agent approvals (plan 2026-12-04 §3 A6/A11/A12, §6.5).
//
// Pushes carry no content: `{t: "aa", id: "<approval_id>"}` (approval waiting) or
// `{t: "ac", id}` (approval closed elsewhere: the native side removes its notification, even
// with no engine running, and reports it on [LisoPush.messages]). The app fetches and decrypts
// the request itself after unlock. Platforms:
//   - iOS, iPadOS, macOS: APNs directly (no Firebase). The alert text is the localized
//     `agent_approval_notif` string of the app bundle.
//   - Android `play` flavor: FCM data messages; `foss` flavor: UnifiedPush. The app draws a
//     generic local notification itself.
//   - Web: Web Push through web/push_sw.js, VAPID key from `LISO_VAPID_PUBLIC_KEY`.
//   - Windows, Linux: no-op (the desktop app keeps a live socket instead).
library;

import 'dart:async';

import 'src/models.dart';
import 'src/platform_default_io.dart'
    if (dart.library.js_interop) 'src/platform_default_web.dart'
    as platform;

export 'src/method_channel.dart' show MethodChannelLisoPush;
export 'src/models.dart';
export 'src/noop.dart' show NoopLisoPush;

/// Push registration, permission and notification taps for the current platform.
abstract class LisoPush {
  /// The implementation for this platform, or [NoopLisoPush] where push isn't available.
  /// Tests may replace it.
  static LisoPush instance = platform.createDefaultLisoPush();

  /// Whether this platform/build can receive pushes at all (Android `foss` builds also need a
  /// UnifiedPush distributor app; the web needs a VAPID key and Push API support).
  Future<bool> isSupported();

  /// The push transport this build carries (`fcm`, `unifiedpush`, `apns`, `webpush`), even
  /// when [isSupported] is false (an Android `foss` build without a UnifiedPush distributor
  /// app answers `unifiedpush`). Null where there is none.
  Future<String?> providerName();

  /// Opens the system screen where the user turns this app's notifications back on. False
  /// where there is no such screen to open (the app then points the user to it in words).
  Future<bool> openNotificationSettings();

  /// Asks the user for notification permission (no-op answer when already decided).
  Future<PushPermission> requestPermission();

  /// The current notification permission, without prompting.
  Future<PushPermission> permission();

  /// Registers with the platform push service and returns where the server should send
  /// wake-ups, or null when unsupported or not possible right now (no permission, no
  /// distributor, no network).
  Future<PushRegistration?> register();

  /// Drops the registration (token deleted, subscription cancelled).
  Future<void> unregister();

  /// New registrations after a token refresh or resubscribe. Send each to the server.
  Stream<PushRegistration> get registrationChanges;

  /// Wake-ups received while the app is running (foreground, or background with an engine):
  /// [PushMessage.agentApproval] arrivals and [PushMessage.approvalClosed] closes.
  Stream<PushMessage> get messages;

  /// The user tapped a Liso notification while the app was running.
  Stream<PushMessage> get opened;

  /// The notification that launched the app, if any. Answers once; later calls return null.
  Future<PushMessage?> initialMessage();

  /// Shows a local notification for approval [id] (Android data messages; the web uses the
  /// service worker). Showing again with the same [id] replaces it. A tap comes back on
  /// [opened] as `{t: type, id}`; [type] defaults to an agent approval wake-up. The desktop
  /// app's own notifications on macOS use [PushMessage.desktopLocal] so the remote approval
  /// flow ignores their taps (iOS and macOS only honour [type]). With [timeout] (the request's
  /// time left), Android removes the notification by itself when the request expires.
  Future<void> showLocal({
    required String id,
    required String title,
    required String body,
    String type = PushMessage.agentApproval,
    Duration? timeout,
  });

  /// Removes any delivered or local notification for approval [id] (answered elsewhere,
  /// expired, or opened in the app).
  Future<void> cancelLocal(String id);

  /// Approval ids of the agent-approval notifications currently shown (pushed or local), so
  /// the app can remove the ones whose request is no longer pending. Empty where unknown.
  Future<List<String>> deliveredApprovalIds();
}
