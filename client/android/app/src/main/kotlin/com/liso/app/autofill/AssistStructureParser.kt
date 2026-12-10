package com.liso.app.autofill

import android.app.assist.AssistStructure
import android.os.Build
import android.text.InputType
import android.view.View
import android.view.autofill.AutofillId
import androidx.annotation.RequiresApi

data class ParsedForm(
    val usernameId: AutofillId? = null,
    val passwordId: AutofillId? = null,
    val usernameValue: String? = null,
    val passwordValue: String? = null,
    val webDomain: String? = null,
    val packageName: String? = null,
) {
    val hasFields: Boolean get() = usernameId != null || passwordId != null
}

/**
 * Inspects an Android [AssistStructure] to locate username/email/phone and password fields
 * plus the target web domain or app package name.
 *
 * Only editable text fields count ([View.AUTOFILL_TYPE_TEXT]): a "Forgot password?" button or a
 * `password_layout` container must never be taken for the password field. When a screen has a
 * password field but no recognizable username field, the visible text field right before it is
 * used (most native apps label it "Phone", "Login", "Account" or nothing at all).
 */
@RequiresApi(Build.VERSION_CODES.O)
object AssistStructureParser {
    private val USERNAME_WORDS = listOf(
        "username", "user_name", "user-name", "userid", "user_id", "login", "email", "e-mail",
        "mail", "account", "phone", "mobile", "identifier", "userfield", "user",
    )
    private val IGNORE_WORDS = listOf("search", "captcha", "otp", "one-time", "promo", "coupon")
    private val NON_TEXT_HTML_TYPES = setOf(
        "hidden", "submit", "button", "checkbox", "radio", "image", "reset", "file", "search",
    )

    fun parse(structure: AssistStructure): ParsedForm {
        var usernameId: AutofillId? = null
        var passwordId: AutofillId? = null
        var usernameVal: String? = null
        var passwordVal: String? = null
        var webDomain: String? = null
        // Last plain text field seen before the first password field (username fallback).
        var candidateId: AutofillId? = null
        var candidateVal: String? = null
        val pkg = structure.activityComponent?.packageName

        fun visit(node: AssistStructure.ViewNode, parentVisible: Boolean) {
            if (webDomain == null && !node.webDomain.isNullOrBlank()) {
                webDomain = node.webDomain
            }
            val visible = parentVisible && node.visibility == View.VISIBLE
            val autofillId = node.autofillId
            if (visible && autofillId != null && node.autofillType == View.AUTOFILL_TYPE_TEXT) {
                classify(node)?.let { (kind, value) ->
                    when (kind) {
                        FieldKind.PASSWORD -> if (passwordId == null) {
                            passwordId = autofillId
                            passwordVal = value
                        }
                        FieldKind.USERNAME -> if (usernameId == null) {
                            usernameId = autofillId
                            usernameVal = value
                        }
                        FieldKind.TEXT -> if (passwordId == null) {
                            candidateId = autofillId
                            candidateVal = value
                        }
                    }
                }
            }
            for (i in 0 until node.childCount) {
                visit(node.getChildAt(i), visible)
            }
        }

        for (i in 0 until structure.windowNodeCount) {
            visit(structure.getWindowNodeAt(i).rootViewNode, true)
        }

        if (usernameId == null && passwordId != null && candidateId != null) {
            usernameId = candidateId
            usernameVal = candidateVal
        }

        return ParsedForm(
            usernameId = usernameId,
            passwordId = passwordId,
            usernameValue = usernameVal,
            passwordValue = passwordVal,
            webDomain = webDomain,
            packageName = pkg,
        )
    }

    private enum class FieldKind { USERNAME, PASSWORD, TEXT }

    private fun classify(node: AssistStructure.ViewNode): Pair<FieldKind, String?>? {
        val hints = node.autofillHints?.map { it.lowercase() } ?: emptyList()
        val value = node.autofillValue?.takeIf { it.isText }?.textValue?.toString()
            ?.takeIf { it.isNotEmpty() }
        val hintText = listOfNotNull(
            node.hint,
            node.idEntry,
            node.contentDescription?.toString(),
        ).joinToString(" ").lowercase()
        val attrs = node.htmlInfo?.attributes
        val htmlType = attrs?.firstOrNull { it.first.equals("type", ignoreCase = true) }
            ?.second?.lowercase()
        val htmlAutocomplete = attrs
            ?.firstOrNull { it.first.equals("autocomplete", ignoreCase = true) }
            ?.second?.lowercase()
        val htmlName = attrs
            ?.filter { it.first.equals("name", true) || it.first.equals("id", true) }
            ?.joinToString(" ") { it.second.orEmpty() }?.lowercase().orEmpty()
        if (htmlType != null && htmlType in NON_TEXT_HTML_TYPES) return null

        val inputClass = node.inputType and InputType.TYPE_MASK_CLASS
        val variation = node.inputType and InputType.TYPE_MASK_VARIATION
        val words = "$hintText $htmlName"

        val passwordVariation = inputClass == InputType.TYPE_CLASS_TEXT && (
            variation == InputType.TYPE_TEXT_VARIATION_PASSWORD ||
                variation == InputType.TYPE_TEXT_VARIATION_WEB_PASSWORD ||
                variation == InputType.TYPE_TEXT_VARIATION_VISIBLE_PASSWORD
            ) || (inputClass == InputType.TYPE_CLASS_NUMBER &&
            variation == InputType.TYPE_NUMBER_VARIATION_PASSWORD)
        val isPassword = hints.any { it.contains(View.AUTOFILL_HINT_PASSWORD) } ||
            htmlType == "password" ||
            htmlAutocomplete?.contains("password") == true ||
            passwordVariation ||
            (hints.isEmpty() && (words.contains("password") || words.contains("passwd")))
        if (isPassword) {
            // Never treat a one-time code field as the account password.
            if (htmlAutocomplete == "one-time-code" || hints.any { it.contains("otp") }) return null
            return FieldKind.PASSWORD to value
        }

        val ignored = IGNORE_WORDS.any { words.contains(it) } ||
            htmlAutocomplete == "one-time-code" ||
            hints.any { it.contains("otp") || it.contains("search") }
        if (ignored) return null

        val isUsername = hints.any {
            it.contains(View.AUTOFILL_HINT_USERNAME) ||
                it.contains(View.AUTOFILL_HINT_EMAIL_ADDRESS) ||
                it.contains(View.AUTOFILL_HINT_PHONE) ||
                it.contains("username") || it.contains("email")
        } || htmlType == "email" || htmlType == "tel" ||
            htmlAutocomplete == "username" || htmlAutocomplete == "email" ||
            htmlAutocomplete == "tel" ||
            (inputClass == InputType.TYPE_CLASS_TEXT && (
                variation == InputType.TYPE_TEXT_VARIATION_EMAIL_ADDRESS ||
                    variation == InputType.TYPE_TEXT_VARIATION_WEB_EMAIL_ADDRESS
                )) ||
            USERNAME_WORDS.any { words.contains(it) }
        if (isUsername) return FieldKind.USERNAME to value

        // Plain single-line text or phone input: a username candidate only.
        val multiLine = inputClass == InputType.TYPE_CLASS_TEXT &&
            (node.inputType and InputType.TYPE_TEXT_FLAG_MULTI_LINE) != 0
        val textLike = inputClass == InputType.TYPE_CLASS_TEXT ||
            inputClass == InputType.TYPE_CLASS_PHONE ||
            inputClass == InputType.TYPE_CLASS_NUMBER ||
            node.inputType == InputType.TYPE_NULL
        if (!textLike || multiLine) return null
        return FieldKind.TEXT to value
    }

    /**
     * Merges the forms of every fill context of a session (oldest first), so a login split over
     * two screens (email first, password next) yields one username + password pair. Field ids
     * come from the latest screen; values fall back to earlier screens.
     */
    fun merge(forms: List<ParsedForm>): ParsedForm {
        if (forms.isEmpty()) return ParsedForm()
        val latest = forms.last()
        val reversed = forms.asReversed()
        return latest.copy(
            usernameValue = latest.usernameValue
                ?: reversed.firstNotNullOfOrNull { it.usernameValue?.takeIf { v -> v.isNotBlank() } },
            passwordValue = latest.passwordValue
                ?: reversed.firstNotNullOfOrNull { it.passwordValue?.takeIf { v -> v.isNotEmpty() } },
            webDomain = latest.webDomain ?: reversed.firstNotNullOfOrNull { it.webDomain },
            packageName = latest.packageName ?: reversed.firstNotNullOfOrNull { it.packageName },
        )
    }
}
