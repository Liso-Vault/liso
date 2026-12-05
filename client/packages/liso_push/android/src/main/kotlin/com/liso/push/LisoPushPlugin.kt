// SPDX-License-Identifier: AGPL-3.0-only
//
// Android side of the `liso/push` channel (see lib/src/method_channel.dart). Provider-neutral:
// the FCM (`play`) or UnifiedPush (`foss`) transport lives in the app's flavor source set and is
// named by the manifest meta-data "com.liso.push.PROVIDER" (LisoPushProvider). Nothing secret is
// logged; tokens and endpoints are never logged.
package com.liso.push

import android.Manifest
import android.app.Activity
import android.app.ActivityManager
import android.app.NotificationManager
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.embedding.engine.plugins.activity.ActivityAware
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.PluginRegistry

class LisoPushPlugin :
    FlutterPlugin,
    MethodChannel.MethodCallHandler,
    ActivityAware,
    PluginRegistry.NewIntentListener,
    PluginRegistry.RequestPermissionsResultListener {

    private lateinit var channel: MethodChannel
    private lateinit var context: Context
    private val main = Handler(Looper.getMainLooper())

    private var binding: ActivityPluginBinding? = null
    private val activity: Activity? get() = binding?.activity

    private var permissionResult: MethodChannel.Result? = null

    /** A tap that arrived before Dart asked for initialMessage. */
    private var pendingInitial: Map<String, String>? = null
    private var dartAskedInitial = false

    private val provider: LisoPushProvider? by lazy { loadProvider(context) }

    // region FlutterPlugin

    override fun onAttachedToEngine(b: FlutterPlugin.FlutterPluginBinding) {
        context = b.applicationContext
        channel = MethodChannel(b.binaryMessenger, "liso/push")
        channel.setMethodCallHandler(this)
        NotificationHelper.ensureChannel(context)
        LisoPushHub.plugin = this
    }

    override fun onDetachedFromEngine(b: FlutterPlugin.FlutterPluginBinding) {
        channel.setMethodCallHandler(null)
        if (LisoPushHub.plugin === this) LisoPushHub.plugin = null
    }

    // endregion

    // region ActivityAware

    override fun onAttachedToActivity(b: ActivityPluginBinding) {
        binding = b
        b.addOnNewIntentListener(this)
        b.addRequestPermissionsResultListener(this)
        val intent = b.activity.intent
        val fromHistory = intent != null &&
            (intent.flags and Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY) != 0
        val tap = if (fromHistory) null else NotificationHelper.fromIntent(context, intent)
        NotificationHelper.clearIntent(intent)
        if (tap != null) deliverOpened(tap)
    }

    override fun onDetachedFromActivityForConfigChanges() = detachActivity()

    override fun onReattachedToActivityForConfigChanges(b: ActivityPluginBinding) {
        binding = b
        b.addOnNewIntentListener(this)
        b.addRequestPermissionsResultListener(this)
    }

    override fun onDetachedFromActivity() = detachActivity()

    private fun detachActivity() {
        binding?.removeOnNewIntentListener(this)
        binding?.removeRequestPermissionsResultListener(this)
        binding = null
    }

    override fun onNewIntent(intent: Intent): Boolean {
        val tap = NotificationHelper.fromIntent(context, intent) ?: return false
        NotificationHelper.clearIntent(intent)
        deliverOpened(tap)
        return true
    }

    // endregion

    private fun deliverOpened(tap: Map<String, String>) {
        if (dartAskedInitial) sendToDart("onOpened", tap) else pendingInitial = tap
    }

    internal fun sendToDart(method: String, args: Any?) {
        main.post { channel.invokeMethod(method, args) }
    }

    internal fun isInForeground(): Boolean {
        val info = ActivityManager.RunningAppProcessInfo()
        ActivityManager.getMyMemoryState(info)
        return info.importance == ActivityManager.RunningAppProcessInfo.IMPORTANCE_FOREGROUND
    }

    // region Method channel

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "isSupported" -> result.success(provider?.isSupported(context) == true)
            "provider" -> result.success(provider?.name)
            "openSettings" -> result.success(openNotificationSettings())
            "permission" -> result.success(permissionString())
            "requestPermission" -> requestPermission(result)
            "register" -> register(call.argument<String>("vapid"), result)
            "unregister" -> {
                provider?.unregister(context)
                result.success(null)
            }
            "initialMessage" -> {
                dartAskedInitial = true
                val m = pendingInitial
                pendingInitial = null
                result.success(m)
            }
            "showLocal" -> {
                val id = call.argument<String>("id")
                if (id == null || !NotificationHelper.isValidId(id)) {
                    result.error("bad-args", "id", null)
                    return
                }
                NotificationHelper.show(
                    context,
                    id,
                    call.argument<String>("title") ?: context.getString(R.string.liso_push_notif_title),
                    call.argument<String>("body") ?: context.getString(R.string.liso_push_notif_body),
                    call.argument<Number>("timeoutMs")?.toLong(),
                )
                result.success(null)
            }
            "listDelivered" -> result.success(NotificationHelper.activeIds(context))
            "cancelLocal" -> {
                val id = call.argument<String>("id")
                if (id == null || !NotificationHelper.isValidId(id)) {
                    result.error("bad-args", "id", null)
                    return
                }
                NotificationHelper.cancel(context, id)
                result.success(null)
            }
            else -> result.notImplemented()
        }
    }

    private fun register(vapid: String?, result: MethodChannel.Result) {
        val p = provider
        if (p == null || !p.isSupported(context)) {
            result.error("unsupported", "no push provider in this build", null)
            return
        }
        var answered = false
        p.register(context, activity, vapid?.takeIf { it.isNotBlank() }) { reg, error ->
            main.post {
                if (answered) return@post
                answered = true
                when {
                    reg != null -> result.success(reg)
                    error == "unsupported" -> result.error("unsupported", null, null)
                    else -> result.error(error ?: "failed", null, null)
                }
            }
        }
    }

    // endregion

    // region Permission (POST_NOTIFICATIONS, Android 13+)

    /** This app's notification settings (where a denied permission is turned back on). */
    private fun openNotificationSettings(): Boolean {
        val intent = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS)
                .putExtra(Settings.EXTRA_APP_PACKAGE, context.packageName)
        } else {
            Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS)
                .setData(Uri.fromParts("package", context.packageName, null))
        }
        val a = activity
        if (a == null) intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        return try {
            (a ?: context).startActivity(intent)
            true
        } catch (_: Exception) {
            false
        }
    }

    private val prefs get() = context.getSharedPreferences("liso_push", Context.MODE_PRIVATE)

    private fun permissionString(): String {
        val nm = context.getSystemService(NotificationManager::class.java)
        val enabled = nm?.areNotificationsEnabled() == true
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) {
            return if (enabled) "granted" else "denied"
        }
        val granted = context.checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) ==
            PackageManager.PERMISSION_GRANTED
        return when {
            granted && enabled -> "granted"
            granted -> "denied" // allowed, but the user switched notifications off in settings
            prefs.getBoolean("asked", false) -> "denied"
            else -> "notDetermined"
        }
    }

    private fun requestPermission(result: MethodChannel.Result) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) {
            result.success(permissionString())
            return
        }
        val a = activity
        val granted = context.checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) ==
            PackageManager.PERMISSION_GRANTED
        if (granted || a == null || permissionResult != null) {
            result.success(permissionString())
            return
        }
        permissionResult = result
        prefs.edit().putBoolean("asked", true).apply()
        a.requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), REQUEST_CODE)
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray,
    ): Boolean {
        if (requestCode != REQUEST_CODE) return false
        val r = permissionResult ?: return true
        permissionResult = null
        r.success(permissionString())
        return true
    }

    // endregion

    companion object {
        private const val REQUEST_CODE = 0x4C50
        const val PROVIDER_META = "com.liso.push.PROVIDER"

        private fun loadProvider(context: Context): LisoPushProvider? = try {
            val info = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                context.packageManager.getApplicationInfo(
                    context.packageName,
                    PackageManager.ApplicationInfoFlags.of(PackageManager.GET_META_DATA.toLong()),
                )
            } else {
                @Suppress("DEPRECATION")
                context.packageManager.getApplicationInfo(context.packageName, PackageManager.GET_META_DATA)
            }
            val name = info.metaData?.getString(PROVIDER_META)
            if (name.isNullOrBlank()) {
                null
            } else {
                Class.forName(name).getDeclaredConstructor().newInstance() as LisoPushProvider
            }
        } catch (_: Throwable) {
            null
        }
    }
}
