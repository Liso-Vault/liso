// SPDX-License-Identifier: AGPL-3.0-only
package com.liso.app.push

import android.app.Activity
import android.content.Context
import android.content.pm.PackageManager
import com.google.firebase.messaging.FirebaseMessaging
import com.liso.push.LisoPushProvider

/** FCM transport of the `play` flavor (named in src/play/AndroidManifest.xml). */
class FcmPushProvider : LisoPushProvider {
    override val name = "fcm"

    override fun isSupported(context: Context): Boolean {
        if (!FirebaseBootstrap.isConfigured(context)) return false
        return try {
            context.packageManager.getPackageInfo("com.google.android.gms", 0)
            true
        } catch (_: PackageManager.NameNotFoundException) {
            false
        }
    }

    override fun register(
        context: Context,
        activity: Activity?,
        vapid: String?,
        callback: (Map<String, Any>?, String?) -> Unit,
    ) {
        if (!FirebaseBootstrap.ensure(context)) {
            callback(null, "unsupported")
            return
        }
        try {
            FirebaseMessaging.getInstance().token.addOnCompleteListener { task ->
                val token = if (task.isSuccessful) task.result else null
                if (token.isNullOrEmpty()) {
                    callback(null, "failed")
                } else {
                    callback(mapOf("provider" to name, "token" to token), null)
                }
            }
        } catch (_: Exception) {
            callback(null, "failed")
        }
    }

    override fun unregister(context: Context) {
        if (!FirebaseBootstrap.ensure(context)) return
        try {
            FirebaseMessaging.getInstance().deleteToken()
        } catch (_: Exception) {
        }
    }
}
