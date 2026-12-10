package com.liso.app.autofill

import android.app.PendingIntent
import android.content.Intent
import android.graphics.drawable.Icon
import android.os.Build
import android.os.CancellationSignal
import android.os.OutcomeReceiver
import androidx.annotation.RequiresApi
import androidx.credentials.exceptions.ClearCredentialException
import androidx.credentials.exceptions.CreateCredentialException
import androidx.credentials.exceptions.GetCredentialException
import androidx.credentials.provider.BeginCreateCredentialRequest
import androidx.credentials.provider.BeginCreateCredentialResponse
import androidx.credentials.provider.BeginCreatePasswordCredentialRequest
import androidx.credentials.provider.BeginCreatePublicKeyCredentialRequest
import androidx.credentials.provider.BeginGetCredentialRequest
import androidx.credentials.provider.BeginGetCredentialResponse
import androidx.credentials.provider.BeginGetPasswordOption
import androidx.credentials.provider.BeginGetPublicKeyCredentialOption
import androidx.credentials.provider.CreateEntry
import androidx.credentials.provider.CredentialProviderService
import androidx.credentials.provider.PasswordCredentialEntry
import androidx.credentials.provider.ProviderClearCredentialStateRequest
import androidx.credentials.provider.PublicKeyCredentialEntry
import com.liso.app.R
import org.json.JSONObject
import java.net.URI
import java.util.concurrent.atomic.AtomicInteger

/**
 * Native Android 14+ (API 34+) Jetpack Credential Manager provider serving Liso passwords
 * and WebAuthn passkeys from the KeyStore-encrypted [AutofillStore].
 */
@RequiresApi(Build.VERSION_CODES.UPSIDE_DOWN_CAKE)
class LisoCredentialProviderService : CredentialProviderService() {

    companion object {
        private val nextRequestCode = AtomicInteger(1000)
    }

    override fun onBeginGetCredentialRequest(
        request: BeginGetCredentialRequest,
        cancellationSignal: CancellationSignal,
        callback: OutcomeReceiver<BeginGetCredentialResponse, GetCredentialException>,
    ) {
        val responseBuilder = BeginGetCredentialResponse.Builder()
        val callingPkg = request.callingAppInfo?.packageName
        if (callingPkg == packageName) {
            callback.onResult(responseBuilder.build())
            return
        }
        val webDomain = extractOriginHost(AutofillStore.resolvePrivilegedOrigin(this, request.callingAppInfo))
        val icon = Icon.createWithResource(this, R.mipmap.ic_launcher)

        for (option in request.beginGetCredentialOptions) {
            when (option) {
                is BeginGetPublicKeyCredentialOption -> {
                    val (rpId, allowIds) = parsePasskeyQuery(option.requestJson)
                    if (isLisoSelfRpId(rpId)) continue
                    val passkeys = AutofillStore.matchPasskeys(this, rpId, allowIds)
                    for (pk in passkeys) {
                        val pi = PendingIntent.getActivity(
                            this,
                            nextRequestCode.getAndIncrement(),
                            Intent(this, CredentialProviderActivity::class.java).apply {
                                putExtra(
                                    CredentialProviderActivity.EXTRA_ACTION,
                                    CredentialProviderActivity.ACTION_GET_PASSKEY,
                                )
                                putExtra(CredentialProviderActivity.EXTRA_PASSKEY_ID, pk.id)
                            },
                            PendingIntent.FLAG_MUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
                        )
                        val entry = PublicKeyCredentialEntry.Builder(
                            context = this,
                            username = pk.userName.ifBlank { pk.title },
                            pendingIntent = pi,
                            beginGetPublicKeyCredentialOption = option,
                        )
                            .setDisplayName(pk.rpId)
                            .setIcon(icon)
                            .build()
                        responseBuilder.addCredentialEntry(entry)
                    }
                }
                is BeginGetPasswordOption -> {
                    val creds = AutofillStore.matchCredentials(this, webDomain, callingPkg)
                    val allowedUsers = option.allowedUserIds
                    for (cred in creds) {
                        if (allowedUsers.isNotEmpty() && cred.username !in allowedUsers) continue
                        val pi = PendingIntent.getActivity(
                            this,
                            nextRequestCode.getAndIncrement(),
                            Intent(this, CredentialProviderActivity::class.java).apply {
                                putExtra(
                                    CredentialProviderActivity.EXTRA_ACTION,
                                    CredentialProviderActivity.ACTION_GET_PASSWORD,
                                )
                                putExtra(CredentialProviderActivity.EXTRA_CREDENTIAL_ID, cred.id)
                            },
                            PendingIntent.FLAG_MUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
                        )
                        val entry = PasswordCredentialEntry.Builder(
                            context = this,
                            username = cred.username.ifBlank { cred.title },
                            pendingIntent = pi,
                            beginGetPasswordOption = option,
                        )
                            .setDisplayName(cred.title)
                            .setIcon(icon)
                            .build()
                        responseBuilder.addCredentialEntry(entry)
                    }
                }
            }
        }

        callback.onResult(responseBuilder.build())
    }

    override fun onBeginCreateCredentialRequest(
        request: BeginCreateCredentialRequest,
        cancellationSignal: CancellationSignal,
        callback: OutcomeReceiver<BeginCreateCredentialResponse, CreateCredentialException>,
    ) {
        val builder = BeginCreateCredentialResponse.Builder()
        if (request.callingAppInfo?.packageName == packageName) {
            callback.onResult(builder.build())
            return
        }
        val icon = Icon.createWithResource(this, R.mipmap.ic_launcher)

        when (request) {
            is BeginCreatePasswordCredentialRequest -> {
                val pi = PendingIntent.getActivity(
                    this,
                    nextRequestCode.getAndIncrement(),
                    Intent(this, CredentialProviderActivity::class.java).apply {
                        putExtra(
                            CredentialProviderActivity.EXTRA_ACTION,
                            CredentialProviderActivity.ACTION_CREATE_PASSWORD,
                        )
                    },
                    PendingIntent.FLAG_MUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
                )
                val entry = CreateEntry.Builder(
                    accountName = "Liso Vault",
                    pendingIntent = pi,
                )
                    .setIcon(icon)
                    .build()
                builder.addCreateEntry(entry)
            }
            is BeginCreatePublicKeyCredentialRequest -> {
                if (isLisoSelfRpId(extractCreateRpId(request.requestJson))) {
                    callback.onResult(builder.build())
                    return
                }
                val pi = PendingIntent.getActivity(
                    this,
                    nextRequestCode.getAndIncrement(),
                    Intent(this, CredentialProviderActivity::class.java).apply {
                        putExtra(
                            CredentialProviderActivity.EXTRA_ACTION,
                            CredentialProviderActivity.ACTION_CREATE_PASSKEY,
                        )
                    },
                    PendingIntent.FLAG_MUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
                )
                val entry = CreateEntry.Builder(
                    accountName = "Liso Vault",
                    pendingIntent = pi,
                )
                    .setIcon(icon)
                    .build()
                builder.addCreateEntry(entry)
            }
        }

        callback.onResult(builder.build())
    }

    override fun onClearCredentialStateRequest(
        request: ProviderClearCredentialStateRequest,
        cancellationSignal: CancellationSignal,
        callback: OutcomeReceiver<Void?, ClearCredentialException>,
    ) {
        callback.onResult(null)
    }

    private fun parsePasskeyQuery(reqJsonStr: String?): Pair<String?, Set<String>?> {
        if (reqJsonStr.isNullOrBlank()) return null to null
        return try {
            val json = JSONObject(reqJsonStr)
            val rpId = json.optString("rpId").trim().takeIf { it.isNotBlank() }
            val allowArr = json.optJSONArray("allowCredentials")
            val allowIds = if (allowArr != null && allowArr.length() > 0) {
                buildSet<String> {
                    for (i in 0 until allowArr.length()) {
                        val id = allowArr.optJSONObject(i)?.optString("id")?.trim()
                        if (!id.isNullOrBlank()) add(id)
                    }
                }
            } else {
                null
            }
            rpId to allowIds
        } catch (_: Exception) {
            null to null
        }
    }

    private fun isLisoSelfRpId(rpId: String?): Boolean {
        val norm = rpId?.trim()?.lowercase()?.trimEnd('.') ?: return false
        return norm == "lisovault.com"
    }

    private fun extractCreateRpId(reqJsonStr: String?): String? {
        if (reqJsonStr.isNullOrBlank()) return null
        return try {
            JSONObject(reqJsonStr)
                .optJSONObject("rp")
                ?.optString("id")
                ?.trim()
                ?.takeIf { it.isNotBlank() }
        } catch (_: Exception) {
            null
        }
    }

    private fun extractOriginHost(origin: String?): String? {
        if (origin.isNullOrBlank()) return null
        return try {
            URI(origin).host?.trim()?.lowercase()?.trimEnd('.')?.takeIf { it.isNotBlank() }
        } catch (_: Exception) {
            null
        }
    }
}
