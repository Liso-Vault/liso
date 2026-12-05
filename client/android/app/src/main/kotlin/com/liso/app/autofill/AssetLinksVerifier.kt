package com.liso.app.autofill

import android.content.pm.SigningInfo
import org.json.JSONArray
import org.json.JSONObject
import java.io.ByteArrayOutputStream
import java.net.HttpURLConnection
import java.net.URL
import java.security.MessageDigest
import java.util.concurrent.ConcurrentHashMap

/**
 * Digital Asset Links check for native (non-browser) apps asking Liso for a passkey: the app
 * may use passkeys of `rpId` only if `https://<rpId>/.well-known/assetlinks.json` lists its
 * package and one of its signing certificates. Browsers are checked by origin instead.
 *
 * Fetches only the relying party's own site (the one the app is about to talk to anyway), never
 * a third-party verification service. Blocking: call off the main thread.
 */
object AssetLinksVerifier {
    private const val RELATION_LOGIN = "delegate_permission/common.get_login_creds"
    private const val RELATION_URLS = "delegate_permission/common.handle_all_urls"
    private const val MAX_BYTES = 256 * 1024
    private const val TIMEOUT_MS = 5_000
    private const val TTL_OK_MS = 6 * 60 * 60 * 1000L
    private const val TTL_FAIL_MS = 5 * 60 * 1000L

    private val cache = ConcurrentHashMap<String, Pair<Long, Boolean>>()

    /** SHA-256 fingerprints (`AA:BB:...`) of every certificate the app is signed with or rotated from. */
    fun certFingerprints(signingInfo: SigningInfo): List<String> {
        val certs = if (signingInfo.hasMultipleSigners()) {
            signingInfo.apkContentsSigners
        } else {
            signingInfo.signingCertificateHistory
        } ?: return emptyList()
        return certs.map { sig ->
            MessageDigest.getInstance("SHA-256").digest(sig.toByteArray())
                .joinToString(":") { "%02X".format(it) }
        }
    }

    fun isAppAssociated(rpId: String, packageName: String, fingerprints: List<String>): Boolean {
        if (rpId.isBlank() || packageName.isBlank() || fingerprints.isEmpty()) return false
        val key = "$rpId|$packageName|${fingerprints.sorted().joinToString(",")}"
        val now = System.currentTimeMillis()
        cache[key]?.let { (at, ok) ->
            if (now - at < (if (ok) TTL_OK_MS else TTL_FAIL_MS)) return ok
        }
        val wanted = fingerprints.map { it.uppercase() }.toSet()
        val ok = try {
            val statements = fetch("https://$rpId/.well-known/assetlinks.json") ?: JSONArray()
            matches(statements, packageName, wanted, allowInclude = true)
        } catch (_: Exception) {
            false
        }
        cache[key] = now to ok
        return ok
    }

    private fun matches(
        statements: JSONArray,
        packageName: String,
        wanted: Set<String>,
        allowInclude: Boolean,
    ): Boolean {
        for (i in 0 until statements.length()) {
            val st = statements.optJSONObject(i) ?: continue
            val include = st.optString("include")
            if (include.isNotBlank()) {
                // One level of `include` (https only), as Google's verifier supports.
                if (allowInclude && include.startsWith("https://")) {
                    val inner = try { fetch(include) } catch (_: Exception) { null }
                    if (inner != null && matches(inner, packageName, wanted, allowInclude = false)) {
                        return true
                    }
                }
                continue
            }
            if (!hasRelation(st.optJSONArray("relation"))) continue
            val target = st.optJSONObject("target") ?: continue
            if (target.optString("namespace") != "android_app") continue
            if (target.optString("package_name") != packageName) continue
            val fps = target.optJSONArray("sha256_cert_fingerprints") ?: continue
            for (j in 0 until fps.length()) {
                if (fps.optString(j).trim().uppercase() in wanted) return true
            }
        }
        return false
    }

    private fun hasRelation(relations: JSONArray?): Boolean {
        if (relations == null) return false
        for (i in 0 until relations.length()) {
            val r = relations.optString(i)
            if (r == RELATION_LOGIN || r == RELATION_URLS) return true
        }
        return false
    }

    private fun fetch(url: String): JSONArray? {
        val conn = URL(url).openConnection() as HttpURLConnection
        try {
            conn.instanceFollowRedirects = false // the spec forbids redirects for this file
            conn.connectTimeout = TIMEOUT_MS
            conn.readTimeout = TIMEOUT_MS
            conn.setRequestProperty("Accept", "application/json")
            if (conn.responseCode != HttpURLConnection.HTTP_OK) return null
            val out = ByteArrayOutputStream()
            conn.inputStream.use { input ->
                val buf = ByteArray(8192)
                while (true) {
                    val n = input.read(buf)
                    if (n < 0) break
                    out.write(buf, 0, n)
                    if (out.size() > MAX_BYTES) return null
                }
            }
            val text = out.toString(Charsets.UTF_8.name()).trim()
            return if (text.startsWith("[")) JSONArray(text) else JSONArray().put(JSONObject(text))
        } finally {
            conn.disconnect()
        }
    }
}
