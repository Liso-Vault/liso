// SPDX-License-Identifier: AGPL-3.0-only
package com.liso.app.push

import android.app.Activity
import android.content.Context
import com.liso.push.LisoPushHub
import com.liso.push.LisoPushProvider
import org.unifiedpush.android.connector.UnifiedPush

/**
 * UnifiedPush transport of the `foss` flavor (named in src/foss/AndroidManifest.xml). The
 * endpoint arrives asynchronously in [LisoUnifiedPushService.onNewEndpoint], which completes the
 * pending register call through LisoPushHub.
 */
class UnifiedPushProvider : LisoPushProvider {
    override val name = "unifiedpush"

    override fun isSupported(context: Context): Boolean =
        UnifiedPush.getAckDistributor(context) != null ||
            UnifiedPush.getDistributors(context).isNotEmpty()

    override fun register(
        context: Context,
        activity: Activity?,
        vapid: String?,
        callback: (Map<String, Any>?, String?) -> Unit,
    ) {
        val app = context.applicationContext
        val doRegister = {
            LisoPushHub.awaitRegistration(REGISTER_TIMEOUT_MS, callback)
            try {
                UnifiedPush.register(app, INSTANCE, MESSAGE_FOR_DISTRIBUTOR, vapid)
            } catch (_: Exception) {
                // VAPID key not in the 87-char uncompressed base64url form: register without it.
                UnifiedPush.register(app, INSTANCE, MESSAGE_FOR_DISTRIBUTOR, null)
            }
        }
        when {
            UnifiedPush.getAckDistributor(app) != null -> doRegister()
            activity != null -> UnifiedPush.tryUseCurrentOrDefaultDistributor(activity) { ok ->
                if (ok) doRegister() else callback(null, "unsupported")
            }
            else -> callback(null, "failed")
        }
    }

    override fun unregister(context: Context) {
        UnifiedPush.unregister(context.applicationContext, INSTANCE)
    }

    companion object {
        const val INSTANCE = "liso-agent-approvals"
        private const val MESSAGE_FOR_DISTRIBUTOR = "Liso agent approvals"
        private const val REGISTER_TIMEOUT_MS = 30_000L
    }
}
