package com.liso.app.autofill

import android.app.PendingIntent
import android.app.slice.Slice
import android.graphics.drawable.Icon
import android.service.autofill.InlinePresentation
import android.widget.inline.InlinePresentationSpec
import androidx.autofill.inline.UiVersions
import androidx.autofill.inline.v1.InlineSuggestionUi
import android.content.Intent
import android.content.pm.PackageManager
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
import java.util.concurrent.Callable
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import com.liso.app.MainActivity
import com.liso.app.R

/**
 * Native Android [AutofillService] for Liso. Serves domain-matched credentials from the
 * KeyStore-encrypted [AutofillStore] and captures new logins via [onSaveRequest].
 *
 * Save prompt rules (why each flag is set):
 * - [SaveInfo.FLAG_SAVE_ON_ALL_VIEWS_INVISIBLE]: most apps go from the login form to their home
 *   screen inside the same activity (fragments, Compose, Flutter, React Native) and never call
 *   `AutofillManager.commit()`. Without this flag Android only offers to save when the activity
 *   finishes, so the prompt never appears.
 * - [SaveInfo.FLAG_DELAY_SAVE] (Android 10+): a screen with a username but no password field is
 *   step one of a two-screen login. Its context is carried into the next screen's fill and save
 *   requests, where [AssistStructureParser.merge] joins the username to the password.
 * - The password is the only required id; the username is optional, so apps that show the
 *   remembered account as plain text still trigger a save.
 *
 * Website trust: the `webDomain` in an autofill request is whatever the app says it shows. Liso
 * uses it only from a trusted browser ([TrustedBrowsers]) or when the site lists the app in its
 * Digital Asset Links. Otherwise the request is treated as the native app it is (matched by
 * package name), so a malicious app can't pose as "bank.com" to be offered that login. Requests
 * run on a worker thread because the Digital Asset Links check may touch the network.
 */
@RequiresApi(Build.VERSION_CODES.O)
class LisoAutofillService : AutofillService() {

    companion object {
        // Only true while Liso's in-app Test AutoFill sandbox screen is active in the foreground,
        // so Liso's unlock/vault screens are never exposed to autofill fill or save prompts.
        @Volatile
        var sandboxActive: Boolean = false

        /** Extra on the intent that opens Liso after a save, so it imports the login. */
        const val EXTRA_PENDING_SAVE = "com.liso.app.autofill.PENDING_SAVE"

        /** Longest a fill request waits for a Digital Asset Links answer (cached afterwards). */
        private const val FILL_DAL_BUDGET_MS = 1_500L
        private const val SAVE_DAL_BUDGET_MS = 6_000L
    }

    private val worker: ExecutorService = Executors.newCachedThreadPool()

    override fun onDestroy() {
        worker.shutdown()
        super.onDestroy()
    }

    /**
     * [domain]: the website this form belongs to, if Liso can trust the claim (null means "treat
     * as the native app"). [reportedDomain]: what the app claimed, trusted or not.
     */
    private data class Target(val domain: String?, val reportedDomain: String?)

    private fun resolveTarget(parsed: ParsedForm, dalBudgetMs: Long): Target {
        val reported = parsed.webDomain?.trim()?.lowercase()?.trimEnd('.')
            ?.takeIf { it.isNotEmpty() } ?: return Target(null, null)
        val pkg = parsed.packageName ?: return Target(null, reported)
        if (pkg == packageName && sandboxActive) return Target(reported, reported)
        if (TrustedBrowsers.isTrusted(this, pkg)) return Target(reported, reported)
        // A native app showing a website (WebView login): the site must vouch for the app.
        val fps = TrustedBrowsers.signingFingerprints(this, pkg)
        if (fps.isEmpty()) return Target(null, reported)
        val verified = try {
            worker.submit(Callable { AssetLinksVerifier.isAppAssociated(reported, pkg, fps) })
                .get(dalBudgetMs, TimeUnit.MILLISECONDS)
        } catch (_: Exception) {
            false // timed out or failed: the answer is cached for the next request
        }
        return Target(if (verified) reported else null, reported)
    }

    override fun onFillRequest(
        request: FillRequest,
        cancellationSignal: CancellationSignal,
        callback: FillCallback,
    ) {
        worker.execute {
            try {
                handleFill(request, cancellationSignal, callback)
            } catch (_: Exception) {
                // The callback may already have been answered; a second answer throws.
                if (!cancellationSignal.isCanceled) runCatching { callback.onSuccess(null) }
            }
        }
    }

    private fun handleFill(
        request: FillRequest,
        cancellationSignal: CancellationSignal,
        callback: FillCallback,
    ) {
        val structures = request.fillContexts.map { it.structure }
        val latest = structures.lastOrNull()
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

        val target = resolveTarget(parsed, FILL_DAL_BUDGET_MS)
        if (cancellationSignal.isCanceled) return
        val matches = AutofillStore.matchCredentials(
            context = this,
            webDomain = target.domain,
            packageName = parsed.packageName,
        ).ifEmpty {
            if (isOwnSandbox) AutofillStore.loadCredentials(this).take(6) else emptyList()
        }
        val responseBuilder = FillResponse.Builder()
        var addedDatasets = 0
        val inline = inlineSpecs(request)

        for ((index, cred) in matches.withIndex()) {
            val title = cred.title.ifBlank { cred.username }
            val presentation = RemoteViews(packageName, R.layout.autofill_item).apply {
                setTextViewText(R.id.autofill_title, title)
                setTextViewText(R.id.autofill_subtitle, cred.username)
            }
            @Suppress("DEPRECATION")
            val datasetBuilder = Dataset.Builder(presentation)
            if (inline != null && index < inline.max) {
                inlinePresentation(inline.specs, index, title, cred.username)?.let {
                    @Suppress("DEPRECATION")
                    datasetBuilder.setInlinePresentation(it)
                }
            }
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

        val saveInfo = buildSaveInfo(parsed, structures)
        if (saveInfo != null) responseBuilder.setSaveInfo(saveInfo)

        if (cancellationSignal.isCanceled) return
        if (addedDatasets == 0 && saveInfo == null) {
            callback.onSuccess(null)
        } else {
            callback.onSuccess(responseBuilder.build())
        }
    }

    private fun buildSaveInfo(
        parsed: ParsedForm,
        structures: List<android.app.assist.AssistStructure>,
    ): SaveInfo? {
        val passwordId = parsed.passwordId
        val usernameId = parsed.usernameId
        if (passwordId != null) {
            // A username field on an earlier screen of this login counts too. (Earlier
            // structures are snapshots from before the user typed, so check the field, not
            // its value; the value arrives in the save request.)
            val earlierUser = usernameId != null || structures.dropLast(1).any {
                AssistStructureParser.parse(it).usernameId != null
            }
            val type = if (earlierUser) {
                SaveInfo.SAVE_DATA_TYPE_USERNAME or SaveInfo.SAVE_DATA_TYPE_PASSWORD
            } else {
                SaveInfo.SAVE_DATA_TYPE_PASSWORD
            }
            val builder = SaveInfo.Builder(type, arrayOf(passwordId))
                .setFlags(SaveInfo.FLAG_SAVE_ON_ALL_VIEWS_INVISIBLE)
            if (usernameId != null) builder.setOptionalIds(arrayOf(usernameId))
            return builder.build()
        }
        if (usernameId != null && Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            // Step one of a two-screen login: hold the username for the password screen.
            return SaveInfo.Builder(SaveInfo.SAVE_DATA_TYPE_USERNAME, arrayOf(usernameId))
                .setFlags(SaveInfo.FLAG_SAVE_ON_ALL_VIEWS_INVISIBLE or SaveInfo.FLAG_DELAY_SAVE)
                .build()
        }
        // A lone username field on Android 8-9 (no delayed save): offering to save just a
        // username there is mostly noise (newsletter and search boxes).
        return null
    }

    private class InlineSpecs(val specs: List<InlinePresentationSpec>, val max: Int)

    /** The keyboard's inline-suggestion slots (Android 11+), when it asked for any. */
    private fun inlineSpecs(request: FillRequest): InlineSpecs? {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.R) return null
        val req = request.inlineSuggestionsRequest ?: return null
        val specs = req.inlinePresentationSpecs
        if (specs.isEmpty() || req.maxSuggestionCount <= 0) return null
        return InlineSpecs(specs, req.maxSuggestionCount)
    }

    /** A keyboard chip for one login; null when the keyboard's style isn't supported. */
    private fun inlinePresentation(
        specs: List<InlinePresentationSpec>,
        index: Int,
        title: String,
        subtitle: String,
    ): InlinePresentation? {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.R) return null
        val spec = specs[minOf(index, specs.size - 1)]
        if (!UiVersions.getVersions(spec.style).contains(UiVersions.INLINE_UI_VERSION_1)) {
            return null
        }
        return try {
            // Long-pressing a chip opens Liso (required attribution intent).
            val attribution = PendingIntent.getActivity(
                this,
                0x1A70 + index,
                Intent(this, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
                PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
            )
            val content = InlineSuggestionUi.newContentBuilder(attribution)
                .setTitle(title)
                .apply { if (subtitle.isNotBlank() && subtitle != title) setSubtitle(subtitle) }
                .setStartIcon(Icon.createWithResource(this, R.mipmap.ic_launcher))
                .setContentDescription("Liso: $title")
                .build()
            val slice: Slice = content.slice
            InlinePresentation(slice, spec, false)
        } catch (_: Exception) {
            null
        }
    }

    override fun onSaveRequest(request: SaveRequest, callback: SaveCallback) {
        worker.execute {
            try {
                handleSave(request, callback)
            } catch (_: Exception) {
                runCatching { callback.onFailure("Liso could not save this login") }
            }
        }
    }

    private fun handleSave(request: SaveRequest, callback: SaveCallback) {
        val forms = request.fillContexts.map { AssistStructureParser.parse(it.structure) }
        if (forms.isEmpty()) {
            callback.onSuccess()
            return
        }
        val parsed = AssistStructureParser.merge(forms)
        if (parsed.packageName == packageName && !sandboxActive) {
            callback.onSuccess()
            return
        }
        val user = parsed.usernameValue.orEmpty().trim()
        val pass = parsed.passwordValue.orEmpty()
        if (pass.isEmpty()) {
            // Nothing worth keeping without a password (a delayed username-only step).
            callback.onSuccess()
            return
        }
        val target = resolveTarget(parsed, SAVE_DAL_BUDGET_MS)
        // An unverified website claim is kept (as a new login, never an update) under the
        // claimed domain, and never linked to the app: if the app is a browser Liso doesn't
        // know, linking it would offer one site's login on every site.
        val domain = target.domain ?: target.reportedDomain
        AutofillStore.addPendingSave(
            context = this,
            save = PendingSave(
                title = domain ?: appLabel(parsed.packageName) ?: parsed.packageName ?: user,
                username = user,
                password = pass,
                domain = domain,
                packageName = if (domain == null) parsed.packageName else null,
                createdAtMs = System.currentTimeMillis(),
                domainVerified = target.domain != null || target.reportedDomain == null,
            ),
        )
        // Android 9+: open Liso right away so it imports the login (after unlock, if locked)
        // and confirms it. Older versions import it the next time Liso is unlocked.
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            try {
                val intent = Intent(this, MainActivity::class.java)
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP)
                    .putExtra(EXTRA_PENDING_SAVE, true)
                val pi = PendingIntent.getActivity(
                    this,
                    0x5A7E,
                    intent,
                    PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
                )
                callback.onSuccess(pi.intentSender)
                return
            } catch (_: Exception) {
                // Fall through: the login stays queued for the next unlock.
            }
        }
        callback.onSuccess()
    }

    private fun appLabel(pkg: String?): String? {
        if (pkg.isNullOrBlank()) return null
        return try {
            val info = packageManager.getApplicationInfo(pkg, 0)
            packageManager.getApplicationLabel(info).toString().takeIf { it.isNotBlank() }
        } catch (_: PackageManager.NameNotFoundException) {
            null
        } catch (_: Exception) {
            null
        }
    }
}
