package com.liso.app.autofill

import android.content.Context
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import androidx.credentials.provider.CallingAppInfo
import org.json.JSONArray
import org.json.JSONObject
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

data class StoredCredential(
    val id: String,
    val title: String,
    val username: String,
    val password: String,
    val domains: List<String>,
    val packageNames: List<String>,
)

data class StoredPasskey(
    val id: String,
    val title: String,
    val rpId: String,
    val userName: String,
    val userHandle: String,
    val credentialId: String,
    val privateKey: String,
    val signCount: Int,
)

data class PendingSave(
    /** Stable id; Dart acknowledges it once the save is accepted or dismissed. */
    val id: String = java.util.UUID.randomUUID().toString(),
    val title: String,
    val username: String,
    val password: String,
    val domain: String?,
    val packageName: String?,
    val createdAtMs: Long,
    /**
     * False when [domain] was claimed by an app Liso can't verify (not a trusted browser and no
     * Digital Asset Links match). Such a save never updates an existing login.
     */
    val domainVerified: Boolean = true,
)

data class PendingPasskeySave(
    val id: String,
    val title: String,
    val rpId: String,
    val rpName: String?,
    val userName: String,
    val userDisplayName: String?,
    val userHandle: String,
    val credentialId: String,
    val privateKey: String,
    val algorithm: Int = -7,
    val signCount: Int = 0,
    val packageName: String?,
    val createdAtMs: Long,
)

/**
 * Hardware-backed Android KeyStore (AES-256-GCM) encrypted storage for Liso AutoFill
 * credentials and pending `onSaveRequest` entries. Never logs plaintext or secrets.
 */
object AutofillStore {
    private const val PREFS_NAME = "liso_autofill_store"
    private const val KEY_CREDS = "credentials_enc"
    private const val KEY_PASSKEYS = "passkeys_enc"
    private const val KEY_PENDING = "pending_saves_enc"
    private const val KEY_PENDING_PASSKEYS = "pending_passkey_saves_enc"
    private const val KEY_ALIAS = "com.liso.app.autofill.aes"
    private const val ANDROID_KEYSTORE = "AndroidKeyStore"
    private const val TRANSFORMATION = "AES/GCM/NoPadding"
    private const val GCM_TAG_BITS = 128
    private const val IV_BYTES = 12

    private fun getOrCreateKey(): SecretKey {
        val ks = KeyStore.getInstance(ANDROID_KEYSTORE).apply { load(null) }
        (ks.getKey(KEY_ALIAS, null) as? SecretKey)?.let { return it }
        val gen = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, ANDROID_KEYSTORE)
        val spec = KeyGenParameterSpec.Builder(
            KEY_ALIAS,
            KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT,
        )
            .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
            .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
            .setKeySize(256)
            .build()
        gen.init(spec)
        return gen.generateKey()
    }

    private fun encrypt(plaintext: String): String {
        val cipher = Cipher.getInstance(TRANSFORMATION)
        cipher.init(Cipher.ENCRYPT_MODE, getOrCreateKey())
        val iv = cipher.iv
        val ct = cipher.doFinal(plaintext.toByteArray(Charsets.UTF_8))
        val combined = ByteArray(iv.size + ct.size)
        System.arraycopy(iv, 0, combined, 0, iv.size)
        System.arraycopy(ct, 0, combined, iv.size, ct.size)
        return Base64.encodeToString(combined, Base64.NO_WRAP)
    }

    private fun decrypt(encoded: String): String? {
        return try {
            val combined = Base64.decode(encoded, Base64.NO_WRAP)
            if (combined.size <= IV_BYTES) return null
            val iv = combined.copyOfRange(0, IV_BYTES)
            val ct = combined.copyOfRange(IV_BYTES, combined.size)
            val cipher = Cipher.getInstance(TRANSFORMATION)
            cipher.init(Cipher.DECRYPT_MODE, getOrCreateKey(), GCMParameterSpec(GCM_TAG_BITS, iv))
            String(cipher.doFinal(ct), Charsets.UTF_8)
        } catch (_: Exception) {
            null
        }
    }

    fun saveCredentials(context: Context, rawList: List<Map<*, *>>) {
        val arr = JSONArray()
        for (item in rawList) {
            val obj = JSONObject()
            obj.put("id", item["id"] as? String ?: "")
            obj.put("title", item["title"] as? String ?: "")
            obj.put("username", item["username"] as? String ?: "")
            obj.put("password", item["password"] as? String ?: "")
            val domains = JSONArray()
            ((item["domains"] as? List<*>) ?: emptyList<Any>()).forEach {
                if (it is String && it.isNotBlank()) domains.put(it.lowercase())
            }
            obj.put("domains", domains)
            val pkgs = JSONArray()
            ((item["packageNames"] as? List<*>) ?: emptyList<Any>()).forEach {
                if (it is String && it.isNotBlank()) pkgs.put(it)
            }
            obj.put("packageNames", pkgs)
            arr.put(obj)
        }
        val enc = encrypt(arr.toString())
        context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
            .edit()
            .putString(KEY_CREDS, enc)
            .apply()
    }

    fun loadCredentials(context: Context): List<StoredCredential> {
        val prefs = context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
        val enc = prefs.getString(KEY_CREDS, null) ?: return emptyList()
        val json = decrypt(enc) ?: return emptyList()
        return try {
            val arr = JSONArray(json)
            val out = ArrayList<StoredCredential>(arr.length())
            for (i in 0 until arr.length()) {
                val obj = arr.getJSONObject(i)
                val domainsArr = obj.optJSONArray("domains") ?: JSONArray()
                val domains = (0 until domainsArr.length()).map { domainsArr.getString(it) }
                val pkgsArr = obj.optJSONArray("packageNames") ?: JSONArray()
                val pkgs = (0 until pkgsArr.length()).map { pkgsArr.getString(it) }
                out.add(
                    StoredCredential(
                        id = obj.optString("id"),
                        title = obj.optString("title"),
                        username = obj.optString("username"),
                        password = obj.optString("password"),
                        domains = domains,
                        packageNames = pkgs,
                    ),
                )
            }
            out
        } catch (_: Exception) {
            emptyList()
        }
    }

    fun matchCredentials(
        context: Context,
        webDomain: String?,
        packageName: String?,
    ): List<StoredCredential> {
        val all = loadCredentials(context)
        if (all.isEmpty()) return emptyList()
        val normDomain = webDomain?.trim()?.lowercase()?.trimEnd('.')?.takeIf { it.isNotBlank() }
        val normDomainNoWww = normDomain?.let { stripLeadingWww(it) }
        val normPkg = packageName?.takeIf { it.isNotBlank() }

        val exact = mutableListOf<StoredCredential>()
        val related = mutableListOf<StoredCredential>()
        for (c in all) {
            // On a website the package is the browser's, shared by every site: match by
            // domain only.
            if (normDomain == null && normPkg != null && c.packageNames.contains(normPkg)) {
                exact.add(c)
                continue
            }
            if (normDomain != null && normDomainNoWww != null && !isPublicSuffix(normDomainNoWww)) {
                val storedNorms = c.domains
                    .map { it.trim().lowercase().trimEnd('.') }
                    .filter { it.isNotBlank() && !isPublicSuffix(stripLeadingWww(it)) }
                if (storedNorms.any { d ->
                        d == normDomain || stripLeadingWww(d) == normDomainNoWww
                    }
                ) {
                    exact.add(c)
                    continue
                }
                if (storedNorms.any { d ->
                        val dBase = stripLeadingWww(d)
                        normDomainNoWww.endsWith(".$dBase") || dBase.endsWith(".$normDomainNoWww")
                    }
                ) {
                    related.add(c)
                }
            }
        }
        val matched = exact + related
        // Never leak unrelated credentials onto an unmatched website or app (phishing protection).
        if (normDomain != null || normPkg != null) {
            return matched.take(10)
        }
        return all.take(6)
    }

    fun clearCredentials(context: Context) {
        context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
            .edit()
            .remove(KEY_CREDS)
            .remove(KEY_PASSKEYS)
            .apply()
    }

    fun savePasskeys(context: Context, rawList: List<Map<*, *>>) {
        val arr = JSONArray()
        for (item in rawList) {
            val obj = JSONObject()
            obj.put("id", item["id"] as? String ?: "")
            obj.put("title", item["title"] as? String ?: "")
            obj.put("rpId", (item["rpId"] as? String ?: "").lowercase())
            obj.put("userName", item["userName"] as? String ?: "")
            obj.put("userHandle", item["userHandle"] as? String ?: "")
            obj.put("credentialId", item["credentialId"] as? String ?: "")
            obj.put("privateKey", item["privateKey"] as? String ?: "")
            obj.put("signCount", (item["signCount"] as? Number)?.toInt() ?: 0)
            arr.put(obj)
        }
        // A passkey created here but not yet imported into the vault (still pending) must stay
        // usable for sign-in; the vault list Dart sends does not contain it yet.
        val synced = rawList.mapNotNull { it["credentialId"] as? String }.toSet()
        for (p in loadPendingPasskeySaves(context)) {
            if (p.credentialId.isBlank() || p.credentialId in synced) continue
            val obj = JSONObject()
            obj.put("id", p.id)
            obj.put("title", p.title)
            obj.put("rpId", p.rpId.lowercase())
            obj.put("userName", p.userName)
            obj.put("userHandle", p.userHandle)
            obj.put("credentialId", p.credentialId)
            obj.put("privateKey", p.privateKey)
            obj.put("signCount", p.signCount)
            arr.put(obj)
        }
        val enc = encrypt(arr.toString())
        context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
            .edit()
            .putString(KEY_PASSKEYS, enc)
            .apply()
    }

    fun loadPasskeys(context: Context): List<StoredPasskey> {
        val prefs = context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
        val enc = prefs.getString(KEY_PASSKEYS, null) ?: return emptyList()
        val json = decrypt(enc) ?: return emptyList()
        return try {
            val arr = JSONArray(json)
            (0 until arr.length()).map { i ->
                val obj = arr.getJSONObject(i)
                StoredPasskey(
                    id = obj.optString("id"),
                    title = obj.optString("title"),
                    rpId = obj.optString("rpId"),
                    userName = obj.optString("userName"),
                    userHandle = obj.optString("userHandle"),
                    credentialId = obj.optString("credentialId"),
                    privateKey = obj.optString("privateKey"),
                    signCount = obj.optInt("signCount", 0),
                )
            }
        } catch (_: Exception) {
            emptyList()
        }
    }

    fun addPasskey(context: Context, passkey: StoredPasskey) {
        val current = loadPasskeys(context)
            .filterNot { it.id == passkey.id || it.credentialId == passkey.credentialId }
            .toMutableList()
        current.add(passkey)
        val arr = JSONArray()
        for (pk in current) {
            val obj = JSONObject()
            obj.put("id", pk.id)
            obj.put("title", pk.title)
            obj.put("rpId", pk.rpId.lowercase())
            obj.put("userName", pk.userName)
            obj.put("userHandle", pk.userHandle)
            obj.put("credentialId", pk.credentialId)
            obj.put("privateKey", pk.privateKey)
            obj.put("signCount", pk.signCount)
            arr.put(obj)
        }
        val enc = encrypt(arr.toString())
        context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
            .edit()
            .putString(KEY_PASSKEYS, enc)
            .apply()
    }

    fun matchPasskeys(
        context: Context,
        rpId: String?,
        allowCredentialIds: Set<String>? = null,
    ): List<StoredPasskey> {
        val norm = rpId?.trim()?.lowercase()?.trimEnd('.')?.takeIf { it.isNotBlank() }
            ?: return emptyList()
        if (isPublicSuffix(norm)) return emptyList()
        val all = loadPasskeys(context)
        return all.filter { pk ->
            pk.credentialId.isNotBlank() &&
                pk.rpId.trim().lowercase().trimEnd('.') == norm &&
                (allowCredentialIds.isNullOrEmpty() || pk.credentialId in allowCredentialIds)
        }.take(10)
    }

    fun addPendingSave(context: Context, save: PendingSave) {
        synchronized(this) {
            val kept = loadPendingSaves(context).filterNot {
                it.domain == save.domain && it.packageName == save.packageName &&
                    it.username.equals(save.username, ignoreCase = true)
            }
            writePendingSaves(context, kept + save)
        }
    }

    private fun writePendingSaves(context: Context, saves: List<PendingSave>) {
        val prefs = context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
        if (saves.isEmpty()) {
            prefs.edit().remove(KEY_PENDING).apply()
            return
        }
        val arr = JSONArray()
        for (s in saves) {
            val obj = JSONObject()
            obj.put("id", s.id)
            obj.put("title", s.title)
            obj.put("username", s.username)
            obj.put("password", s.password)
            if (s.domain != null) obj.put("domain", s.domain)
            if (s.packageName != null) obj.put("packageName", s.packageName)
            obj.put("createdAtMs", s.createdAtMs)
            obj.put("domainVerified", s.domainVerified)
            arr.put(obj)
        }
        prefs.edit().putString(KEY_PENDING, encrypt(arr.toString())).apply()
    }

    fun addPendingPasskeySave(context: Context, save: PendingPasskeySave) {
        synchronized(this) {
            writePendingPasskeySaves(context, loadPendingPasskeySaves(context) + save)
        }
    }

    private fun writePendingPasskeySaves(context: Context, saves: List<PendingPasskeySave>) {
        val prefs = context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
        if (saves.isEmpty()) {
            prefs.edit().remove(KEY_PENDING_PASSKEYS).apply()
            return
        }
        val arr = JSONArray()
        for (s in saves) {
            val obj = JSONObject()
            obj.put("id", s.id)
            obj.put("title", s.title)
            obj.put("rpId", s.rpId.lowercase())
            if (s.rpName != null) obj.put("rpName", s.rpName)
            obj.put("userName", s.userName)
            if (s.userDisplayName != null) obj.put("userDisplayName", s.userDisplayName)
            obj.put("userHandle", s.userHandle)
            obj.put("credentialId", s.credentialId)
            obj.put("privateKey", s.privateKey)
            obj.put("algorithm", s.algorithm)
            obj.put("signCount", s.signCount)
            if (s.packageName != null) obj.put("packageName", s.packageName)
            obj.put("createdAtMs", s.createdAtMs)
            arr.put(obj)
        }
        prefs.edit().putString(KEY_PENDING_PASSKEYS, encrypt(arr.toString())).apply()
    }

    /**
     * Returns pending password and passkey saves without removing them. Dart removes each one
     * with [ackPendingSaves] only after it is in the vault (or the user dismissed it), so a
     * failed vault write or a killed process never loses a passkey the site already registered.
     */
    fun peekPendingSaves(context: Context): List<Map<String, Any?>> {
        val passwordMaps = loadPendingSaves(context).map { s ->
            mapOf(
                "kind" to "password",
                "id" to s.id,
                "title" to s.title,
                "username" to s.username,
                "password" to s.password,
                "domain" to s.domain,
                "packageName" to s.packageName,
                "createdAtMs" to s.createdAtMs,
                "domainVerified" to s.domainVerified,
            )
        }
        val passkeyMaps = loadPendingPasskeySaves(context).map { s ->
            mapOf(
                "kind" to "passkey",
                "id" to s.id,
                "title" to s.title,
                "rpId" to s.rpId,
                "rpName" to s.rpName,
                "userName" to s.userName,
                "userDisplayName" to s.userDisplayName,
                "username" to s.userName,
                "domain" to s.rpId,
                "userHandle" to s.userHandle,
                "credentialId" to s.credentialId,
                "privateKey" to s.privateKey,
                "algorithm" to s.algorithm,
                "signCount" to s.signCount,
                "packageName" to s.packageName,
                "createdAtMs" to s.createdAtMs,
            )
        }
        return passwordMaps + passkeyMaps
    }

    /** Removes the pending saves with these ids (both kinds). */
    fun ackPendingSaves(context: Context, ids: Collection<String>) {
        if (ids.isEmpty()) return
        val drop = ids.toSet()
        synchronized(this) {
            val pw = loadPendingSaves(context)
            val keptPw = pw.filterNot { it.id in drop }
            if (keptPw.size != pw.size) writePendingSaves(context, keptPw)
            val pk = loadPendingPasskeySaves(context)
            val keptPk = pk.filterNot { it.id in drop }
            if (keptPk.size != pk.size) writePendingPasskeySaves(context, keptPk)
        }
    }

    private fun loadPendingPasskeySaves(context: Context): List<PendingPasskeySave> {
        val prefs = context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
        val enc = prefs.getString(KEY_PENDING_PASSKEYS, null) ?: return emptyList()
        val json = decrypt(enc) ?: return emptyList()
        return try {
            val arr = JSONArray(json)
            (0 until arr.length()).map { i ->
                val obj = arr.getJSONObject(i)
                PendingPasskeySave(
                    id = obj.optString("id"),
                    title = obj.optString("title"),
                    rpId = obj.optString("rpId"),
                    rpName = obj.optString("rpName").takeIf { it.isNotBlank() },
                    userName = obj.optString("userName"),
                    userDisplayName = obj.optString("userDisplayName").takeIf { it.isNotBlank() },
                    userHandle = obj.optString("userHandle"),
                    credentialId = obj.optString("credentialId"),
                    privateKey = obj.optString("privateKey"),
                    algorithm = obj.optInt("algorithm", -7),
                    signCount = obj.optInt("signCount", 0),
                    packageName = obj.optString("packageName").takeIf { it.isNotBlank() },
                    createdAtMs = obj.optLong("createdAtMs", 0L),
                )
            }
        } catch (_: Exception) {
            emptyList()
        }
    }

    private fun loadPendingSaves(context: Context): List<PendingSave> {
        val prefs = context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
        val enc = prefs.getString(KEY_PENDING, null) ?: return emptyList()
        val json = decrypt(enc) ?: return emptyList()
        return try {
            val arr = JSONArray(json)
            (0 until arr.length()).map { i ->
                val obj = arr.getJSONObject(i)
                val createdAtMs = obj.optLong("createdAtMs", 0L)
                PendingSave(
                    // Saves queued by older builds carry no id; derive a stable one.
                    id = obj.optString("id").ifBlank {
                        "legacy:$createdAtMs:" +
                            "${(obj.optString("username") + "\u0000" + obj.optString("password")).hashCode()}"
                    },
                    title = obj.optString("title"),
                    username = obj.optString("username"),
                    password = obj.optString("password"),
                    domain = obj.optString("domain").takeIf { it.isNotBlank() },
                    packageName = obj.optString("packageName").takeIf { it.isNotBlank() },
                    createdAtMs = createdAtMs,
                    domainVerified = obj.optBoolean("domainVerified", true),
                )
            }
        } catch (_: Exception) {
            emptyList()
        }
    }

    private val MULTI_LABEL_PUBLIC_SUFFIXES = setOf(
        "co.uk", "org.uk", "ac.uk", "gov.uk", "me.uk", "net.uk",
        "com.au", "net.au", "org.au", "edu.au", "gov.au",
        "co.jp", "ne.jp", "or.jp", "go.jp", "ac.jp",
        "com.br", "org.br", "net.br", "gov.br",
        "co.nz", "net.nz", "org.nz",
        "co.za", "org.za", "co.in", "org.in", "net.in",
        "com.mx", "com.sg", "com.hk", "com.tw", "com.cn", "co.kr",
        "github.io", "gitlab.io", "pages.dev", "vercel.app", "netlify.app",
        "web.app", "firebaseapp.com", "herokuapp.com", "appspot.com",
        "cloudfront.net", "azurewebsites.net", "amazonaws.com",
    )

    private fun stripLeadingWww(host: String): String =
        if (host.startsWith("www.")) host.substring(4) else host

    fun isPublicSuffix(host: String): Boolean {
        val norm = host.trim().lowercase().trimEnd('.')
        if (norm.isEmpty() || !norm.contains('.')) return true
        return norm in MULTI_LABEL_PUBLIC_SUFFIXES
    }

    /**
     * The website origin a browser vouches for, via Credential Manager's `CallingAppInfo`
     * checked against [TrustedBrowsers]' allowlist (package + signing certificate).
     */
    fun resolvePrivilegedOrigin(context: Context, callingAppInfo: CallingAppInfo?): String? {
        if (callingAppInfo == null || !callingAppInfo.isOriginPopulated()) return null
        return try {
            callingAppInfo.getOrigin(TrustedBrowsers.allowlistJson(context))
                ?.takeIf { it.isNotBlank() }
        } catch (_: Exception) {
            null
        }
    }
}
