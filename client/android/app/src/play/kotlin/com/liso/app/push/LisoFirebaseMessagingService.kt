// SPDX-License-Identifier: AGPL-3.0-only
package com.liso.app.push

import com.google.firebase.messaging.FirebaseMessagingService
import com.google.firebase.messaging.RemoteMessage
import com.liso.push.LisoPushHub

/**
 * FCM data messages `{t, id}` (no notification block, plan §6.5). LisoPushHub forwards them to
 * Dart in the foreground, or draws the generic local notification itself.
 */
class LisoFirebaseMessagingService : FirebaseMessagingService() {
    override fun onCreate() {
        FirebaseBootstrap.ensure(this)
        super.onCreate()
    }

    override fun onMessageReceived(message: RemoteMessage) {
        LisoPushHub.onMessage(this, message.data)
    }

    override fun onNewToken(token: String) {
        LisoPushHub.onNewRegistration(mapOf("provider" to "fcm", "token" to token))
    }
}
