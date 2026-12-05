// SPDX-License-Identifier: AGPL-3.0-only
package com.liso.app.push

import com.liso.push.LisoPushHub
import org.json.JSONObject
import org.unifiedpush.android.connector.FailedReason
import org.unifiedpush.android.connector.PushService
import org.unifiedpush.android.connector.data.PushEndpoint
import org.unifiedpush.android.connector.data.PushMessage

/**
 * UnifiedPush events. Messages are RFC 8291 encrypted by Liso Cloud with the endpoint's keys;
 * the connector decrypts them. The plaintext is only `{"t":"aa","id":"..."}`.
 */
class LisoUnifiedPushService : PushService() {
    override fun onNewEndpoint(endpoint: PushEndpoint, instance: String) {
        if (instance != UnifiedPushProvider.INSTANCE) return
        val reg = mutableMapOf<String, Any>("provider" to "unifiedpush", "endpoint" to endpoint.url)
        endpoint.pubKeySet?.let { reg["keys"] = mapOf("p256dh" to it.pubKey, "auth" to it.auth) }
        LisoPushHub.onNewRegistration(reg)
    }

    override fun onMessage(message: PushMessage, instance: String) {
        if (instance != UnifiedPushProvider.INSTANCE || !message.decrypted) return
        val data = try {
            val json = JSONObject(String(message.content, Charsets.UTF_8))
            mapOf("t" to json.optString("t"), "id" to json.optString("id"))
        } catch (_: Exception) {
            return
        }
        LisoPushHub.onMessage(this, data)
    }

    override fun onRegistrationFailed(reason: FailedReason, instance: String) {
        if (instance != UnifiedPushProvider.INSTANCE) return
        LisoPushHub.onRegistrationFailed(
            if (reason == FailedReason.ACTION_REQUIRED) "unsupported" else "failed",
        )
    }

    override fun onUnregistered(instance: String) {}
}
