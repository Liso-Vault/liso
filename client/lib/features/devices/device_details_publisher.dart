// SPDX-License-Identifier: AGPL-3.0-only
import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:liso_sdk/liso_sdk.dart';

import '../../core/device_details.dart';
import '../../state/providers.dart';

/// Collects this device's details (overridable in tests).
final deviceDetailsCollectorProvider = Provider<Future<DeviceDetails> Function()>(
  (ref) => collectDeviceDetails,
);

/// Each time the vault unlocks, writes this device's model, OS and app version to the
/// encrypted personal vault so the account's other devices can show them. Only writes when
/// something changed (an OS or app update), so a normal unlock costs nothing.
final deviceDetailsPublisherProvider = Provider<void>((ref) {
  final unlocked = ref.watch(
    lisoStateProvider.select((s) => s == LisoState.unlocked),
  );
  if (!unlocked) return;
  final liso = ref.read(lisoOrNullProvider);
  if (liso == null || liso.isLocalOnly) return;
  final collect = ref.read(deviceDetailsCollectorProvider);
  unawaited(() async {
    try {
      final details = await collect();
      if (liso.isUnlocked) await liso.devices.publishDetails(details);
    } on Object {
      // Best effort: a missing plugin (tests) or a failed write only means fewer details.
    }
  }());
});
