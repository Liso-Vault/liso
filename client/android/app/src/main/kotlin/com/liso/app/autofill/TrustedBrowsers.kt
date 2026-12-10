package com.liso.app.autofill

import android.content.Context
import android.content.pm.PackageInfo
import android.content.pm.PackageManager
import android.os.Build
import com.liso.app.R
import org.json.JSONObject
import java.security.MessageDigest
import java.util.concurrent.ConcurrentHashMap

/**
 * Browsers (and a few credential apps) allowed to speak for a website.
 *
 * Source: Google's privileged-apps list for Credential Manager
 * (https://www.gstatic.com/gpm-passkeys-privileged-apps/apps.json), release signatures only
 * (debug/userdebug keys are excluded: test keys can be reused by anyone). Stored in
 * `res/raw/liso_privileged_apps.json` in the format `CallingAppInfo.getOrigin(allowlist)` takes.
 *
 * Why it matters: Android autofill reports a `webDomain` that the app itself chooses. Any app
 * can claim to show "bank.com". Liso only uses that claim when the app is one of these browsers
 * and is signed with the listed certificate, or when the website vouches for the app through
 * Digital Asset Links ([AssetLinksVerifier]). Everything else is treated as a native app.
 */
object TrustedBrowsers {
    @Volatile private var json: String? = null
    @Volatile private var byPackage: Map<String, Set<String>>? = null

    /** Package -> (lastUpdateTime, trusted). Re-checked when the app is updated. */
    private val verdicts = ConcurrentHashMap<String, Pair<Long, Boolean>>()

    /** The allowlist JSON for `CallingAppInfo.getOrigin(...)`. */
    fun allowlistJson(context: Context): String {
        json?.let { return it }
        val text = context.resources.openRawResource(R.raw.liso_privileged_apps)
            .bufferedReader().use { it.readText() }
        json = text
        return text
    }

    private fun fingerprintsByPackage(context: Context): Map<String, Set<String>> {
        byPackage?.let { return it }
        val out = HashMap<String, Set<String>>()
        try {
            val apps = JSONObject(allowlistJson(context)).getJSONArray("apps")
            for (i in 0 until apps.length()) {
                val info = apps.getJSONObject(i).optJSONObject("info") ?: continue
                val pkg = info.optString("package_name").takeIf { it.isNotBlank() } ?: continue
                val sigs = info.optJSONArray("signatures") ?: continue
                val fps = HashSet<String>()
                for (j in 0 until sigs.length()) {
                    sigs.optJSONObject(j)?.optString("cert_fingerprint_sha256")
                        ?.trim()?.uppercase()?.takeIf { it.isNotEmpty() }?.let(fps::add)
                }
                if (fps.isNotEmpty()) out[pkg] = fps
            }
        } catch (_: Exception) {
            // A broken resource trusts nobody.
        }
        byPackage = out
        return out
    }

    fun isListed(context: Context, packageName: String?): Boolean =
        !packageName.isNullOrBlank() && fingerprintsByPackage(context).containsKey(packageName)

    /**
     * True when [packageName] is a listed browser AND the installed app is signed with one of its
     * listed certificates (a sideloaded app reusing a browser's package name is not trusted).
     */
    fun isTrusted(context: Context, packageName: String?): Boolean {
        if (packageName.isNullOrBlank()) return false
        val wanted = fingerprintsByPackage(context)[packageName] ?: return false
        val info = packageInfo(context, packageName) ?: return false
        verdicts[packageName]?.let { (updated, ok) ->
            if (updated == info.lastUpdateTime) return ok
        }
        val ok = signingFingerprints(info).any { it in wanted }
        verdicts[packageName] = info.lastUpdateTime to ok
        return ok
    }

    /** SHA-256 fingerprints (`AA:BB:...`) of an installed app's signing certificates. */
    fun signingFingerprints(context: Context, packageName: String): List<String> =
        packageInfo(context, packageName)?.let(::signingFingerprints) ?: emptyList()

    private fun packageInfo(context: Context, packageName: String): PackageInfo? = try {
        val pm = context.packageManager
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            pm.getPackageInfo(packageName, PackageManager.GET_SIGNING_CERTIFICATES)
        } else {
            @Suppress("DEPRECATION")
            pm.getPackageInfo(packageName, PackageManager.GET_SIGNATURES)
        }
    } catch (_: Exception) {
        null
    }

    private fun signingFingerprints(info: PackageInfo): List<String> {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            val signing = info.signingInfo ?: return emptyList()
            return AssetLinksVerifier.certFingerprints(signing)
        }
        @Suppress("DEPRECATION")
        val sigs = info.signatures ?: return emptyList()
        return sigs.map { sig ->
            MessageDigest.getInstance("SHA-256").digest(sig.toByteArray())
                .joinToString(":") { "%02X".format(it) }
        }
    }
}
