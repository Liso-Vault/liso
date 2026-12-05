// SPDX-License-Identifier: AGPL-3.0-only
package com.liso.push

import android.content.Context
import android.os.Handler
import android.os.Looper

/**
 * Entry point for the flavor services (FirebaseMessagingService, UnifiedPush PushService), which
 * run whether or not a Flutter engine is alive.
 *
 * - [onMessage]: `aa` (approval waiting) is forwarded to Dart when the app is in the foreground;
 *   otherwise the generic local notification is drawn here (the engine may not be running).
 *   `ac` (approval closed elsewhere, cancelled or expired) removes that notification here, then
 *   tells Dart if an engine is attached.
 * - [onNewRegistration]: forwards a refreshed token/endpoint to Dart if it's listening, and
 *   completes a pending `register` call.
 */
object LisoPushHub {
    private val main = Handler(Looper.getMainLooper())

    @Volatile internal var plugin: LisoPushPlugin? = null

    private val pendingLock = Any()
    private val pendingRegister = mutableListOf<(Map<String, Any>?, String?) -> Unit>()

    /** A wake-up arrived. [data] is the raw payload; only `t` and `id` are read. */
    @JvmStatic
    fun onMessage(context: Context, data: Map<String, String>) {
        val t = data["t"] ?: return
        val id = data["id"] ?: return
        if (!NotificationHelper.isPushType(t) || !NotificationHelper.isValidId(id)) return
        val app = context.applicationContext
        if (t == NotificationHelper.TYPE_CLOSED) {
            main.post {
                NotificationHelper.cancel(app, id)
                plugin?.sendToDart("onMessage", mapOf("t" to t, "id" to id))
            }
            return
        }
        main.post {
            val p = plugin
            if (p != null && p.isInForeground()) {
                p.sendToDart("onMessage", mapOf("t" to t, "id" to id))
            } else {
                NotificationHelper.showDefault(app, id)
                p?.sendToDart("onMessage", mapOf("t" to t, "id" to id))
            }
        }
    }

    /** A new or refreshed registration from the provider. */
    @JvmStatic
    fun onNewRegistration(registration: Map<String, Any>) {
        val waiting = synchronized(pendingLock) {
            val copy = pendingRegister.toList()
            pendingRegister.clear()
            copy
        }
        main.post {
            if (waiting.isEmpty()) {
                plugin?.sendToDart("onToken", registration)
            } else {
                waiting.forEach { it(registration, null) }
            }
        }
    }

    /** Registration failed asynchronously (UnifiedPush). */
    @JvmStatic
    fun onRegistrationFailed(code: String) {
        val waiting = synchronized(pendingLock) {
            val copy = pendingRegister.toList()
            pendingRegister.clear()
            copy
        }
        main.post { waiting.forEach { it(null, code) } }
    }

    /**
     * For async providers: parks [callback] until [onNewRegistration] or [onRegistrationFailed]
     * (or [timeoutMs]) completes it.
     */
    @JvmStatic
    fun awaitRegistration(timeoutMs: Long, callback: (Map<String, Any>?, String?) -> Unit) {
        synchronized(pendingLock) { pendingRegister.add(callback) }
        main.postDelayed({
            val removed = synchronized(pendingLock) { pendingRegister.remove(callback) }
            if (removed) callback(null, "failed")
        }, timeoutMs)
    }
}
