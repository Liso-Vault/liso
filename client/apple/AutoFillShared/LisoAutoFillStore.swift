// SPDX-License-Identifier: AGPL-3.0-only
//
// Shared by the Liso app (`LisoAutoFillPlugin`) and its AutoFill credential provider extension
// on iOS and macOS. Everything lives in one Keychain access group
// (`$(AppIdentifierPrefix)com.liso.app.autofill`, service `com.liso.app.autofill`):
//
//   credentials_v1            logins the app synced from the unlocked vault (AutofillCredential.toMap)
//   passkeys_v1               passkeys the app synced, plus passkeys the extension created
//   pending_saves_v1          password saves the extension queued for the app to import
//   pending_passkey_saves_v1  passkeys the extension created for the app to import
//   pending_save_drafts_v1    generated passwords filled into a form that was not submitted yet
//
// Only Foundation, Security and AuthenticationServices: no UIKit/AppKit.

import AuthenticationServices
import Foundation
import Security

// MARK: - Keychain

enum LisoAutoFillKeychain {
  static let service = "com.liso.app.autofill"
  static let credentialsAccount = "credentials_v1"
  static let passkeysAccount = "passkeys_v1"
  static let pendingSavesAccount = "pending_saves_v1"
  static let pendingPasskeySavesAccount = "pending_passkey_saves_v1"
  static let saveDraftsAccount = "pending_save_drafts_v1"

  /// The shared access group: the Info.plist `AppIdentifierPrefix` when set, otherwise the team
  /// prefix of this process's default access group.
  static let accessGroup: String? = {
    if let raw = Bundle.main.object(forInfoDictionaryKey: "AppIdentifierPrefix") as? String {
      let prefix = raw.trimmingCharacters(in: .whitespacesAndNewlines)
      if !prefix.isEmpty && !prefix.contains("$(") {
        return prefix.hasSuffix(".") ? "\(prefix)\(service)" : "\(prefix).\(service)"
      }
    }
    let probeAccount = "__liso_access_group_probe__"
    var query = platformQuery([
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: service,
      kSecAttrAccount as String: probeAccount,
    ])
    query[kSecReturnAttributes as String] = true
    query[kSecMatchLimit as String] = kSecMatchLimitOne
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
        return "\(prefix).\(service)"
      }
    }
    return nil
  }()

  private static func platformQuery(_ base: [String: Any]) -> [String: Any] {
    var query = base
    #if os(macOS)
      query[kSecUseDataProtectionKeychain as String] = true
    #endif
    return query
  }

  private static func baseQuery(account: String) -> [String: Any] {
    var query = platformQuery([
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: service,
      kSecAttrAccount as String: account,
    ])
    if let group = accessGroup {
      query[kSecAttrAccessGroup as String] = group
    }
    return query
  }

  static func read(account: String) -> Data? {
    var query = baseQuery(account: account)
    query[kSecReturnData as String] = true
    query[kSecMatchLimit as String] = kSecMatchLimitOne
    var item: CFTypeRef?
    return SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess
      ? (item as? Data) : nil
  }

  @discardableResult
  static func write(_ data: Data, account: String) -> Bool {
    let query = baseQuery(account: account)
    let updateStatus = SecItemUpdate(
      query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
    if updateStatus == errSecSuccess { return true }
    if updateStatus == errSecItemNotFound {
      var addQuery = query
      addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
      addQuery[kSecValueData as String] = data
      return SecItemAdd(addQuery as CFDictionary, nil) == errSecSuccess
    }
    return false
  }

  static func delete(account: String) {
    SecItemDelete(baseQuery(account: account) as CFDictionary)
  }

  static func readArray(account: String) -> [[String: Any]] {
    guard let data = read(account: account),
      let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]]
    else { return [] }
    return arr
  }

  /// Writes [entries], or deletes the item when there are none.
  @discardableResult
  static func writeArray(_ entries: [[String: Any]], account: String) -> Bool {
    if entries.isEmpty {
      delete(account: account)
      return true
    }
    guard let data = try? JSONSerialization.data(withJSONObject: entries, options: []) else {
      return false
    }
    return write(data, account: account)
  }
}

// MARK: - Hosts and app ids

enum LisoAutoFillHost {
  /// Lowercased host of a URL, a `host/path` string or a bare domain, without port, trailing dot
  /// or leading `www.` (the same form the app stores in `domains`). Nil when there is no host.
  static func normalize(_ raw: String) -> String? {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return nil }
    let withScheme = trimmed.contains("://") ? trimmed : "https://\(trimmed)"
    guard var host = URLComponents(string: withScheme)?.host ?? URL(string: withScheme)?.host
    else { return nil }
    host = host.lowercased()
    while host.hasSuffix(".") { host.removeLast() }
    if host.hasPrefix("www.") { host = String(host.dropFirst(4)) }
    guard !host.isEmpty, host.contains(".") || host.hasPrefix("[") else { return nil }
    return host
  }

  /// The website a service identifier names, or nil for an app identifier.
  static func host(of serviceIdentifier: ASCredentialServiceIdentifier) -> String? {
    if isApp(serviceIdentifier) { return nil }
    return normalize(serviceIdentifier.identifier)
  }

  /// The App ID (`TEAMID.bundle.id`) an iOS/macOS 26.2+ `.app` service identifier names.
  static func appId(of serviceIdentifier: ASCredentialServiceIdentifier) -> String? {
    guard isApp(serviceIdentifier) else { return nil }
    let id = serviceIdentifier.identifier.trimmingCharacters(in: .whitespacesAndNewlines)
    return id.isEmpty ? nil : id
  }

  static func isApp(_ serviceIdentifier: ASCredentialServiceIdentifier) -> Bool {
    if #available(iOS 26.2, macOS 26.2, *) {
      return serviceIdentifier.type == .app
    }
    return false
  }

  /// True for an Apple App ID (`ABCDE12345.com.example.app`), as opposed to an Android package.
  static func isAppleAppId(_ id: String) -> Bool {
    let parts = id.split(separator: ".", maxSplits: 1)
    guard parts.count == 2, parts[0].count == 10, !parts[1].isEmpty else { return false }
    return parts[0].allSatisfy { ($0.isUppercase || $0.isNumber) && $0.isASCII }
  }

  /// Usernames compare like the app does: trimmed and case-insensitive.
  static func sameUser(_ a: String, _ b: String) -> Bool {
    a.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
      == b.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
  }
}

// MARK: - Credentials

struct LisoAutoFillCredential {
  /// Record identifier: the synced `vaultId:itemId`, or the pending save id.
  let id: String
  let title: String
  let username: String
  var password: String
  let domains: [String]
  let appIds: [String]
  let updatedAtMs: Int64
  /// A save the extension queued that the app has not imported yet.
  let isPending: Bool
  /// A synced login whose password is overridden by a newer queued save.
  var hasPendingUpdate: Bool = false

  var displayTitle: String {
    if !title.isEmpty { return title }
    if !username.isEmpty { return username }
    return domains.first ?? appIds.first ?? ""
  }
}

/// A password save as queued in `pending_saves_v1`, in the exact shape
/// `AutofillPendingSave.fromMap` (client/lib/features/autofill/autofill_models.dart) reads.
struct LisoPendingPasswordSave {
  var id: String
  var title: String
  var username: String
  var password: String
  /// Normalized website host; nil for an app save.
  var domain: String?
  /// App ID for a save from an app with no website; nil for a website save.
  var packageName: String?
  var createdAtMs: Int64
  /// The user chose "Save as New Login": the app must not update an existing login instead.
  var saveAsNew: Bool = false

  init(
    id: String = "save:\(UUID().uuidString.lowercased())", title: String, username: String,
    password: String, domain: String?, packageName: String?,
    createdAtMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000), saveAsNew: Bool = false
  ) {
    self.id = id
    self.title = title
    self.username = username
    self.password = password
    self.domain = domain
    self.packageName = packageName
    self.createdAtMs = createdAtMs
    self.saveAsNew = saveAsNew
  }

  init?(map: [String: Any]) {
    let kind = map["kind"] as? String ?? "password"
    guard kind == "password" else { return nil }
    let password = map["password"] as? String ?? ""
    guard !password.isEmpty else { return nil }
    let domain = (map["domain"] as? String).flatMap { LisoAutoFillHost.normalize($0) }
    let pkg = (map["packageName"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
    self.init(
      id: map["id"] as? String ?? "",
      title: map["title"] as? String ?? "",
      username: map["username"] as? String ?? "",
      password: password,
      domain: domain,
      packageName: (pkg?.isEmpty ?? true) ? nil : pkg,
      createdAtMs: (map["createdAtMs"] as? NSNumber)?.int64Value ?? 0,
      saveAsNew: map["saveAsNew"] as? Bool ?? false
    )
  }

  var map: [String: Any] {
    var out: [String: Any] = [
      "kind": "password",
      "id": id,
      "title": title,
      "username": username,
      "password": password,
      "createdAtMs": createdAtMs,
    ]
    if let domain = domain { out["domain"] = domain }
    if let pkg = packageName { out["packageName"] = pkg }
    if saveAsNew { out["saveAsNew"] = true }
    return out
  }

  /// Same login as [other]: same website (or, without one, same app) and username.
  func sameLogin(as other: LisoPendingPasswordSave) -> Bool {
    domain == other.domain && packageName == other.packageName
      && LisoAutoFillHost.sameUser(username, other.username)
  }

  /// The login the app would update for this save: same username on exactly this website, or for
  /// an app save the same app (mirrors `AutofillController._findExistingLogin`).
  func matches(_ c: LisoAutoFillCredential) -> Bool {
    guard LisoAutoFillHost.sameUser(c.username, username) else { return false }
    if let domain = domain { return c.domains.contains(domain) }
    if let pkg = packageName { return c.appIds.contains(pkg) }
    return false
  }
}

enum LisoAutoFillStore {
  /// Logins the app synced from the vault.
  static func syncedCredentials() -> [LisoAutoFillCredential] {
    LisoAutoFillKeychain.readArray(account: LisoAutoFillKeychain.credentialsAccount).compactMap {
      obj in
      let id = obj["id"] as? String ?? ""
      guard !id.isEmpty else { return nil }
      return LisoAutoFillCredential(
        id: id,
        title: obj["title"] as? String ?? "",
        username: obj["username"] as? String ?? "",
        password: obj["password"] as? String ?? "",
        domains: ((obj["domains"] as? [String]) ?? []).compactMap { LisoAutoFillHost.normalize($0) },
        appIds: ((obj["packageNames"] as? [String]) ?? []).filter { !$0.isEmpty },
        updatedAtMs: (obj["updatedAtMs"] as? NSNumber)?.int64Value ?? 0,
        isPending: false
      )
    }
  }

  static func pendingPasswordSaves() -> [LisoPendingPasswordSave] {
    LisoAutoFillKeychain.readArray(account: LisoAutoFillKeychain.pendingSavesAccount).compactMap {
      LisoPendingPasswordSave(map: $0)
    }.filter { !$0.id.isEmpty }
  }

  /// Everything the extension can fill: synced logins, with queued saves applied on top so a
  /// login is usable (and up to date) before Liso imports it. A queued update replaces the
  /// password of the login it updates; a queued new login is its own entry.
  static func fillableCredentials() -> [LisoAutoFillCredential] {
    var creds = syncedCredentials()
    let pending = pendingPasswordSaves().sorted { $0.createdAtMs < $1.createdAtMs }
    for save in pending {
      if !save.saveAsNew, let idx = creds.firstIndex(where: { save.matches($0) }) {
        creds[idx].password = save.password
        if !creds[idx].isPending { creds[idx].hasPendingUpdate = true }
        continue
      }
      creds.append(
        LisoAutoFillCredential(
          id: save.id,
          title: save.title,
          username: save.username,
          password: save.password,
          domains: save.domain.map { [$0] } ?? [],
          appIds: save.packageName.map { [$0] } ?? [],
          updatedAtMs: save.createdAtMs,
          isPending: true
        ))
    }
    return creds
  }

  /// Queues a password save for the app. A newer save for the same login replaces an older
  /// queued one (unless either is a deliberate "Save as New Login").
  @discardableResult
  static func enqueue(_ save: LisoPendingPasswordSave) -> Bool {
    var entries = LisoAutoFillKeychain.readArray(account: LisoAutoFillKeychain.pendingSavesAccount)
    if !save.saveAsNew {
      entries.removeAll { entry in
        guard let old = LisoPendingPasswordSave(map: entry), !old.saveAsNew else { return false }
        return old.sameLogin(as: save)
      }
    }
    entries.append(save.map)
    return LisoAutoFillKeychain.writeArray(entries, account: LisoAutoFillKeychain.pendingSavesAccount)
  }

  // MARK: Generated-password drafts

  static let draftLifetimeMs: Int64 = 24 * 60 * 60 * 1000

  /// Keeps a generated password filled into a form (keyed by the form's session) until the form
  /// is submitted; drafts are never imported and expire after a day.
  @discardableResult
  static func saveDraft(_ save: LisoPendingPasswordSave, sessionID: String) -> Bool {
    var entries = liveDrafts().filter { ($0["sessionID"] as? String) != sessionID }
    var entry = save.map
    entry["sessionID"] = sessionID
    entries.append(entry)
    return LisoAutoFillKeychain.writeArray(entries, account: LisoAutoFillKeychain.saveDraftsAccount)
  }

  /// Removes and returns the draft for [sessionID]; also drops expired drafts.
  static func takeDraft(sessionID: String) -> LisoPendingPasswordSave? {
    let all = LisoAutoFillKeychain.readArray(account: LisoAutoFillKeychain.saveDraftsAccount)
    let live = liveDrafts(all)
    let match = live.first { ($0["sessionID"] as? String) == sessionID }
    let kept = live.filter { ($0["sessionID"] as? String) != sessionID }
    if kept.count != all.count {
      LisoAutoFillKeychain.writeArray(kept, account: LisoAutoFillKeychain.saveDraftsAccount)
    }
    return match.flatMap { LisoPendingPasswordSave(map: $0) }
  }

  private static func liveDrafts(_ all: [[String: Any]]? = nil) -> [[String: Any]] {
    let now = Int64(Date().timeIntervalSince1970 * 1000)
    return (all ?? LisoAutoFillKeychain.readArray(account: LisoAutoFillKeychain.saveDraftsAccount))
      .filter {
        let created = ($0["createdAtMs"] as? NSNumber)?.int64Value ?? 0
        return now - created < draftLifetimeMs && created <= now
      }
  }
}

// MARK: - ASCredentialIdentityStore

enum LisoAutoFillIdentities {
  /// Whether this process last saw the identity store match the Keychain. False after launch and
  /// whenever a sync was skipped because Liso was not enabled as an AutoFill provider.
  private static let lock = NSLock()
  private static var inSync = false

  static var isInSync: Bool {
    lock.lock()
    defer { lock.unlock() }
    return inSync
  }

  private static func setInSync(_ value: Bool) {
    lock.lock()
    inSync = value
    lock.unlock()
  }

  /// Call with the provider state the app just read: while Liso is off iOS may empty the store,
  /// so it is rebuilt when it is next seen on.
  static func noteState(enabled: Bool) {
    if enabled {
      if !isInSync { rebuild() }
    } else {
      setInSync(false)
    }
  }

  /// QuickType identities for [creds]: one per website, plus one per Apple App ID on 26.2+.
  /// Logins with no website or app get none (they stay reachable from the list).
  static func passwordIdentities(_ creds: [LisoAutoFillCredential]) -> [ASPasswordCredentialIdentity] {
    var out: [ASPasswordCredentialIdentity] = []
    for cred in creds where !cred.id.isEmpty && !cred.password.isEmpty {
      // QuickType shows `user`; a login without a username shows its title instead. The filled
      // credential still carries the real (empty) username.
      let user = cred.username.isEmpty ? cred.displayTitle : cred.username
      guard !user.isEmpty else { continue }
      for domain in Set(cred.domains) {
        let identity = ASPasswordCredentialIdentity(
          serviceIdentifier: ASCredentialServiceIdentifier(identifier: domain, type: .domain),
          user: user, recordIdentifier: cred.id)
        identity.rank = rank(cred)
        out.append(identity)
      }
      if #available(iOS 26.2, macOS 26.2, *) {
        for appId in Set(cred.appIds) where LisoAutoFillHost.isAppleAppId(appId) {
          let identity = ASPasswordCredentialIdentity(
            serviceIdentifier: ASCredentialServiceIdentifier(identifier: appId, type: .app),
            user: user, recordIdentifier: cred.id)
          identity.rank = rank(cred)
          out.append(identity)
        }
      }
    }
    return out
  }

  /// Recently changed logins first when several share a site.
  private static func rank(_ cred: LisoAutoFillCredential) -> Int {
    Int(clamping: max(cred.updatedAtMs, 0) / 1000)
  }

  @available(iOS 17.0, macOS 14.0, *)
  static func passkeyIdentities() -> [ASPasskeyCredentialIdentity] {
    LisoAutoFillKeychain.readArray(account: LisoAutoFillKeychain.passkeysAccount).compactMap { pk in
      let id = pk["id"] as? String ?? ""
      let rpId = (pk["rpId"] as? String ?? "").lowercased()
      guard !id.isEmpty, !rpId.isEmpty,
        let credId = LisoBase64Url.decode(pk["credentialId"] as? String ?? ""), !credId.isEmpty,
        let userHandle = LisoBase64Url.decode(pk["userHandle"] as? String ?? "")
      else { return nil }
      return ASPasskeyCredentialIdentity(
        relyingPartyIdentifier: rpId, userName: pk["userName"] as? String ?? "",
        credentialID: credId, userHandle: userHandle, recordIdentifier: id)
    }
  }

  /// Replaces the system's identities with what the Keychain holds now (synced logins, queued
  /// saves and passkeys). Skipped, and remembered as out of sync, while Liso is not enabled.
  static func rebuild(completion: ((Error?) -> Void)? = nil) {
    ASCredentialIdentityStore.shared.getState { state in
      guard state.isEnabled else {
        setInSync(false)
        completion?(nil)
        return
      }
      let passwords = passwordIdentities(LisoAutoFillStore.fillableCredentials())
      let done: (Bool, Error?) -> Void = { ok, err in
        setInSync(ok && err == nil)
        completion?(err)
      }
      if #available(iOS 17.0, macOS 14.0, *) {
        let all: [ASCredentialIdentity] = passwords + passkeyIdentities()
        ASCredentialIdentityStore.shared.replaceCredentialIdentities(all, completion: done)
      } else {
        ASCredentialIdentityStore.shared.replaceCredentialIdentities(
          with: passwords, completion: done)
      }
    }
  }

  static func removeAll(completion: (() -> Void)? = nil) {
    ASCredentialIdentityStore.shared.getState { state in
      guard state.isEnabled else {
        setInSync(false)
        completion?()
        return
      }
      ASCredentialIdentityStore.shared.removeAllCredentialIdentities { _, _ in
        setInSync(true)
        completion?()
      }
    }
  }
}

// MARK: - Base64url

enum LisoBase64Url {
  static func decode(_ raw: String) -> Data? {
    var s = raw.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
    while s.count % 4 != 0 { s.append("=") }
    return Data(base64Encoded: s)
  }

  static func encode(_ data: Data) -> String {
    data.base64EncodedString()
      .replacingOccurrences(of: "+", with: "-")
      .replacingOccurrences(of: "/", with: "_")
      .replacingOccurrences(of: "=", with: "")
  }
}
