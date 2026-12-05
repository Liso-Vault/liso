// SPDX-License-Identifier: AGPL-3.0-only
package com.liso.app.push

import android.content.Context
import com.google.firebase.FirebaseApp
import com.google.firebase.FirebaseOptions
import com.liso.app.R

/**
 * Initializes the default FirebaseApp from the `liso_fcm_*` string resources that
 * app/build.gradle.kts generates for the play flavor (from android/firebase.properties), so no
 * google-services plugin or google-services.json is needed. MOCK values mean "not configured".
 */
object FirebaseBootstrap {
    fun isConfigured(context: Context): Boolean =
        listOf(
            R.string.liso_fcm_app_id,
            R.string.liso_fcm_api_key,
            R.string.liso_fcm_project_id,
            R.string.liso_fcm_sender_id,
        ).none { context.getString(it).startsWith("MOCK_") }

    /** Returns true when the default app exists (now or already). */
    @Synchronized
    fun ensure(context: Context): Boolean {
        if (FirebaseApp.getApps(context).isNotEmpty()) return true
        if (!isConfigured(context)) return false
        val options = FirebaseOptions.Builder()
            .setApplicationId(context.getString(R.string.liso_fcm_app_id))
            .setApiKey(context.getString(R.string.liso_fcm_api_key))
            .setProjectId(context.getString(R.string.liso_fcm_project_id))
            .setGcmSenderId(context.getString(R.string.liso_fcm_sender_id))
            .build()
        return try {
            FirebaseApp.initializeApp(context.applicationContext, options)
            true
        } catch (_: IllegalStateException) {
            FirebaseApp.getApps(context).isNotEmpty()
        }
    }
}
