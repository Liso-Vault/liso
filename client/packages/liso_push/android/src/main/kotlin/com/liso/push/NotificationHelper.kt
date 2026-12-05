// SPDX-License-Identifier: AGPL-3.0-only
package com.liso.push

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.os.Build

/**
 * The "agent_approvals" channel and the generic, content-free approval notification. The
 * notification is tagged with the approval id so [cancel] can remove it once the request is
 * answered elsewhere or expires. Tapping opens the app's launcher activity with the id in
 * [EXTRA_ID]; [LisoPushPlugin] turns that into `opened` / `initialMessage`.
 */
object NotificationHelper {
    const val CHANNEL_ID = "agent_approvals"
    /** Push payload types (approvals plan A6): approval waiting, approval closed. */
    const val TYPE_APPROVAL = "aa"
    const val TYPE_CLOSED = "ac"
    /** Requests expire after LIMITS.approvalSeconds; the notification goes with them. */
    const val APPROVAL_TIMEOUT_MS = 120_000L
    const val EXTRA_TYPE = "com.liso.push.t"
    const val EXTRA_ID = "com.liso.push.id"
    private const val EXTRA_NONCE = "com.liso.push.nonce"
    private const val PREFS = "liso_push"
    private const val PREF_NONCE = "tap_nonce"
    private const val NOTIFICATION_ID = 0x4C49 // one id; the approval id is the tag

    private val idPattern = Regex("^[A-Za-z0-9_.:\\-]{1,128}$")
    private val typePattern = Regex("^[a-z0-9_]{1,16}$")

    /**
     * A random per-install value carried by our own PendingIntents. The launcher activity is
     * exported, so another app could start it with [EXTRA_ID]; without the nonce such an intent
     * is ignored and never reaches Dart as a tap.
     */
    private fun tapNonce(context: Context): String {
        val prefs = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        prefs.getString(PREF_NONCE, null)?.let { return it }
        val bytes = ByteArray(16).also { java.security.SecureRandom().nextBytes(it) }
        val nonce = bytes.joinToString("") { "%02x".format(it) }
        prefs.edit().putString(PREF_NONCE, nonce).apply()
        return nonce
    }

    fun isValidId(id: String) = idPattern.matches(id)
    fun isValidType(t: String) = typePattern.matches(t)
    /** Only these two types ever arrive by push. */
    fun isPushType(t: String) = t == TYPE_APPROVAL || t == TYPE_CLOSED

    fun ensureChannel(context: Context) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val nm = context.getSystemService(NotificationManager::class.java) ?: return
        if (nm.getNotificationChannel(CHANNEL_ID) != null) return
        val channel = NotificationChannel(
            CHANNEL_ID,
            context.getString(R.string.liso_push_channel_name),
            NotificationManager.IMPORTANCE_HIGH,
        ).apply {
            description = context.getString(R.string.liso_push_channel_description)
            lockscreenVisibility = Notification.VISIBILITY_PUBLIC // the text is generic
        }
        nm.createNotificationChannel(channel)
    }

    /**
     * The generic notification, text from the app's own string resources. It removes itself
     * when the request expires.
     */
    fun showDefault(context: Context, approvalId: String) {
        show(
            context,
            approvalId,
            context.getString(R.string.liso_push_notif_title),
            context.getString(R.string.liso_push_notif_body),
            APPROVAL_TIMEOUT_MS,
        )
    }

    /** [timeoutMs]: remove the notification after this long (the request's expiry), if > 0. */
    fun show(
        context: Context,
        approvalId: String,
        title: String,
        body: String,
        timeoutMs: Long? = null,
    ) {
        if (!isValidId(approvalId)) return
        val nm = context.getSystemService(NotificationManager::class.java) ?: return
        if (!nm.areNotificationsEnabled()) return
        ensureChannel(context)
        val launch = context.packageManager.getLaunchIntentForPackage(context.packageName) ?: return
        launch.apply {
            addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP)
            putExtra(EXTRA_TYPE, "aa")
            putExtra(EXTRA_ID, approvalId)
            putExtra(EXTRA_NONCE, tapNonce(context))
        }
        val pending = PendingIntent.getActivity(
            context,
            approvalId.hashCode(),
            launch,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Notification.Builder(context, CHANNEL_ID)
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(context).setPriority(Notification.PRIORITY_HIGH)
                .setDefaults(Notification.DEFAULT_ALL)
        }
        builder
            .setSmallIcon(R.drawable.liso_push_ic_notification)
            .setContentTitle(title)
            .setContentText(body)
            .setStyle(Notification.BigTextStyle().bigText(body))
            .setCategory(Notification.CATEGORY_MESSAGE)
            .setVisibility(Notification.VISIBILITY_PUBLIC)
            .setAutoCancel(true)
            .setContentIntent(pending)
        if (timeoutMs != null && timeoutMs > 0 && Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            builder.setTimeoutAfter(timeoutMs)
        }
        val notification = builder.build()
        try {
            nm.notify(approvalId, NOTIFICATION_ID, notification)
        } catch (_: SecurityException) {
            // POST_NOTIFICATIONS was revoked between the check and the call.
        }
    }

    fun cancel(context: Context, approvalId: String) {
        val nm = context.getSystemService(NotificationManager::class.java) ?: return
        nm.cancel(approvalId, NOTIFICATION_ID)
    }

    /** Approval ids of the Liso notifications currently shown. */
    fun activeIds(context: Context): List<String> {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.M) return emptyList()
        val nm = context.getSystemService(NotificationManager::class.java) ?: return emptyList()
        return try {
            nm.activeNotifications
                .filter { it.id == NOTIFICATION_ID && it.tag != null && isValidId(it.tag) }
                .map { it.tag }
                .distinct()
        } catch (_: Throwable) {
            emptyList()
        }
    }

    /** `{t, id}` from a tap intent, or null. */
    fun fromIntent(context: Context, intent: Intent?): Map<String, String>? {
        val id = intent?.getStringExtra(EXTRA_ID) ?: return null
        val t = intent.getStringExtra(EXTRA_TYPE) ?: "aa"
        if (!isValidId(id) || !isValidType(t)) return null
        val nonce = intent.getStringExtra(EXTRA_NONCE) ?: return null
        if (!java.security.MessageDigest.isEqual(nonce.toByteArray(), tapNonce(context).toByteArray())) {
            return null
        }
        return mapOf("t" to t, "id" to id)
    }

    /** Strips our extras so a recreated activity doesn't report the same tap twice. */
    fun clearIntent(intent: Intent?) {
        intent?.removeExtra(EXTRA_ID)
        intent?.removeExtra(EXTRA_TYPE)
        intent?.removeExtra(EXTRA_NONCE)
    }
}
