// SPDX-License-Identifier: AGPL-3.0-only
package com.liso.push

import android.app.Activity
import android.content.Context

/**
 * A push transport supplied by the app's flavor source set: FCM in `play`
 * (client/android/app/src/play), UnifiedPush in `foss` (client/android/app/src/foss).
 *
 * The app names its implementation in the manifest:
 * `<meta-data android:name="com.liso.push.PROVIDER" android:value="<class name>" />`.
 * The class needs a public no-argument constructor. Without the meta-data, push is unsupported.
 */
interface LisoPushProvider {
    /** `fcm` or `unifiedpush`. */
    val name: String

    /** Whether this build/device can register now (Play services present, a distributor installed). */
    fun isSupported(context: Context): Boolean

    /**
     * Registers and calls [callback] exactly once with the registration map
     * (`{provider, token?, endpoint?, keys?}`), or with null and an error code
     * (`unsupported`, `failed`). May run [callback] on any thread.
     *
     * @param activity the current activity, when one is attached (UnifiedPush uses it to let the
     *   user pick a distributor).
     * @param vapid base64url VAPID public key, when the build has one.
     */
    fun register(
        context: Context,
        activity: Activity?,
        vapid: String?,
        callback: (Map<String, Any>?, String?) -> Unit,
    )

    fun unregister(context: Context)
}
