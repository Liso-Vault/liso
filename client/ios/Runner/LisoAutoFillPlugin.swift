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
      DispatchQueue.main.async {
        guard let url = URL(string: UIApplication.openSettingsURLString) else {
          result(false)
          return
        }
        UIApplication.shared.open(url, options: [:]) { ok in
          result(ok)
        }
      }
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
    case "consumePendingSaves":
      result(consumePendingSaves())
    default:
      result(FlutterMethodNotImplemented)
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
    if let pkData = try? JSONSerialization.data(withJSONObject: passkeys, options: []) {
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
        for pk in passkeys {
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

  private func consumePendingSaves() -> [[String: Any]] {
    var combined: [[String: Any]] = []

    if let data = readKeychain(account: Self.pendingSavesAccount),
      let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]]
    {
      for var entry in arr {
        if entry["kind"] == nil {
          entry["kind"] = "password"
        }
        combined.append(entry)
      }
      deleteKeychain(account: Self.pendingSavesAccount)
    }

    if let data = readKeychain(account: Self.pendingPasskeyAccount),
      let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]]
    {
      for var entry in arr {
        entry["kind"] = "passkey"
        combined.append(entry)
      }
      deleteKeychain(account: Self.pendingPasskeyAccount)
    }

    return combined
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
