// SPDX-License-Identifier: AGPL-3.0-only
package dev.steenbakker.mobile_scanner

import io.flutter.embedding.engine.plugins.FlutterPlugin

/**
 * foss flavor stand-in for mobile_scanner's plugin class, which GeneratedPluginRegistrant
 * references. The real plugin needs Google ML Kit, so the foss build drops its Android project;
 * QR codes are read by [com.liso.app.flavor.FossQrScanner] (ZXing) instead, and the Dart side
 * never opens mobile_scanner on foss Android (lib/core/build_flavor.dart).
 */
class MobileScannerPlugin : FlutterPlugin {
    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {}

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {}
}
