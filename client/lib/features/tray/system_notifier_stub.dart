// SPDX-License-Identifier: AGPL-3.0-only
// The web build: no native library.
import 'system_notifier.dart';

SystemNotifier createPlatformNotifier() => const NoSystemNotifier();
