package com.liso.app

import android.content.ClipData
import android.content.ClipDescription
import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.PersistableBundle
import android.provider.Settings
import android.view.WindowManager
import android.view.autofill.AutofillManager
import com.liso.app.autofill.AutofillStore
import com.liso.app.autofill.LisoAutofillService
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.util.UUID

// FlutterFragmentActivity: required by biometric_storage (BiometricPrompt).
class MainActivity : FlutterFragmentActivity() {
    private val handler = Handler(Looper.getMainLooper())
    private var pendingClear: Runnable? = null

    /** Random token in the extras of Liso's current clip; null once it is gone or cleared. */
    private var ourToken: String? = null
    private var clipListener: ClipboardManager.OnPrimaryClipChangedListener? = null

    private val clipboard: ClipboardManager
        get() = getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        com.liso.app.flavor.FlavorPlugins.register(flutterEngine)
        // Secure by default until Dart applies the user's setting.
        window.setFlags(WindowManager.LayoutParams.FLAG_SECURE, WindowManager.LayoutParams.FLAG_SECURE)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "com.liso.app/secure")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "setSecure" -> {
                        if (call.arguments as? Boolean != false) {
                            window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
                        } else {
                            window.clearFlags(WindowManager.LayoutParams.FLAG_SECURE)
                        }
                        result.success(null)
                    }
                    "copySensitive" -> {
                        val args = call.arguments as? Map<*, *>
                        val text = args?.get("text") as? String ?: (call.arguments as? String ?: "")
                        val seconds = (args?.get("clearAfterSeconds") as? Number)?.toLong() ?: 0L
                        copySensitive(text, seconds)
                        result.success(0)
                    }
                    "clearIfOurs" -> result.success(clearIfOurs())
                    else -> result.notImplemented()
                }
            }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "com.liso.app/autofill")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "isSupported" -> {
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                            val afm = getSystemService(AutofillManager::class.java)
                            result.success(afm != null && afm.isAutofillSupported)
                        } else {
                            result.success(false)
                        }
                    }
                    "isEnabled" -> {
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                            val afm = getSystemService(AutofillManager::class.java)
                            result.success(afm != null && afm.hasEnabledAutofillServices())
                        } else {
                            result.success(false)
                        }
                    }
                    "openSettings" -> {
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                            try {
                                val intent = Intent(Settings.ACTION_REQUEST_SET_AUTOFILL_SERVICE).apply {
                                    data = Uri.parse("package:$packageName")
                                }
                                startActivity(intent)
                                result.success(true)
                            } catch (_: Exception) {
                                result.success(false)
                            }
                        } else {
                            result.success(false)
                        }
                    }
                    "openPasskeyProviderSettings" -> {
                        // Android 14+ "Passwords, passkeys and autofill" provider picker; older
                        // versions fall back to the autofill service picker, then Settings.
                        val intents = listOf(
                            Intent("android.settings.CREDENTIAL_PROVIDER")
                                .setData(Uri.parse("package:$packageName")),
                            Intent(Settings.ACTION_REQUEST_SET_AUTOFILL_SERVICE)
                                .setData(Uri.parse("package:$packageName")),
                            Intent(Settings.ACTION_SETTINGS),
                        )
                        var opened = false
                        for (i in intents) {
                            try {
                                startActivity(i)
                                opened = true
                                break
                            } catch (_: Exception) {
                            }
                        }
                        result.success(opened)
                    }
                    "syncCredentials" -> {
                        val args = call.arguments as? Map<*, *>
                        @Suppress("UNCHECKED_CAST")
                        val creds = (args?.get("credentials") as? List<Map<*, *>>) ?: emptyList()
                        @Suppress("UNCHECKED_CAST")
                        val passkeys = (args?.get("passkeys") as? List<Map<*, *>>) ?: emptyList()
                        AutofillStore.saveCredentials(applicationContext, creds)
                        AutofillStore.savePasskeys(applicationContext, passkeys)
                        result.success(null)
                    }
                    "clearCredentials" -> {
                        AutofillStore.clearCredentials(applicationContext)
                        result.success(null)
                    }
                    "setSandboxActive" -> {
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                            val args = call.arguments as? Map<*, *>
                            LisoAutofillService.sandboxActive =
                                (args?.get("active") as? Boolean) ?: false
                        }
                        result.success(null)
                    }
                    "peekPendingSaves" -> {
                        result.success(AutofillStore.peekPendingSaves(applicationContext))
                    }
                    "ackPendingSaves" -> {
                        @Suppress("UNCHECKED_CAST")
                        val ids = (call.argument<List<Any?>>("ids") ?: emptyList())
                            .filterIsInstance<String>()
                        AutofillStore.ackPendingSaves(applicationContext, ids)
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }
    }

    private fun copySensitive(text: String, clearAfterSeconds: Long) {
        val cm = clipboard
        val token = UUID.randomUUID().toString()
        val clip = ClipData.newPlainText("Liso", text)
        val extras = PersistableBundle()
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            extras.putBoolean(ClipDescription.EXTRA_IS_SENSITIVE, true)
        } else {
            extras.putBoolean("android.content.extra.IS_SENSITIVE", true)
        }
        extras.putString(TOKEN_EXTRA, token)
        clip.description.extras = extras
        ourToken = token
        cm.setPrimaryClip(clip)
        if (clipListener == null) {
            // Delivered while Liso is in the foreground: notices a newer copy from elsewhere.
            val l = ClipboardManager.OnPrimaryClipChangedListener {
                val d = try { clipboard.primaryClipDescription } catch (_: Exception) { null }
                if (d != null && d.extras?.getString(TOKEN_EXTRA) != ourToken) ourToken = null
            }
            cm.addPrimaryClipChangedListener(l)
            clipListener = l
        }
        pendingClear?.let { handler.removeCallbacks(it) }
        pendingClear = null
        if (clearAfterSeconds > 0) {
            // Runs on the main looper while the process lives, also in the background, where
            // Dart may be paused and Android 10+ refuses clipboard reads.
            val r = Runnable { clearIfOurs() }
            pendingClear = r
            handler.postDelayed(r, clearAfterSeconds * 1000)
        }
    }

    /**
     * Clears Liso's clip. When the clipboard is readable (foreground) it clears only if the clip
     * still carries Liso's token; when it is not (background on Android 10+), it clears unless
     * the change listener saw another copy. Documented limit: a copy made in another app while
     * Liso was in the background can be cleared.
     */
    private fun clearIfOurs(): Boolean {
        val token = ourToken ?: return false
        pendingClear?.let { handler.removeCallbacks(it) }
        pendingClear = null
        val cm = clipboard
        val d = try { cm.primaryClipDescription } catch (_: Exception) { null }
        if (d != null && d.extras?.getString(TOKEN_EXTRA) != token) {
            ourToken = null
            return false
        }
        ourToken = null
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                cm.clearPrimaryClip()
            } else {
                cm.setPrimaryClip(ClipData.newPlainText("", ""))
            }
        } catch (_: Exception) {
            return false
        }
        return true
    }

    override fun onDestroy() {
        // The delayed clear dies with the activity, so clear now rather than never.
        if (pendingClear != null) clearIfOurs()
        clipListener?.let { clipboard.removePrimaryClipChangedListener(it) }
        clipListener = null
        super.onDestroy()
    }

    private companion object {
        const val TOKEN_EXTRA = "com.liso.app.CLIP_TOKEN"
    }
}
