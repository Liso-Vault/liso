package com.liso.app.autofill

import android.os.Build
import android.os.CancellationSignal
import android.service.autofill.AutofillService
import android.service.autofill.Dataset
import android.service.autofill.FillCallback
import android.service.autofill.FillRequest
import android.service.autofill.FillResponse
import android.service.autofill.SaveCallback
import android.service.autofill.SaveInfo
import android.service.autofill.SaveRequest
import android.view.autofill.AutofillValue
import android.widget.RemoteViews
import androidx.annotation.RequiresApi
import com.liso.app.R

/**
 * Native Android [AutofillService] for Liso. Serves domain-matched credentials from the
 * KeyStore-encrypted [AutofillStore] and captures new logins via [onSaveRequest].
 */
@RequiresApi(Build.VERSION_CODES.O)
class LisoAutofillService : AutofillService() {

    companion object {
        // Only true while Liso's in-app Test AutoFill sandbox screen is active in the foreground,
        // so Liso's unlock/vault screens are never exposed to autofill fill or save prompts.
        @Volatile
        var sandboxActive: Boolean = false
    }

    override fun onFillRequest(
        request: FillRequest,
        cancellationSignal: CancellationSignal,
        callback: FillCallback,
    ) {
        val latest = request.fillContexts.lastOrNull()?.structure
        if (latest == null) {
            callback.onSuccess(null)
            return
        }
        val parsed = AssistStructureParser.parse(latest)
        val isOwnSandbox = parsed.packageName == packageName && sandboxActive
        if (!parsed.hasFields || (parsed.packageName == packageName && !isOwnSandbox)) {
            callback.onSuccess(null)
            return
        }

        val matches = AutofillStore.matchCredentials(
            context = this,
            webDomain = parsed.webDomain,
            packageName = parsed.packageName,
        ).ifEmpty {
            if (isOwnSandbox) AutofillStore.loadCredentials(this).take(6) else emptyList()
        }
        val responseBuilder = FillResponse.Builder()
        var addedDatasets = 0

        for (cred in matches) {
            val presentation = RemoteViews(packageName, R.layout.autofill_item).apply {
                setTextViewText(R.id.autofill_title, cred.title.ifBlank { cred.username })
                setTextViewText(R.id.autofill_subtitle, cred.username)
            }
            @Suppress("DEPRECATION")
            val datasetBuilder = Dataset.Builder(presentation)
            var hasValue = false
            if (parsed.usernameId != null && cred.username.isNotEmpty()) {
                @Suppress("DEPRECATION")
                datasetBuilder.setValue(parsed.usernameId, AutofillValue.forText(cred.username))
                hasValue = true
            }
            if (parsed.passwordId != null && cred.password.isNotEmpty()) {
                @Suppress("DEPRECATION")
                datasetBuilder.setValue(parsed.passwordId, AutofillValue.forText(cred.password))
                hasValue = true
            }
            if (hasValue) {
                responseBuilder.addDataset(datasetBuilder.build())
                addedDatasets++
            }
        }

        val saveIds = listOfNotNull(parsed.usernameId, parsed.passwordId).toTypedArray()
        if (saveIds.isNotEmpty()) {
            val saveType = when {
                parsed.usernameId != null && parsed.passwordId != null ->
                    SaveInfo.SAVE_DATA_TYPE_USERNAME or SaveInfo.SAVE_DATA_TYPE_PASSWORD
                parsed.passwordId != null -> SaveInfo.SAVE_DATA_TYPE_PASSWORD
                else -> SaveInfo.SAVE_DATA_TYPE_USERNAME
            }
            responseBuilder.setSaveInfo(SaveInfo.Builder(saveType, saveIds).build())
        }

        if (addedDatasets == 0 && saveIds.isEmpty()) {
            callback.onSuccess(null)
        } else {
            callback.onSuccess(responseBuilder.build())
        }
    }

    override fun onSaveRequest(request: SaveRequest, callback: SaveCallback) {
        val latest = request.fillContexts.lastOrNull()?.structure
        if (latest == null) {
            callback.onSuccess()
            return
        }
        val parsed = AssistStructureParser.parse(latest)
        if (parsed.packageName == packageName && !sandboxActive) {
            callback.onSuccess()
            return
        }
        val user = parsed.usernameValue.orEmpty().trim()
        val pass = parsed.passwordValue.orEmpty()
        if (user.isNotEmpty() || pass.isNotEmpty()) {
            AutofillStore.addPendingSave(
                context = this,
                save = PendingSave(
                    title = parsed.webDomain ?: parsed.packageName ?: user,
                    username = user,
                    password = pass,
                    domain = parsed.webDomain,
                    packageName = parsed.packageName,
                    createdAtMs = System.currentTimeMillis(),
                ),
            )
        }
        callback.onSuccess()
    }
}
