import AuthenticationServices
import Flutter
import Security
import UIKit

/// `com.liso.app/autofill` on iOS: syncs unlocked credentials to the shared Keychain access
/// group and `ASCredentialIdentityStore` so `AutoFillExtension` can fill logins across Safari
/// and iOS apps, and hands the passwords and passkeys the extension saved to Dart. Storage is
/// shared with the extension: client/apple/AutoFillShared/LisoAutoFillStore.swift.
final class LisoAutoFillPlugin: NSObject, FlutterPlugin {
  private static let appGroup = "group.com.liso.app"
  private static let defaultsKey = "liso_autofill_credentials_v1"
  private static let passkeyDefaultsKey = "liso_autofill_passkeys_v1"
  private var turnOnPromptDidNotEnable = false

  static func register(with registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(
      name: "com.liso.app/autofill", binaryMessenger: registrar.messenger())
    registrar.addMethodCallDelegate(LisoAutoFillPlugin(), channel: channel)
  }

  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "isSupported":
      result(true)
    case "isEnabled":
      ASCredentialIdentityStore.shared.getState { state in
        // Liso was just turned on (or iOS emptied the store when it was off): fill QuickType
        // from the Keychain now instead of waiting for the next vault change.
        LisoAutoFillIdentities.noteState(enabled: state.isEnabled)
        DispatchQueue.main.async {
          result(state.isEnabled)
        }
      }
    case "openSettings":
      openAutoFillSettings(result: result)
    case "syncCredentials":
      let args = call.arguments as? [String: Any]
      let creds = (args?["credentials"] as? [[String: Any]]) ?? []
      let passkeys = (args?["passkeys"] as? [[String: Any]]) ?? []
      saveCredentials(creds, passkeys: passkeys) { error in
        DispatchQueue.main.async {
          if let error = error {
            result(
              FlutterError(
                code: "autofill_sync_error", message: error.localizedDescription, details: nil))
          } else {
            result(nil)
          }
        }
      }
    case "clearCredentials":
      clearCredentials {
        DispatchQueue.main.async {
          result(nil)
        }
      }
    case "peekPendingSaves":
      result(peekPendingSaves())
    case "ackPendingSaves":
      let args = call.arguments as? [String: Any]
      ackPendingSaves(Set((args?["ids"] as? [String]) ?? []))
      result(nil)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private func openAutoFillSettings(result: @escaping FlutterResult) {
    ASCredentialIdentityStore.shared.getState { [weak self] state in
      DispatchQueue.main.async {
        guard let self = self else {
          result(false)
          return
        }
        if state.isEnabled {
          self.turnOnPromptDidNotEnable = false
        } else if !self.turnOnPromptDidNotEnable {
          if #available(iOS 18.0, *) {
            // If the inline prompt fails to enable (user dismissed or iOS hit the 3-provider
            // limit), skip re-prompting on subsequent taps and open AutoFill & Passwords settings.
            let startedAt = Date()
            ASSettingsHelper.requestToTurnOnCredentialProviderExtension { enabled in
              DispatchQueue.main.async {
                if enabled {
                  self.turnOnPromptDidNotEnable = false
                  result(true)
                } else {
                  self.turnOnPromptDidNotEnable = true
                  if Date().timeIntervalSince(startedAt) < 0.25 {
                    // System suppressed the prompt instead of showing it; fall back directly.
                    self.openCredentialProviderSettings(result: result)
                  } else {
                    result(false)
                  }
                }
              }
            }
            return
          }
        }
        self.openCredentialProviderSettings(result: result)
      }
    }
  }

  private func openCredentialProviderSettings(result: @escaping FlutterResult) {
    if #available(iOS 17.0, *) {
      ASSettingsHelper.openCredentialProviderAppSettings { error in
        DispatchQueue.main.async {
          if error == nil {
            result(true)
            return
          }
          self.openFallbackAppSettings(result: result)
        }
      }
    } else {
      openFallbackAppSettings(result: result)
    }
  }

  private func openFallbackAppSettings(result: @escaping FlutterResult) {
    guard let url = URL(string: UIApplication.openSettingsURLString) else {
      result(false)
      return
    }
    UIApplication.shared.open(url, options: [:]) { ok in
      result(ok)
    }
  }

  private func saveCredentials(
    _ creds: [[String: Any]], passkeys: [[String: Any]], completion: @escaping (Error?) -> Void
  ) {
    // Scrub any legacy plaintext UserDefaults copies from earlier builds; credentials and
    // passkey private keys live exclusively in the hardware-protected Keychain access group.
    if let defaults = UserDefaults(suiteName: Self.appGroup) {
      defaults.removeObject(forKey: Self.defaultsKey)
      defaults.removeObject(forKey: Self.passkeyDefaultsKey)
    }
    if let data = try? JSONSerialization.data(withJSONObject: creds, options: []) {
      LisoAutoFillKeychain.write(data, account: LisoAutoFillKeychain.credentialsAccount)
    }
    // Passkeys the extension created that the vault has not imported yet stay usable for sign-in.
    var allPasskeys = passkeys
    let synced = Set(passkeys.compactMap { $0["credentialId"] as? String })
    for entry in LisoAutoFillKeychain.readArray(
      account: LisoAutoFillKeychain.pendingPasskeySavesAccount)
    {
      guard let credId = entry["credentialId"] as? String, !credId.isEmpty,
        !synced.contains(credId)
      else { continue }
      var active = entry
      active.removeValue(forKey: "kind")
      allPasskeys.append(active)
    }
    if let pkData = try? JSONSerialization.data(withJSONObject: allPasskeys, options: []) {
      LisoAutoFillKeychain.write(pkData, account: LisoAutoFillKeychain.passkeysAccount)
    }
    // QuickType gets the synced logins, password saves the vault has not imported yet, and
    // passkeys. Skipped while Liso is not the enabled provider, then redone on `isEnabled`.
    LisoAutoFillIdentities.rebuild(completion: completion)
  }

  private func clearCredentials(completion: @escaping () -> Void) {
    LisoAutoFillKeychain.delete(account: LisoAutoFillKeychain.credentialsAccount)
    LisoAutoFillKeychain.delete(account: LisoAutoFillKeychain.passkeysAccount)
    if let defaults = UserDefaults(suiteName: Self.appGroup) {
      defaults.removeObject(forKey: Self.defaultsKey)
      defaults.removeObject(forKey: Self.passkeyDefaultsKey)
    }
    LisoAutoFillIdentities.removeAll(completion: completion)
  }

  /// Saves queued by older builds carry no id; derive a stable one from their contents.
  private static func pendingId(_ entry: [String: Any]) -> String {
    if let id = entry["id"] as? String, !id.isEmpty { return id }
    let created = (entry["createdAtMs"] as? NSNumber)?.int64Value ?? 0
    let user = entry["username"] as? String ?? ""
    let cred = entry["credentialId"] as? String ?? ""
    return "legacy:\(created):\(user):\(cred)"
  }

  /// Returns pending saves without removing them. Dart removes each with `ackPendingSaves`
  /// once it is in the vault (or dismissed), so a failed vault write never loses a save.
  private func peekPendingSaves() -> [[String: Any]] {
    var combined: [[String: Any]] = []
    for var entry in LisoAutoFillKeychain.readArray(
      account: LisoAutoFillKeychain.pendingSavesAccount)
    {
      if entry["kind"] == nil { entry["kind"] = "password" }
      entry["id"] = Self.pendingId(entry)
      combined.append(entry)
    }
    for var entry in LisoAutoFillKeychain.readArray(
      account: LisoAutoFillKeychain.pendingPasskeySavesAccount)
    {
      entry["kind"] = "passkey"
      entry["id"] = Self.pendingId(entry)
      combined.append(entry)
    }
    return combined
  }

  private func ackPendingSaves(_ ids: Set<String>) {
    guard !ids.isEmpty else { return }
    var removedPasswordSave = false
    for account in [
      LisoAutoFillKeychain.pendingSavesAccount, LisoAutoFillKeychain.pendingPasskeySavesAccount,
    ] {
      let current = LisoAutoFillKeychain.readArray(account: account)
      let kept = current.filter { !ids.contains(Self.pendingId($0)) }
      guard kept.count != current.count else { continue }
      LisoAutoFillKeychain.writeArray(kept, account: account)
      if account == LisoAutoFillKeychain.pendingSavesAccount { removedPasswordSave = true }
    }
    // A dismissed save must stop showing in QuickType; an imported one shows as the vault login
    // after the next sync.
    if removedPasswordSave { LisoAutoFillIdentities.rebuild() }
  }
}
