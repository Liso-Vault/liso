// SPDX-License-Identifier: AGPL-3.0-only
import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform, kIsWeb;
import 'package:flutter/services.dart';

import 'autofill_models.dart';

/// Platform channel bridge to native Android `AutofillService` and iOS
/// `ASCredentialIdentityStore` + `AutoFillExtension`.
class AutofillBridge {
  AutofillBridge({MethodChannel? channel})
    : _channel = channel ?? const MethodChannel('com.liso.app/autofill');

  final MethodChannel _channel;

  static bool get isSupportedPlatform =>
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.android ||
          defaultTargetPlatform == TargetPlatform.iOS ||
          defaultTargetPlatform == TargetPlatform.macOS);

  Future<bool> isSupported() async {
    if (!isSupportedPlatform) return false;
    try {
      return await _channel.invokeMethod<bool>('isSupported') ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  Future<bool> isEnabled() async {
    if (!isSupportedPlatform) return false;
    try {
      return await _channel.invokeMethod<bool>('isEnabled') ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  Future<bool> openSettings() async {
    if (!isSupportedPlatform) return false;
    try {
      return await _channel.invokeMethod<bool>('openSettings') ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  /// Android 14+: the system "Passwords, passkeys and autofill" provider picker.
  Future<bool> openPasskeyProviderSettings() async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return false;
    try {
      return await _channel.invokeMethod<bool>('openPasskeyProviderSettings') ??
          false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  Future<void> syncCredentials(
    List<AutofillCredential> credentials, {
    List<AutofillPasskey> passkeys = const [],
  }) async {
    if (!isSupportedPlatform) return;
    try {
      await _channel.invokeMethod<void>('syncCredentials', {
        'credentials': credentials.map((c) => c.toMap()).toList(),
        'passkeys': passkeys.map((p) => p.toMap()).toList(),
      });
    } on MissingPluginException {
      // Tests or unsupported targets.
    }
  }

  Future<void> clearCredentials() async {
    if (!isSupportedPlatform) return;
    try {
      await _channel.invokeMethod<void>('clearCredentials');
    } on MissingPluginException {
      // Tests or unsupported targets.
    }
  }

  /// Marks Liso's in-app Test AutoFill sandbox form as active on Android so
  /// [LisoAutofillService] allows filling/saving there while keeping vault screens blocked.
  Future<void> setSandboxActive(bool active) async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return;
    try {
      await _channel.invokeMethod<void>('setSandboxActive', {'active': active});
    } on MissingPluginException {
      // Tests or unsupported targets.
    } on PlatformException {
      // Non-fatal.
    }
  }

  /// Pending native saves (passwords from `onSaveRequest`, passkeys created by the provider).
  /// They stay queued natively until [ackPendingSaves] removes them, so nothing is lost if the
  /// vault write fails or the app is killed first.
  Future<List<AutofillPendingSave>> peekPendingSaves() async {
    if (!isSupportedPlatform) return const [];
    try {
      final raw = await _channel.invokeMethod<List<Object?>>(
        'peekPendingSaves',
      );
      if (raw == null || raw.isEmpty) return const [];
      return [
        for (final entry in raw)
          if (entry is Map) AutofillPendingSave.fromMap(entry),
      ];
    } on MissingPluginException {
      return const [];
    } on PlatformException {
      return const [];
    }
  }

  /// Removes the pending saves with these ids from the native queue.
  Future<void> ackPendingSaves(List<String> ids) async {
    if (!isSupportedPlatform || ids.isEmpty) return;
    try {
      await _channel.invokeMethod<void>('ackPendingSaves', {'ids': ids});
    } on MissingPluginException {
      // Tests or unsupported targets.
    }
  }
}
