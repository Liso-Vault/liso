// SPDX-License-Identifier: AGPL-3.0-only
import 'dart:async';

import '../liso_push.dart';

/// Windows, Linux, tests, and any platform without push: nothing is supported, every call
/// succeeds quietly, and the streams never emit.
class NoopLisoPush implements LisoPush {
  const NoopLisoPush();

  @override
  Future<bool> isSupported() async => false;

  @override
  Future<String?> providerName() async => null;

  @override
  Future<bool> openNotificationSettings() async => false;

  @override
  Future<PushPermission> requestPermission() async => PushPermission.denied;

  @override
  Future<PushPermission> permission() async => PushPermission.denied;

  @override
  Future<PushRegistration?> register() async => null;

  @override
  Future<void> unregister() async {}

  @override
  Stream<PushRegistration> get registrationChanges => const Stream.empty();

  @override
  Stream<PushMessage> get messages => const Stream.empty();

  @override
  Stream<PushMessage> get opened => const Stream.empty();

  @override
  Future<PushMessage?> initialMessage() async => null;

  @override
  Future<void> showLocal({
    required String id,
    required String title,
    required String body,
    String type = PushMessage.agentApproval,
    Duration? timeout,
  }) async {}

  @override
  Future<void> cancelLocal(String id) async {}

  @override
  Future<List<String>> deliveredApprovalIds() async => const [];
}
