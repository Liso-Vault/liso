// SPDX-License-Identifier: AGPL-3.0-only
import 'dart:async';

import 'package:liso/core/strength.dart';

/// The app loads the deferred zxcvbn dictionaries from `main`; tests start without `main`.
Future<void> testExecutable(FutureOr<void> Function() testMain) async {
  await Strength.load();
  await testMain();
}
