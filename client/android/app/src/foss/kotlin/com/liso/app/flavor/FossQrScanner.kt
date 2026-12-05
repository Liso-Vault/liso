// SPDX-License-Identifier: AGPL-3.0-only
package com.liso.app.flavor

import android.app.Activity
import android.content.Intent
import com.google.zxing.client.android.Intents
import com.journeyapps.barcodescanner.ScanOptions
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.embedding.engine.plugins.activity.ActivityAware
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.PluginRegistry

/**
 * foss flavor QR scanner: ZXing (zxing-android-embedded and zxing core, Apache-2.0) instead of
 * mobile_scanner's Google ML Kit. Channel `com.liso.app/foss_qr`, method `scan` with an optional
 * `prompt`; returns the decoded text, or null when the user backs out. The scan screen asks for
 * the camera permission itself and explains a denial.
 */
class FossQrScanner : FlutterPlugin, ActivityAware, MethodChannel.MethodCallHandler,
    PluginRegistry.ActivityResultListener {

    private var channel: MethodChannel? = null
    private var binding: ActivityPluginBinding? = null
    private var pending: MethodChannel.Result? = null

    override fun onAttachedToEngine(b: FlutterPlugin.FlutterPluginBinding) {
        channel = MethodChannel(b.binaryMessenger, "com.liso.app/foss_qr").also {
            it.setMethodCallHandler(this)
        }
    }

    override fun onDetachedFromEngine(b: FlutterPlugin.FlutterPluginBinding) {
        channel?.setMethodCallHandler(null)
        channel = null
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        if (call.method != "scan") return result.notImplemented()
        val activity = binding?.activity
            ?: return result.error("no_activity", "No activity to show the scanner", null)
        if (pending != null) return result.error("busy", "A scan is already open", null)
        pending = result
        val options = ScanOptions()
            .setDesiredBarcodeFormats(ScanOptions.QR_CODE)
            .setPrompt(call.argument<String>("prompt") ?: "")
            .setBeepEnabled(false)
            .setOrientationLocked(false)
        activity.startActivityForResult(options.createScanIntent(activity), REQUEST_CODE)
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?): Boolean {
        if (requestCode != REQUEST_CODE) return false
        val text = if (resultCode == Activity.RESULT_OK) data?.getStringExtra(Intents.Scan.RESULT) else null
        pending?.success(text)
        pending = null
        return true
    }

    override fun onAttachedToActivity(b: ActivityPluginBinding) {
        binding = b
        b.addActivityResultListener(this)
    }

    override fun onDetachedFromActivityForConfigChanges() = onDetachedFromActivity()

    override fun onReattachedToActivityForConfigChanges(b: ActivityPluginBinding) = onAttachedToActivity(b)

    override fun onDetachedFromActivity() {
        binding?.removeActivityResultListener(this)
        binding = null
    }

    private companion object {
        const val REQUEST_CODE = 0x4c51 // "LQ"
    }
}
