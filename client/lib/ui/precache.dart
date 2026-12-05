// SPDX-License-Identifier: AGPL-3.0-only
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:material_ui/material_ui.dart';

import '../features/cloud/paywall_widgets.dart' show PaywallAssets;

/// Decodes the images the first screens draw before they are needed, so they don't pop in a
/// frame or two late: the logo at the sizes the splash, unlock screen and privacy cover use
/// (decoded at drawn size like [LisoLogo]), then the paywall art in the background. Not on the web.
Future<void> precacheAppImages(BuildContext context) async {
  // On the web every decode refetches the asset, and the boot splash already covers the wait.
  if (kIsWeb) return;
  final dpr = MediaQuery.devicePixelRatioOf(context);
  ImageProvider logo(double size) {
    final px = (size * dpr).ceil();
    return ResizeImage(
      const AssetImage('assets/brand/1024.png'),
      width: px,
      height: px,
    );
  }

  Future<void> one(ImageProvider p) =>
      precacheImage(p, context, onError: (_, _) {});

  // Seen right away: wait for these.
  await Future.wait([
    for (final s in const <double>[64, 80, 88, 96]) one(logo(s)),
  ]);
  if (!context.mounted) return;
  // Seen later: one at a time, so startup isn't competing with them.
  for (final a in const [
    PaywallAssets.heroLight,
    PaywallAssets.heroDark,
    PaywallAssets.trialBadge,
  ]) {
    if (!context.mounted) return;
    await one(AssetImage(a));
  }
}
