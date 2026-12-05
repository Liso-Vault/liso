// SPDX-License-Identifier: AGPL-3.0-only

import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Something the iPhone Live Activity asks for.
sealed class LiveActivityEvent {
  const LiveActivityEvent();
}

/// A new push-to-start token: register it with the server again.
final class LiveActivityToken extends LiveActivityEvent {
  const LiveActivityToken(this.token);
  final String token;
}

/// Deny was tapped on the activity of request [id].
final class LiveActivityDeny extends LiveActivityEvent {
  const LiveActivityDeny(this.id);
  final String id;
}

/// Review was tapped: open request [id] (`liso://approval/<id>`).
final class LiveActivityOpen extends LiveActivityEvent {
  const LiveActivityOpen(this.id);
  final String id;
}

/// Agent approvals on the iPhone Lock Screen and Dynamic Island (`com.liso.app/live_activity`,
/// ios/Runner/LisoLiveActivityPlugin.swift). The server starts the activity with a
/// push-to-start; the app only hands over the token, answers Deny taps, opens Review taps and
/// closes activities of settled requests. A no-op off iOS.
class LiveActivityBridge {
  LiveActivityBridge({MethodChannel? channel, bool? enabled})
    : _channel = channel ?? const MethodChannel('com.liso.app/live_activity'),
      enabled = enabled ?? (!kIsWeb && Platform.isIOS) {
    if (this.enabled) _channel.setMethodCallHandler(_onCall);
  }

  final MethodChannel _channel;
  final bool enabled;
  final _events = StreamController<LiveActivityEvent>.broadcast();

  Stream<LiveActivityEvent> get events => _events.stream;

  Future<Object?> _onCall(MethodCall call) async {
    final args = call.arguments;
    final s = switch (args) {
      {'token': final String t} => t,
      {'id': final String id} => id.toLowerCase(),
      _ => null,
    };
    if (s == null || s.isEmpty) return null;
    switch (call.method) {
      case 'token':
        _events.add(LiveActivityToken(s));
      case 'deny':
        _events.add(LiveActivityDeny(s));
      case 'open':
        _events.add(LiveActivityOpen(s));
    }
    return null;
  }

  /// The push-to-start token (hex), or null below iOS 17.2 or with Live Activities off.
  /// Later changes arrive as [LiveActivityToken].
  Future<String?> start() async {
    if (!enabled) return null;
    try {
      return await _channel.invokeMethod<String>('start');
    } on Object {
      return null;
    }
  }

  /// Taps that came in before Dart listened (cold launch from the activity).
  Future<List<LiveActivityEvent>> takePending() async {
    if (!enabled) return const [];
    try {
      final m = await _channel.invokeMapMethod<String, Object?>('takePending');
      if (m == null) return const [];
      return [
        for (final id in (m['deny'] as List?) ?? const [])
          if (id is String && id.isNotEmpty) LiveActivityDeny(id.toLowerCase()),
        if (m['open'] case final String id when id.isNotEmpty)
          LiveActivityOpen(id.toLowerCase()),
      ];
    } on Object {
      return const [];
    }
  }

  /// Closes the activity of a settled request.
  Future<void> end(String id) async {
    if (!enabled) return;
    try {
      await _channel.invokeMethod<void>('end', {'id': id.toLowerCase()});
    } on Object {
      // no activity
    }
  }

  Future<void> endAll() async {
    if (!enabled) return;
    try {
      await _channel.invokeMethod<void>('endAll');
    } on Object {
      // no activity
    }
  }
}

final liveActivityProvider = Provider<LiveActivityBridge>(
  (_) => LiveActivityBridge(),
);
