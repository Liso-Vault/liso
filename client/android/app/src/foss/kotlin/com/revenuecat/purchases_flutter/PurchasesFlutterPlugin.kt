// SPDX-License-Identifier: AGPL-3.0-only
package com.revenuecat.purchases_flutter

import io.flutter.embedding.engine.plugins.FlutterPlugin

/**
 * foss flavor stand-in for purchases_flutter's plugin class, which GeneratedPluginRegistrant
 * references. RevenueCat needs Google Play Billing, so the foss build drops its Android project
 * and Liso Cloud plans are bought through the web checkout (lib/features/cloud/billing.dart).
 */
class PurchasesFlutterPlugin : FlutterPlugin {
    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {}

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {}
}
