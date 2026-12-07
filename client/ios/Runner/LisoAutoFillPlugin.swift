import AuthenticationServices
import Flutter
import Security
import UIKit

/// `com.liso.app/autofill` on iOS: syncs unlocked credentials to the shared App Group
/// Keychain and `ASCredentialIdentityStore` so `AutoFillExtension` can fill logins across
/// Safari and iOS apps.
final class LisoAutoFillPlugin: NSObject, FlutterPlugin {
  private static let appGroup = "group.com.liso.app"
  private static let keychainService = "com.liso.app.autofill"
  private static let keychainAccount = "credentials_v1"
  private static let passkeyAccount = "passkeys_v1"
  private static let pendingSavesAccount = "pending_saves_v1"
  private static let pendingPasskeyAccount = "pending_passkey_saves_v1"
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
      writeKeychain(data, account: Self.keychainAccount)
    }
    // Passkeys the extension created that the vault has not imported yet stay usable for sign-in.
    var allPasskeys = passkeys
    let synced = Set(passkeys.compactMap { $0["credentialId"] as? String })
    for entry in readArray(account: Self.pendingPasskeyAccount) {
      guard let credId = entry["credentialId"] as? String, !credId.isEmpty,
        !synced.contains(credId)
      else { continue }
      var active = entry
      active.removeValue(forKey: "kind")
      allPasskeys.append(active)
    }
    if let pkData = try? JSONSerialization.data(withJSONObject: allPasskeys, options: []) {
      writeKeychain(pkData, account: Self.passkeyAccount)
    }

    var identities: [ASPasswordCredentialIdentity] = []
    for cred in creds {
      let id = cred["id"] as? String ?? ""
      let username = cred["username"] as? String ?? ""
      let domains = (cred["domains"] as? [String]) ?? []
      guard !id.isEmpty, !username.isEmpty else { continue }
      let targets = domains.isEmpty ? ["liso.local"] : domains
      for domain in targets {
        let serviceId = ASCredentialServiceIdentifier(identifier: domain, type: .domain)
        let identity = ASPasswordCredentialIdentity(
          serviceIdentifier: serviceId,
          user: username,
          recordIdentifier: id
        )
        identities.append(identity)
      }
    }

    ASCredentialIdentityStore.shared.getState { state in
      guard state.isEnabled else {
        completion(nil)
        return
      }
      if #available(iOS 17.0, *) {
        var allIdentities: [ASCredentialIdentity] = identities
        for pk in allPasskeys {
          let id = pk["id"] as? String ?? ""
          let rpId = pk["rpId"] as? String ?? ""
          let userName = pk["userName"] as? String ?? ""
          let credIdStr = pk["credentialId"] as? String ?? ""
          let userHandleStr = pk["userHandle"] as? String ?? ""
          guard !id.isEmpty, !rpId.isEmpty,
            let credIdData = Self.decodeBase64Url(credIdStr),
            !credIdData.isEmpty,
            let userHandleData = Self.decodeBase64Url(userHandleStr)
          else { continue }
          allIdentities.append(
            ASPasskeyCredentialIdentity(
              relyingPartyIdentifier: rpId,
              userName: userName,
              credentialID: credIdData,
              userHandle: userHandleData,
              recordIdentifier: id
            ))
        }
        ASCredentialIdentityStore.shared.replaceCredentialIdentities(allIdentities) { _, err in
          completion(err)
        }
      } else {
        ASCredentialIdentityStore.shared.replaceCredentialIdentities(with: identities) { _, err in
          completion(err)
        }
      }
    }
  }

  private func clearCredentials(completion: @escaping () -> Void) {
    deleteKeychain(account: Self.keychainAccount)
    deleteKeychain(account: Self.passkeyAccount)
    if let defaults = UserDefaults(suiteName: Self.appGroup) {
      defaults.removeObject(forKey: Self.defaultsKey)
      defaults.removeObject(forKey: Self.passkeyDefaultsKey)
    }
    ASCredentialIdentityStore.shared.getState { state in
      guard state.isEnabled else {
        completion()
        return
      }
      ASCredentialIdentityStore.shared.removeAllCredentialIdentities { _, _ in
        completion()
      }
    }
  }

  private func readArray(account: String) -> [[String: Any]] {
    guard let data = readKeychain(account: account),
      let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]]
    else { return [] }
    return arr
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
  /// once it is in the vault (or dismissed), so a failed vault write never loses a passkey.
  private func peekPendingSaves() -> [[String: Any]] {
    var combined: [[String: Any]] = []
    for var entry in readArray(account: Self.pendingSavesAccount) {
      if entry["kind"] == nil { entry["kind"] = "password" }
      entry["id"] = Self.pendingId(entry)
      combined.append(entry)
    }
    for var entry in readArray(account: Self.pendingPasskeyAccount) {
      entry["kind"] = "passkey"
      entry["id"] = Self.pendingId(entry)
      combined.append(entry)
    }
    return combined
  }

  private func ackPendingSaves(_ ids: Set<String>) {
    guard !ids.isEmpty else { return }
    for account in [Self.pendingSavesAccount, Self.pendingPasskeyAccount] {
      let current = readArray(account: account)
      let kept = current.filter { !ids.contains(Self.pendingId($0)) }
      guard kept.count != current.count else { continue }
      if kept.isEmpty {
        deleteKeychain(account: account)
      } else if let data = try? JSONSerialization.data(withJSONObject: kept, options: []) {
        writeKeychain(data, account: account)
      }
    }
  }

  private static let resolvedAccessGroup: String? = {
    if let raw = Bundle.main.object(forInfoDictionaryKey: "AppIdentifierPrefix") as? String {
      let prefix = raw.trimmingCharacters(in: .whitespacesAndNewlines)
      if !prefix.isEmpty && !prefix.contains("$(") {
        return prefix.hasSuffix(".")
          ? "\(prefix)\(keychainService)"
          : "\(prefix).\(keychainService)"
      }
    }
    let probeAccount = "__liso_access_group_probe__"
    var query: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: keychainService,
      kSecAttrAccount as String: probeAccount,
      kSecReturnAttributes as String: true,
      kSecMatchLimit as String: kSecMatchLimitOne,
    ]
    var item: CFTypeRef?
    var status = SecItemCopyMatching(query as CFDictionary, &item)
    if status == errSecItemNotFound {
      var addQuery = query
      addQuery.removeValue(forKey: kSecReturnAttributes as String)
      addQuery.removeValue(forKey: kSecMatchLimit as String)
      addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
      addQuery[kSecValueData as String] = Data([0])
      if SecItemAdd(addQuery as CFDictionary, nil) == errSecSuccess {
        status = SecItemCopyMatching(query as CFDictionary, &item)
        var delQuery = addQuery
        delQuery.removeValue(forKey: kSecAttrAccessible as String)
        delQuery.removeValue(forKey: kSecValueData as String)
        SecItemDelete(delQuery as CFDictionary)
      }
    }
    if status == errSecSuccess,
      let attrs = item as? [String: Any],
      let defaultGroup = attrs[kSecAttrAccessGroup as String] as? String,
      let dotIdx = defaultGroup.firstIndex(of: ".")
    {
      let prefix = String(defaultGroup[..<dotIdx])
      if !prefix.isEmpty && prefix != "test" {
        return "\(prefix).\(keychainService)"
      }
    }
    return nil
  }()

  private func baseKeychainQuery(account: String) -> [String: Any] {
    var query: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: Self.keychainService,
      kSecAttrAccount as String: account,
    ]
    if let group = Self.resolvedAccessGroup {
      query[kSecAttrAccessGroup as String] = group
    }
    return query
  }

  private func readKeychain(account: String) -> Data? {
    var query = baseKeychainQuery(account: account)
    query[kSecReturnData as String] = true
    query[kSecMatchLimit as String] = kSecMatchLimitOne
    var item: CFTypeRef?
    return SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess
      ? (item as? Data) : nil
  }

  @discardableResult
  private func writeKeychain(_ data: Data, account: String) -> Bool {
    let query = baseKeychainQuery(account: account)
    let updateStatus = SecItemUpdate(
      query as CFDictionary,
      [kSecValueData as String: data] as CFDictionary
    )
    if updateStatus == errSecSuccess {
      return true
    }
    if updateStatus == errSecItemNotFound {
      var addQuery = query
      addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
      addQuery[kSecValueData as String] = data
      return SecItemAdd(addQuery as CFDictionary, nil) == errSecSuccess
    }
    return false
  }

  private func deleteKeychain(account: String) {
    let query = baseKeychainQuery(account: account)
    SecItemDelete(query as CFDictionary)
  }

  private static func decodeBase64Url(_ raw: String) -> Data? {
    var s = raw.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
    while s.count % 4 != 0 { s.append("=") }
    return Data(base64Encoded: s)
  }
}
