// SPDX-License-Identifier: AGPL-3.0-only
//
// User-visible strings of the AutoFill extensions. Translations live in the extension's String
// Catalog (client/apple/AutoFillShared/Localizable.xcstrings); the English text here is the
// fallback when a key is missing.

import Foundation

enum LisoAutoFillText {
  private static func text(_ key: String, _ english: String) -> String {
    NSLocalizedString(key, tableName: nil, bundle: .main, value: english, comment: "")
  }

  static var title: String { text("autofill.title", "Liso AutoFill") }
  static var searchPlaceholder: String { text("autofill.search.placeholder", "Search logins") }
  static var emptyNoLogins: String {
    text(
      "autofill.empty.no_logins",
      "No logins yet. Open Liso and unlock your vault to use your logins here.")
  }
  static var emptyNoResults: String { text("autofill.empty.no_results", "No matching logins") }
  static var sectionPasskeys: String { text("autofill.section.passkeys", "Passkeys") }
  static var sectionSuggested: String { text("autofill.section.suggested", "Suggested") }
  static var sectionOther: String { text("autofill.section.other", "Other Logins") }
  static var sectionAll: String { text("autofill.section.all", "All Logins") }
  static var noUsername: String { text("autofill.no_username", "No username") }
  static var pendingNote: String { text("autofill.pending_note", "Open Liso to finish saving") }
  static var cancel: String { text("autofill.cancel", "Cancel") }
  static var authReason: String { text("autofill.auth.reason", "Unlock Liso AutoFill") }
  static var passcodeRequired: String {
    text(
      "autofill.auth.passcode_required",
      "Set a device passcode to use Liso passwords and passkeys")
  }

  static var updateTitle: String { text("autofill.save.update.title", "Update Password?") }
  static func updateMessage(user: String, site: String) -> String {
    String(
      format: text(
        "autofill.save.update.message",
        "Liso already has a login for %1$@ on %2$@. Update its password to the one you just used, or keep both logins?"
      ), user, site)
  }
  static func updateMessageNoUser(site: String) -> String {
    String(
      format: text(
        "autofill.save.update.message_no_user",
        "Liso already has a login on %@. Update its password to the one you just used, or keep both logins?"
      ), site)
  }
  static var updateButton: String { text("autofill.save.update.button", "Update Password") }
  static var saveAsNewButton: String { text("autofill.save.new.button", "Save as New Login") }
  static var notNowButton: String { text("autofill.save.not_now", "Not Now") }
}
