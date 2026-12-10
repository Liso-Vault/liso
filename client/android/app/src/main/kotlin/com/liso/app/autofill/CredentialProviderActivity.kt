package com.liso.app.autofill

import android.app.Activity
import android.content.Intent
import android.hardware.biometrics.BiometricManager
import android.hardware.biometrics.BiometricPrompt
import android.os.Build
import android.os.Bundle
import android.os.CancellationSignal
import android.util.Base64
import android.view.WindowManager
import androidx.annotation.RequiresApi
import androidx.credentials.CreatePasswordRequest
import androidx.credentials.CreatePasswordResponse
import androidx.credentials.CreatePublicKeyCredentialRequest
import androidx.credentials.CreatePublicKeyCredentialResponse
import androidx.credentials.GetCredentialResponse
import androidx.credentials.GetPublicKeyCredentialOption
import androidx.credentials.PasswordCredential
import androidx.credentials.PublicKeyCredential
import androidx.credentials.exceptions.CreateCredentialCancellationException
import androidx.credentials.exceptions.CreateCredentialException
import androidx.credentials.exceptions.CreateCredentialUnknownException
import androidx.credentials.exceptions.GetCredentialCancellationException
import androidx.credentials.exceptions.GetCredentialException
import androidx.credentials.exceptions.GetCredentialUnknownException
import androidx.credentials.exceptions.NoCredentialException
import androidx.credentials.exceptions.domerrors.InvalidStateError
import androidx.credentials.exceptions.publickeycredential.CreatePublicKeyCredentialDomException
import androidx.credentials.provider.CallingAppInfo
import androidx.credentials.provider.PendingIntentHandler
import org.json.JSONArray
import org.json.JSONObject
import java.io.ByteArrayOutputStream
import java.math.BigInteger
import java.net.URI
import java.nio.ByteBuffer
import java.security.KeyFactory
import java.security.KeyPairGenerator
import java.security.MessageDigest
import java.security.SecureRandom
import java.security.Signature
import java.security.interfaces.ECPublicKey
import java.security.spec.ECGenParameterSpec
import java.security.spec.PKCS8EncodedKeySpec
import java.util.UUID

/**
 * Transparent Android 14+ Credential Manager trampoline Activity.
 *
 * Authenticates the user with [BiometricPrompt] (or device credential fallback) before
 * returning a password credential, signing a WebAuthn passkey assertion, creating a new
 * ES256 passkey, or queueing a newly saved password in the KeyStore-encrypted [AutofillStore].
 */
@RequiresApi(Build.VERSION_CODES.UPSIDE_DOWN_CAKE)
class CredentialProviderActivity : Activity() {

    companion object {
        const val EXTRA_ACTION = "liso_cred_action"
        const val EXTRA_CREDENTIAL_ID = "liso_credential_id"
        const val EXTRA_PASSKEY_ID = "liso_passkey_id"
        const val ACTION_GET_PASSWORD = "get_password"
        const val ACTION_GET_PASSKEY = "get_passkey"
        const val ACTION_CREATE_PASSWORD = "create_password"
        const val ACTION_CREATE_PASSKEY = "create_passkey"

        // Matches `LISO_AAGUID` in apps/extension/src/lib/webauthn.ts ("liso-passkey-v2\0").
        private val LISO_AAGUID = byteArrayOf(
            0x6c, 0x69, 0x73, 0x6f, 0x2d, 0x70, 0x61, 0x73,
            0x73, 0x6b, 0x65, 0x79, 0x2d, 0x76, 0x32, 0x00,
        )

        private val IPV4_REGEX = Regex("^\\d{1,3}(\\.\\d{1,3}){3}$")

        private const val NO_SCREEN_LOCK =
            "Set a screen lock (PIN, pattern, password or fingerprint) to use Liso passwords and passkeys"
    }

    /** rp id whose Digital Asset Links listed the calling native app (see [verifyCallerThen]). */
    @Volatile
    private var verifiedAppRpId: String? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)

        val action = intent.getStringExtra(EXTRA_ACTION)
        when (action) {
            ACTION_GET_PASSWORD -> authenticateThen("Unlock Liso AutoFill") { completeGetPassword() }
            ACTION_GET_PASSKEY -> verifyCallerThen(isCreate = false) {
                authenticateThen("Sign in with Liso Passkey") { uv -> completeGetPasskey(uv) }
            }
            ACTION_CREATE_PASSWORD -> authenticateThen("Save login to Liso", isCreate = true) {
                completeCreatePassword()
            }
            ACTION_CREATE_PASSKEY -> verifyCallerThen(isCreate = true) {
                authenticateThen("Create Liso Passkey", isCreate = true) { uv ->
                    completeCreatePasskey(uv)
                }
            }
            else -> finishCanceled()
        }
    }

    /**
     * For a native app (no browser origin), confirms off the main thread that the rp id's
     * Digital Asset Links list the app before any passkey is created or used. Browsers go
     * straight through; their origin is checked against the rp id later.
     */
    private fun verifyCallerThen(isCreate: Boolean, next: () -> Unit) {
        val callingAppInfo: CallingAppInfo?
        val rpId: String?
        if (isCreate) {
            val req = PendingIntentHandler.retrieveProviderCreateCredentialRequest(intent)
            callingAppInfo = req?.callingAppInfo
            val json = (req?.callingRequest as? CreatePublicKeyCredentialRequest)?.requestJson
            rpId = json?.let {
                try { JSONObject(it).optJSONObject("rp")?.optString("id") } catch (_: Exception) { null }
            }
        } else {
            val req = PendingIntentHandler.retrieveProviderGetCredentialRequest(intent)
            callingAppInfo = req?.callingAppInfo
            val json = req?.credentialOptions?.filterIsInstance<GetPublicKeyCredentialOption>()
                ?.firstOrNull()?.requestJson
            rpId = json?.let {
                try { JSONObject(it).optString("rpId") } catch (_: Exception) { null }
            }
        }
        if (callingAppInfo == null) {
            next() // the complete* step reports the missing request
            return
        }
        if (callingAppInfo.isOriginPopulated()) {
            next()
            return
        }
        val normRpId = rpId?.trim()?.lowercase()?.trimEnd('.').orEmpty()
        val pkg = callingAppInfo.packageName
        val fingerprints = AssetLinksVerifier.certFingerprints(callingAppInfo.signingInfo)
        Thread {
            val ok = normRpId.isNotEmpty() &&
                !isIpLiteral(normRpId) &&
                !AutofillStore.isPublicSuffix(normRpId) &&
                AssetLinksVerifier.isAppAssociated(normRpId, pkg, fingerprints)
            runOnUiThread {
                if (isFinishing || isDestroyed) return@runOnUiThread
                if (ok) {
                    verifiedAppRpId = normRpId
                    next()
                } else {
                    val msg = "This app is not linked to ${normRpId.ifEmpty { "this site" }} " +
                        "(Digital Asset Links), so Liso will not use its passkeys here"
                    if (isCreate) {
                        finishCreateError(CreateCredentialUnknownException(msg))
                    } else {
                        finishGetError(GetCredentialUnknownException(msg))
                    }
                }
            }
        }.start()
    }

    private fun authenticateThen(
        title: String,
        isCreate: Boolean = false,
        onSuccess: (userVerified: Boolean) -> Unit,
    ) {
        val authenticators =
            BiometricManager.Authenticators.BIOMETRIC_STRONG or
                BiometricManager.Authenticators.DEVICE_CREDENTIAL
        val bm = getSystemService(BiometricManager::class.java)
        if (bm == null || bm.canAuthenticate(authenticators) != BiometricManager.BIOMETRIC_SUCCESS) {
            // No screen lock: anyone holding the phone could fill passwords or use passkeys, so
            // refuse instead of skipping verification.
            if (isCreate) {
                finishCreateError(CreateCredentialUnknownException(NO_SCREEN_LOCK))
            } else {
                finishGetError(GetCredentialUnknownException(NO_SCREEN_LOCK))
            }
            return
        }
        val prompt = BiometricPrompt.Builder(this)
            .setTitle(title)
            .setAllowedAuthenticators(authenticators)
            .build()
        prompt.authenticate(
            CancellationSignal(),
            mainExecutor,
            object : BiometricPrompt.AuthenticationCallback() {
                override fun onAuthenticationSucceeded(result: BiometricPrompt.AuthenticationResult?) {
                    onSuccess(true)
                }

                override fun onAuthenticationError(errorCode: Int, errString: CharSequence?) {
                    val msg = errString?.toString() ?: "Cancelled"
                    if (isCreate) {
                        finishCreateError(CreateCredentialCancellationException(msg))
                    } else {
                        finishGetError(GetCredentialCancellationException(msg))
                    }
                }
            },
        )
    }

    private fun completeGetPassword() {
        val credId = intent.getStringExtra(EXTRA_CREDENTIAL_ID)
        val cred = AutofillStore.loadCredentials(this).firstOrNull { it.id == credId }
        if (cred == null) {
            finishGetError(NoCredentialException("Credential not found"))
            return
        }
        val response = GetCredentialResponse(PasswordCredential(cred.username, cred.password))
        val out = Intent()
        PendingIntentHandler.setGetCredentialResponse(out, response)
        setResult(RESULT_OK, out)
        finish()
    }

    private fun completeGetPasskey(userVerified: Boolean) {
        val passkeyId = intent.getStringExtra(EXTRA_PASSKEY_ID)
        val pk = AutofillStore.loadPasskeys(this).firstOrNull { it.id == passkeyId }
        if (pk == null || pk.credentialId.isBlank()) {
            finishGetError(NoCredentialException("Passkey not found"))
            return
        }
        val providerReq = PendingIntentHandler.retrieveProviderGetCredentialRequest(intent)
        val option = providerReq?.credentialOptions
            ?.filterIsInstance<GetPublicKeyCredentialOption>()
            ?.firstOrNull()
        val reqJsonStr = option?.requestJson
        if (providerReq == null || option == null || reqJsonStr.isNullOrBlank()) {
            finishGetError(GetCredentialUnknownException("Missing WebAuthn request JSON"))
            return
        }
        if (providerReq.callingAppInfo.packageName == packageName) {
            finishGetError(NoCredentialException("Cannot unlock Liso with a passkey stored inside Liso"))
            return
        }

        try {
            val reqJson = JSONObject(reqJsonStr)
            val storedRpId = pk.rpId.trim().lowercase().trimEnd('.')
            val reqRpId = reqJson.optString("rpId").trim().lowercase().trimEnd('.')
            if (reqRpId.isEmpty() || reqRpId != storedRpId) {
                finishGetError(NoCredentialException("RP ID mismatch"))
                return
            }

            val verifiedOrigin = resolveAndVerifyOrigin(providerReq.callingAppInfo, storedRpId)
            if (verifiedOrigin == null) {
                finishGetError(GetCredentialUnknownException("Origin verification failed"))
                return
            }

            val challenge = reqJson.getString("challenge")
            val providedHash = option.clientDataHash
            val clientDataJsonBytes = buildClientDataJson(
                type = "webauthn.get",
                challenge = challenge,
                origin = verifiedOrigin,
            ).toByteArray(Charsets.UTF_8)
            val clientDataHash = providedHash ?: sha256(clientDataJsonBytes)

            val rpHash = sha256(storedRpId.toByteArray(Charsets.UTF_8))
            val flags: Byte = if (userVerified) 0x1D.toByte() else 0x19.toByte() // UP|(UV?)|BE|BS
            val authData = ByteBuffer.allocate(32 + 1 + 4).apply {
                put(rpHash)
                put(flags)
                putInt(0) // signCount = 0 for synced passkeys (BE=1, BS=1)
            }.array()

            val privBytes = decodeBase64Url(pk.privateKey)
            val keySpec = PKCS8EncodedKeySpec(privBytes)
            val privateKey = KeyFactory.getInstance("EC").generatePrivate(keySpec)
            val signer = Signature.getInstance("SHA256withECDSA")
            signer.initSign(privateKey)
            signer.update(authData)
            signer.update(clientDataHash)
            val signatureBytes = signer.sign()

            val responseJson = JSONObject().apply {
                put("id", pk.credentialId)
                put("rawId", pk.credentialId)
                put("type", "public-key")
                put("authenticatorAttachment", "platform")
                put(
                    "response",
                    JSONObject().apply {
                        put("clientDataJSON", encodeBase64Url(clientDataJsonBytes))
                        put("authenticatorData", encodeBase64Url(authData))
                        put("signature", encodeBase64Url(signatureBytes))
                        if (pk.userHandle.isNotEmpty()) {
                            put("userHandle", pk.userHandle)
                        }
                    },
                )
            }

            val response = GetCredentialResponse(PublicKeyCredential(responseJson.toString()))
            val out = Intent()
            PendingIntentHandler.setGetCredentialResponse(out, response)
            setResult(RESULT_OK, out)
            finish()
        } catch (_: Exception) {
            finishGetError(GetCredentialUnknownException("Could not sign passkey assertion"))
        }
    }

    private fun completeCreatePassword() {
        val providerReq = PendingIntentHandler.retrieveProviderCreateCredentialRequest(intent)
        val createReq = providerReq?.callingRequest as? CreatePasswordRequest
        if (providerReq == null || createReq == null) {
            finishCreateError(CreateCredentialUnknownException("Missing create password request"))
            return
        }
        val username = createReq.id.trim()
        val password = createReq.password
        if (username.isEmpty() && password.isEmpty()) {
            finishCreateError(CreateCredentialUnknownException("Empty credential"))
            return
        }
        val pkg = providerReq.callingAppInfo.packageName
        val origin = AutofillStore.resolvePrivilegedOrigin(this, providerReq.callingAppInfo)
        val domain = origin?.let {
            try {
                URI(it).host?.trim()?.lowercase()?.trimEnd('.')
                    ?.let { h -> if (h.startsWith("www.")) h.substring(4) else h }
            } catch (_: Exception) {
                null
            }
        }
        AutofillStore.addPendingSave(
            context = this,
            save = PendingSave(
                title = domain ?: pkg,
                username = username,
                password = password,
                domain = domain,
                packageName = pkg,
                createdAtMs = System.currentTimeMillis(),
            ),
        )
        val out = Intent()
        PendingIntentHandler.setCreateCredentialResponse(out, CreatePasswordResponse())
        setResult(RESULT_OK, out)
        finish()
    }

    private fun completeCreatePasskey(userVerified: Boolean) {
        val providerReq = PendingIntentHandler.retrieveProviderCreateCredentialRequest(intent)
        val createReq = providerReq?.callingRequest as? CreatePublicKeyCredentialRequest
        val reqJsonStr = createReq?.requestJson
        if (providerReq == null || createReq == null || reqJsonStr.isNullOrBlank()) {
            finishCreateError(CreateCredentialUnknownException("Missing WebAuthn request JSON"))
            return
        }
        if (providerReq.callingAppInfo.packageName == packageName) {
            finishCreateError(CreateCredentialUnknownException("Cannot store Liso unlock passkey inside Liso"))
            return
        }

        try {
            val reqJson = JSONObject(reqJsonStr)
            val rpObj = reqJson.optJSONObject("rp")
            val userObj = reqJson.optJSONObject("user")
            val challenge = reqJson.optString("challenge")
            if (rpObj == null || userObj == null || challenge.isBlank()) {
                finishCreateError(CreateCredentialUnknownException("Invalid WebAuthn create options"))
                return
            }

            if (!supportsEs256(reqJson.optJSONArray("pubKeyCredParams"))) {
                finishCreateError(CreateCredentialUnknownException("ES256 (-7) not supported by RP"))
                return
            }

            val originHost = AutofillStore.resolvePrivilegedOrigin(this, providerReq.callingAppInfo)?.let {
                try {
                    URI(it).host?.trim()?.lowercase()?.trimEnd('.')
                } catch (_: Exception) {
                    null
                }
            }
            val rpId = rpObj.optString("id").trim().lowercase().trimEnd('.')
                .ifBlank { originHost.orEmpty() }
            val verifiedOrigin = resolveAndVerifyOrigin(providerReq.callingAppInfo, rpId)
            if (verifiedOrigin == null) {
                finishCreateError(CreateCredentialUnknownException("Origin verification failed"))
                return
            }

            // WebAuthn excludeCredentials: the site already has one of these passkeys for this
            // account; creating another would leave a duplicate. InvalidStateError tells it so.
            val excluded = reqJson.optJSONArray("excludeCredentials")?.let { arr ->
                (0 until arr.length()).mapNotNull { i ->
                    arr.optJSONObject(i)?.optString("id")?.let { normalizeB64Url(it) }?.takeIf { it.isNotEmpty() }
                }.toSet()
            }.orEmpty()
            if (excluded.isNotEmpty() &&
                AutofillStore.loadPasskeys(this).any { pk ->
                    pk.rpId.trim().lowercase().trimEnd('.') == rpId &&
                        normalizeB64Url(pk.credentialId) in excluded
                }
            ) {
                finishCreateError(
                    CreatePublicKeyCredentialDomException(
                        InvalidStateError(),
                        "Liso already has a passkey for this account",
                    ),
                )
                return
            }

            val rpName = rpObj.optString("name").takeIf { it.isNotBlank() }
            val userHandle = userObj.optString("id")
            val userName = userObj.optString("name")
            val userDisplayName = userObj.optString("displayName").takeIf { it.isNotBlank() }

            val kpg = KeyPairGenerator.getInstance("EC")
            kpg.initialize(ECGenParameterSpec("secp256r1"))
            val keyPair = kpg.generateKeyPair()
            val ecPub = keyPair.public as ECPublicKey
            val xBytes = toFixedLengthUnsigned(ecPub.w.affineX, 32)
            val yBytes = toFixedLengthUnsigned(ecPub.w.affineY, 32)
            val privPkcs8 = keyPair.private.encoded
            val pubSpki = keyPair.public.encoded

            val credIdBytes = ByteArray(32)
            SecureRandom().nextBytes(credIdBytes)

            val cosePubKey = buildCoseEc2P256PublicKey(xBytes, yBytes)
            val rpHash = sha256(rpId.toByteArray(Charsets.UTF_8))
            val flags: Byte = if (userVerified) 0x5D.toByte() else 0x59.toByte() // UP|(UV?)|BE|BS|AT
            val authData = ByteBuffer.allocate(
                32 + 1 + 4 + LISO_AAGUID.size + 2 + credIdBytes.size + cosePubKey.size,
            ).apply {
                put(rpHash)
                put(flags)
                putInt(0) // signCount = 0 for synced passkeys (BE=1, BS=1)
                put(LISO_AAGUID)
                putShort(credIdBytes.size.toShort())
                put(credIdBytes)
                put(cosePubKey)
            }.array()

            val attestationObject = buildNoneAttestationObject(authData)
            val clientDataJsonBytes = buildClientDataJson(
                type = "webauthn.create",
                challenge = challenge,
                origin = verifiedOrigin,
            ).toByteArray(Charsets.UTF_8)

            val credIdB64 = encodeBase64Url(credIdBytes)
            val privKeyB64 = encodeBase64Url(privPkcs8)
            val recordId = "pending:${UUID.randomUUID()}"
            val title = rpName ?: rpId
            val pkg = providerReq.callingAppInfo.packageName

            AutofillStore.addPasskey(
                context = this,
                passkey = StoredPasskey(
                    id = recordId,
                    title = title,
                    rpId = rpId,
                    userName = userName,
                    userHandle = userHandle,
                    credentialId = credIdB64,
                    privateKey = privKeyB64,
                    signCount = 0,
                ),
            )
            AutofillStore.addPendingPasskeySave(
                context = this,
                save = PendingPasskeySave(
                    id = recordId,
                    title = title,
                    rpId = rpId,
                    rpName = rpName,
                    userName = userName,
                    userDisplayName = userDisplayName,
                    userHandle = userHandle,
                    credentialId = credIdB64,
                    privateKey = privKeyB64,
                    algorithm = -7,
                    signCount = 0,
                    packageName = pkg,
                    createdAtMs = System.currentTimeMillis(),
                ),
            )

            val responseJson = JSONObject().apply {
                put("id", credIdB64)
                put("rawId", credIdB64)
                put("type", "public-key")
                put("authenticatorAttachment", "platform")
                put(
                    "response",
                    JSONObject().apply {
                        put("clientDataJSON", encodeBase64Url(clientDataJsonBytes))
                        put("attestationObject", encodeBase64Url(attestationObject))
                        put("authenticatorData", encodeBase64Url(authData))
                        put("publicKey", encodeBase64Url(pubSpki))
                        put("publicKeyAlgorithm", -7)
                        // Liso is not a hybrid (cross-device) authenticator.
                        put("transports", JSONArray().put("internal"))
                    },
                )
            }

            val out = Intent()
            PendingIntentHandler.setCreateCredentialResponse(
                out,
                CreatePublicKeyCredentialResponse(responseJson.toString()),
            )
            setResult(RESULT_OK, out)
            finish()
        } catch (_: Exception) {
            finishCreateError(CreateCredentialUnknownException("Could not create passkey"))
        }
    }

    /**
     * Validates `rpId` and resolves the verified WebAuthn origin:
     * - For privileged browsers (`callingAppInfo.origin != null`): validates that the origin host
     *   equals `rpId` or is a valid subdomain of `rpId` (rejecting IP literals and public suffixes).
     * - For native Android apps (`callingAppInfo.origin == null`): computes the FIDO Android
     *   origin `android:apk-key-hash:<base64url(SHA-256(signingCert))>` from `signingInfo` and
     *   never synthesizes `https://<rpId>`.
     */
    private fun resolveAndVerifyOrigin(callingAppInfo: CallingAppInfo, rpId: String): String? {
        val normRpId = rpId.trim().lowercase().trimEnd('.')
        if (normRpId.isEmpty() || isIpLiteral(normRpId) || AutofillStore.isPublicSuffix(normRpId)) {
            return null
        }
        if (callingAppInfo.isOriginPopulated()) {
            val browserOrigin = AutofillStore.resolvePrivilegedOrigin(this, callingAppInfo) ?: return null
            val host = try {
                URI(browserOrigin).host?.trim()?.lowercase()?.trimEnd('.')
            } catch (_: Exception) {
                null
            }
            if (host.isNullOrEmpty() || isIpLiteral(host)) return null
            if (host != normRpId && !host.endsWith(".$normRpId")) return null
            return browserOrigin
        }
        // Native app: only after verifyCallerThen found it in this rp id's Digital Asset Links.
        if (verifiedAppRpId != normRpId) return null
        val signingInfo = callingAppInfo.signingInfo
        val certBytes = if (signingInfo.hasMultipleSigners()) {
            signingInfo.apkContentsSigners?.firstOrNull()?.toByteArray()
        } else {
            signingInfo.signingCertificateHistory?.firstOrNull()?.toByteArray()
        } ?: return null
        return "android:apk-key-hash:${encodeBase64Url(sha256(certBytes))}"
    }

    private fun normalizeB64Url(raw: String): String =
        raw.trim().replace('+', '-').replace('/', '_').trimEnd('=')

    private fun isIpLiteral(host: String): Boolean {
        if (host.contains(':')) return true // IPv6 literal
        return IPV4_REGEX.matches(host)
    }

    private fun supportsEs256(params: JSONArray?): Boolean {
        if (params == null || params.length() == 0) return true
        for (i in 0 until params.length()) {
            val item = params.optJSONObject(i) ?: continue
            if (item.optString("type") == "public-key" && item.optInt("alg", 0) == -7) {
                return true
            }
        }
        return false
    }

    /**
     * Serializes WebAuthn `clientDataJSON` without escaping forward slashes (`/` -> `\/`),
     * which `org.json.JSONObject.toString()` otherwise introduces.
     */
    private fun buildClientDataJson(type: String, challenge: String, origin: String): String {
        val sb = StringBuilder(128)
        sb.append("{\"type\":\"").append(escapeJsonString(type))
        sb.append("\",\"challenge\":\"").append(escapeJsonString(challenge))
        sb.append("\",\"origin\":\"").append(escapeJsonString(origin))
        sb.append("\",\"crossOrigin\":false}")
        return sb.toString()
    }

    private fun escapeJsonString(value: String): String {
        val sb = StringBuilder(value.length + 8)
        for (ch in value) {
            when (ch) {
                '"' -> sb.append("\\\"")
                '\\' -> sb.append("\\\\")
                '\b' -> sb.append("\\b")
                '\u000C' -> sb.append("\\f")
                '\n' -> sb.append("\\n")
                '\r' -> sb.append("\\r")
                '\t' -> sb.append("\\t")
                else -> if (ch.code < 0x20) {
                    sb.append(String.format("\\u%04x", ch.code))
                } else {
                    sb.append(ch)
                }
            }
        }
        return sb.toString()
    }

    private fun buildCoseEc2P256PublicKey(x: ByteArray, y: ByteArray): ByteArray {
        val out = ByteArrayOutputStream()
        out.write(0xA5) // CBOR map(5)
        out.write(0x01) // 1 (kty)
        out.write(0x02) // 2 (EC2)
        out.write(0x03) // 3 (alg)
        out.write(0x26) // -7 (ES256)
        out.write(0x20) // -1 (crv)
        out.write(0x01) // 1 (P-256)
        out.write(0x21) // -2 (x)
        writeCborBytes(out, x)
        out.write(0x22) // -3 (y)
        writeCborBytes(out, y)
        return out.toByteArray()
    }

    private fun buildNoneAttestationObject(authData: ByteArray): ByteArray {
        val out = ByteArrayOutputStream()
        out.write(0xA3) // CBOR map(3)
        writeCborText(out, "fmt")
        writeCborText(out, "none")
        writeCborText(out, "attStmt")
        out.write(0xA0) // empty map {}
        writeCborText(out, "authData")
        writeCborBytes(out, authData)
        return out.toByteArray()
    }

    private fun writeCborText(out: ByteArrayOutputStream, text: String) {
        val bytes = text.toByteArray(Charsets.UTF_8)
        writeCborHeader(out, 3, bytes.size)
        out.write(bytes)
    }

    private fun writeCborBytes(out: ByteArrayOutputStream, bytes: ByteArray) {
        writeCborHeader(out, 2, bytes.size)
        out.write(bytes)
    }

    private fun writeCborHeader(out: ByteArrayOutputStream, majorType: Int, length: Int) {
        val prefix = majorType shl 5
        when {
            length < 24 -> out.write(prefix or length)
            length < 256 -> {
                out.write(prefix or 24)
                out.write(length)
            }
            else -> {
                out.write(prefix or 25)
                out.write((length ushr 8) and 0xFF)
                out.write(length and 0xFF)
            }
        }
    }

    private fun toFixedLengthUnsigned(value: BigInteger, length: Int): ByteArray {
        val raw = value.toByteArray()
        return when {
            raw.size == length -> raw
            raw.size > length -> raw.copyOfRange(raw.size - length, raw.size)
            else -> ByteArray(length).also { dst ->
                System.arraycopy(raw, 0, dst, length - raw.size, raw.size)
            }
        }
    }

    private fun finishGetError(exception: GetCredentialException) {
        val out = Intent()
        PendingIntentHandler.setGetCredentialException(out, exception)
        setResult(RESULT_OK, out)
        finish()
    }

    private fun finishCreateError(exception: CreateCredentialException) {
        val out = Intent()
        PendingIntentHandler.setCreateCredentialException(out, exception)
        setResult(RESULT_OK, out)
        finish()
    }

    private fun finishCanceled() {
        setResult(RESULT_CANCELED)
        finish()
    }

    private fun sha256(bytes: ByteArray): ByteArray =
        MessageDigest.getInstance("SHA-256").digest(bytes)

    private fun decodeBase64Url(raw: String): ByteArray =
        Base64.decode(raw, Base64.URL_SAFE or Base64.NO_PADDING or Base64.NO_WRAP)

    private fun encodeBase64Url(bytes: ByteArray): String =
        Base64.encodeToString(bytes, Base64.URL_SAFE or Base64.NO_PADDING or Base64.NO_WRAP)
}
