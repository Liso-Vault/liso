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
 * Inspects an Android [AssistStructure] to locate username/email and password fields
 * plus the target web domain or app package name.
 */
@RequiresApi(Build.VERSION_CODES.O)
object AssistStructureParser {
    fun parse(structure: AssistStructure): ParsedForm {
        var usernameId: AutofillId? = null
        var passwordId: AutofillId? = null
        var usernameVal: String? = null
        var passwordVal: String? = null
        var webDomain: String? = null
        val pkg = structure.activityComponent?.packageName

        fun visit(node: AssistStructure.ViewNode) {
            if (webDomain == null && !node.webDomain.isNullOrBlank()) {
                webDomain = node.webDomain
            }
            val autofillId = node.autofillId
            if (autofillId != null) {
                val hints = node.autofillHints?.map { it.lowercase() } ?: emptyList()
                val textVal = node.autofillValue?.takeIf { it.isText }?.textValue?.toString()
                    ?: node.text?.toString()
                val hintText = listOfNotNull(
                    node.hint,
                    node.idEntry,
                    node.contentDescription?.toString(),
                ).joinToString(" ").lowercase()
                val inputType = node.inputType
                val variation = inputType and InputType.TYPE_MASK_VARIATION
                val htmlType = node.htmlInfo?.attributes
                    ?.firstOrNull { it.first.equals("type", ignoreCase = true) }
                    ?.second?.lowercase()
                val htmlAutocomplete = node.htmlInfo?.attributes
                    ?.firstOrNull { it.first.equals("autocomplete", ignoreCase = true) }
                    ?.second?.lowercase()

                val isPassword = hints.any {
                    it.contains(View.AUTOFILL_HINT_PASSWORD) || it.contains("password")
                } || htmlType == "password" ||
                    htmlAutocomplete?.contains("password") == true ||
                    variation == InputType.TYPE_TEXT_VARIATION_PASSWORD ||
                    variation == InputType.TYPE_TEXT_VARIATION_WEB_PASSWORD ||
                    variation == InputType.TYPE_TEXT_VARIATION_VISIBLE_PASSWORD ||
                    hintText.contains("password")

                val isUsername = !isPassword && (
                    hints.any {
                        it.contains(View.AUTOFILL_HINT_USERNAME) ||
                            it.contains(View.AUTOFILL_HINT_EMAIL_ADDRESS) ||
                            it.contains("username") ||
                            it.contains("email")
                    } || htmlType == "email" ||
                        htmlAutocomplete == "username" ||
                        htmlAutocomplete == "email" ||
                        variation == InputType.TYPE_TEXT_VARIATION_EMAIL_ADDRESS ||
                        variation == InputType.TYPE_TEXT_VARIATION_WEB_EMAIL_ADDRESS ||
                        hintText.contains("username") ||
                        hintText.contains("email")
                    )

                if (isPassword && passwordId == null) {
                    passwordId = autofillId
                    if (!textVal.isNullOrEmpty()) passwordVal = textVal
                } else if (isUsername && usernameId == null) {
                    usernameId = autofillId
                    if (!textVal.isNullOrEmpty()) usernameVal = textVal
                }
            }

            for (i in 0 until node.childCount) {
                visit(node.getChildAt(i))
            }
        }

        for (i in 0 until structure.windowNodeCount) {
            visit(structure.getWindowNodeAt(i).rootViewNode)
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
}
