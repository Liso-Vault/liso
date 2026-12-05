// SPDX-License-Identifier: AGPL-3.0-only
import '../liso_push.dart';
import 'web_push.dart';

/// The web app: Web Push through web/push_sw.js.
LisoPush createDefaultLisoPush() => WebLisoPush();
