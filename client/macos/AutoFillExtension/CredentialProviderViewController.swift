import AuthenticationServices
import Cocoa
import CryptoKit
import LocalAuthentication
import Security

private struct StoredMacPasskey {
  let id: String
  let rpId: String
  let userName: String
  let userHandle: Data
  let credentialId: Data
  let privateKey: Data
  let signCount: UInt32
}

private struct StoredMacCredential {
  let id: String
  let title: String
  let username: String
  let password: String
  let domains: [String]
}

/// Native macOS AutoFill Credential Provider Extension (`ASCredentialProviderViewController`).
@available(macOS 11.0, *)
final class CredentialProviderViewController: ASCredentialProviderViewController,
  NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate
{
  private static let keychainService = "com.liso.app.autofill"
  private static let keychainAccount = "credentials_v1"

  private var allCredentials: [StoredMacCredential] = []
  private var filteredCredentials: [StoredMacCredential] = []

  private let searchField = NSSearchField()
  private let tableView = NSTableView()
  private let scrollView = NSScrollView()
  private let cancelButton = NSButton(title: "Cancel", target: nil, action: nil)

  override func loadView() {
    self.view = NSView(frame: NSRect(x: 0, y: 0, width: 380, height: 340))
  }

  override func viewDidLoad() {
    super.viewDidLoad()

    searchField.translatesAutoresizingMaskIntoConstraints = false
    searchField.placeholderString = "Search Liso logins"
    searchField.delegate = self
    view.addSubview(searchField)

    let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("cred"))
    column.title = "Logins"
    tableView.addTableColumn(column)
    tableView.headerView = nil
    tableView.rowHeight = 44
    tableView.dataSource = self
    tableView.delegate = self
    tableView.target = self
    tableView.doubleAction = #selector(rowActivated)

    scrollView.translatesAutoresizingMaskIntoConstraints = false
    scrollView.documentView = tableView
    scrollView.hasVerticalScroller = true
    view.addSubview(scrollView)

    cancelButton.translatesAutoresizingMaskIntoConstraints = false
    cancelButton.target = self
    cancelButton.action = #selector(cancelTapped)
    view.addSubview(cancelButton)

    NSLayoutConstraint.activate([
      searchField.topAnchor.constraint(equalTo: view.topAnchor, constant: 12),
      searchField.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 12),
      searchField.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -12),

      scrollView.topAnchor.constraint(equalTo: searchField.bottomAnchor, constant: 8),
      scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 12),
      scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -12),
      scrollView.bottomAnchor.constraint(equalTo: cancelButton.topAnchor, constant: -8),

      cancelButton.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -12),
      cancelButton.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -12),
    ])
  }

  @objc private func cancelTapped() {
    extensionContext.cancelRequest(
      withError: NSError(
        domain: ASExtensionErrorDomain, code: ASExtensionError.userCanceled.rawValue))
  }

  @objc private func rowActivated() {
    let row = tableView.selectedRow
    guard row >= 0 && row < filteredCredentials.count else { return }
    let cred = filteredCredentials[row]
    authenticateThen { [weak self] ok, _ in
      guard let self = self, ok else { return }
      let passwordCred = ASPasswordCredential(user: cred.username, password: cred.password)
      self.extensionContext.completeRequest(
        withSelectedCredential: passwordCred, completionHandler: nil)
    }
  }

  // MARK: - ASCredentialProviderViewController

  override func prepareCredentialList(for serviceIdentifiers: [ASCredentialServiceIdentifier]) {
    let loaded = loadCredentials()
    let domains = serviceIdentifiers.map { Self.extractDomain(from: $0) }
    allCredentials = loaded.sorted { a, b in
      let aMatch = matchesAny(a.domains, targets: domains)
      let bMatch = matchesAny(b.domains, targets: domains)
      if aMatch != bMatch { return aMatch }
      return a.title.localizedCaseInsensitiveCompare(b.title) == .orderedAscending
    }
    filteredCredentials = allCredentials
    DispatchQueue.main.async {
      self.tableView.reloadData()
    }
  }

  private static func extractDomain(from serviceId: ASCredentialServiceIdentifier) -> String {
    let raw: String
    if serviceId.type == .URL, let host = URL(string: serviceId.identifier)?.host, !host.isEmpty {
      raw = host
    } else {
      raw = serviceId.identifier
    }
    let lowered = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    return lowered.hasPrefix("www.") ? String(lowered.dropFirst(4)) : lowered
  }

  override func provideCredentialWithoutUserInteraction(
    for credentialIdentity: ASPasswordCredentialIdentity
  ) {
    guard let id = credentialIdentity.recordIdentifier,
      let cred = loadCredentials().first(where: { $0.id == id })
    else {
      extensionContext.cancelRequest(
        withError: NSError(
          domain: ASExtensionErrorDomain, code: ASExtensionError.userInteractionRequired.rawValue))
      return
    }
    let passwordCred = ASPasswordCredential(user: cred.username, password: cred.password)
    extensionContext.completeRequest(withSelectedCredential: passwordCred, completionHandler: nil)
  }

  override func prepareInterfaceToProvideCredential(
    for credentialIdentity: ASPasswordCredentialIdentity
  ) {
    authenticateThen { [weak self] ok, _ in
      guard let self = self else { return }
      guard ok,
        let id = credentialIdentity.recordIdentifier,
        let cred = self.loadCredentials().first(where: { $0.id == id })
      else {
        self.cancelTapped()
        return
      }
      let passwordCred = ASPasswordCredential(user: cred.username, password: cred.password)
      self.extensionContext.completeRequest(
        withSelectedCredential: passwordCred, completionHandler: nil)
    }
  }

  @available(macOS 14.0, *)
  override func provideCredentialWithoutUserInteraction(for credentialRequest: ASCredentialRequest) {
    if let passkeyReq = credentialRequest as? ASPasskeyCredentialRequest {
      guard let identity = passkeyReq.credentialIdentity as? ASPasskeyCredentialIdentity,
        let assertion = buildPasskeyAssertion(
          for: identity, clientDataHash: passkeyReq.clientDataHash, userVerified: true)
      else {
        extensionContext.cancelRequest(
          withError: NSError(
            domain: ASExtensionErrorDomain,
            code: ASExtensionError.userInteractionRequired.rawValue))
        return
      }
      extensionContext.completeAssertionRequest(using: assertion, completionHandler: nil)
      return
    }
    if let pwdReq = credentialRequest as? ASPasswordCredentialRequest,
      let pwdId = pwdReq.credentialIdentity as? ASPasswordCredentialIdentity
    {
      provideCredentialWithoutUserInteraction(for: pwdId)
      return
    }
    extensionContext.cancelRequest(
      withError: NSError(
        domain: ASExtensionErrorDomain, code: ASExtensionError.userInteractionRequired.rawValue))
  }

  @available(macOS 14.0, *)
  override func prepareInterfaceToProvideCredential(for credentialRequest: ASCredentialRequest) {
    if let passkeyReq = credentialRequest as? ASPasskeyCredentialRequest,
      let identity = passkeyReq.credentialIdentity as? ASPasskeyCredentialIdentity
    {
      authenticateThen { [weak self] ok, uv in
        guard let self = self, ok,
          let assertion = self.buildPasskeyAssertion(
            for: identity, clientDataHash: passkeyReq.clientDataHash, userVerified: uv)
        else {
          self?.cancelTapped()
          return
        }
        self.extensionContext.completeAssertionRequest(using: assertion, completionHandler: nil)
      }
      return
    }
    if let pwdReq = credentialRequest as? ASPasswordCredentialRequest,
      let pwdId = pwdReq.credentialIdentity as? ASPasswordCredentialIdentity
    {
      prepareInterfaceToProvideCredential(for: pwdId)
      return
    }
    cancelTapped()
  }

  @available(macOS 14.0, *)
  private func buildPasskeyAssertion(
    for identity: ASPasskeyCredentialIdentity,
    clientDataHash: Data,
    userVerified: Bool
  ) -> ASPasskeyAssertionCredential? {
    let passkeys = loadPasskeys()
    guard
      let pk = passkeys.first(where: {
        ($0.id == identity.recordIdentifier) || ($0.credentialId == identity.credentialID)
      })
    else { return nil }
    guard identity.relyingPartyIdentifier.lowercased() == pk.rpId.lowercased() else { return nil }
    let privKey: P256.Signing.PrivateKey
    if let rawKey = try? P256.Signing.PrivateKey(rawRepresentation: pk.privateKey) {
      privKey = rawKey
    } else if let derKey = try? P256.Signing.PrivateKey(derRepresentation: pk.privateKey) {
      privKey = derKey
    } else {
      return nil
    }
    var authData = Data(SHA256.hash(data: Data(pk.rpId.utf8)))
    let flags: UInt8 = userVerified ? 0x1d : 0x19  // UP | (UV?) | BE | BS
    authData.append(flags)
    authData.append(contentsOf: [0x00, 0x00, 0x00, 0x00])  // signCount = 0 (synced passkey)
    var toSign = Data(authData)
    toSign.append(clientDataHash)
    guard let sig = try? privKey.signature(for: toSign).derRepresentation else { return nil }
    return ASPasskeyAssertionCredential(
      userHandle: pk.userHandle,
      relyingParty: pk.rpId,
      signature: sig,
      clientDataHash: clientDataHash,
      authenticatorData: authData,
      credentialID: pk.credentialId
    )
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
      kSecUseDataProtectionKeychain as String: true,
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
      kSecUseDataProtectionKeychain as String: true,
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

  private func loadPasskeys() -> [StoredMacPasskey] {
    guard let data = readKeychain(account: "passkeys_v1"),
      let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]]
    else { return [] }
    return arr.compactMap { obj in
      guard let id = obj["id"] as? String,
        let rpId = obj["rpId"] as? String,
        !rpId.isEmpty,
        let credId = Self.decodeBase64Url(obj["credentialId"] as? String ?? ""),
        !credId.isEmpty,
        let userHandle = Self.decodeBase64Url(obj["userHandle"] as? String ?? ""),
        let privKey = Self.decodeBase64Url(obj["privateKey"] as? String ?? ""),
        !privKey.isEmpty
      else { return nil }
      return StoredMacPasskey(
        id: id,
        rpId: rpId,
        userName: obj["userName"] as? String ?? "",
        userHandle: userHandle,
        credentialId: credId,
        privateKey: privKey,
        signCount: UInt32((obj["signCount"] as? NSNumber)?.uint32Value ?? 0)
      )
    }
  }

  private static func decodeBase64Url(_ raw: String) -> Data? {
    var s = raw.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
    while s.count % 4 != 0 { s.append("=") }
    return Data(base64Encoded: s)
  }

  // MARK: - NSTableView

  func numberOfRows(in tableView: NSTableView) -> Int {
    filteredCredentials.count
  }

  func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int)
    -> NSView?
  {
    let cred = filteredCredentials[row]
    let cell = NSTableCellView()
    let label = NSTextField(
      labelWithString: "\(cred.title.isEmpty ? cred.username : cred.title)\n\(cred.username)")
    label.translatesAutoresizingMaskIntoConstraints = false
    label.maximumNumberOfLines = 2
    cell.addSubview(label)
    NSLayoutConstraint.activate([
      label.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 6),
      label.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -6),
      label.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
    ])
    return cell
  }

  func tableViewSelectionDidChange(_ notification: Notification) {
    rowActivated()
  }

  // MARK: - Search

  func controlTextDidChange(_ obj: Notification) {
    let q = searchField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    if q.isEmpty {
      filteredCredentials = allCredentials
    } else {
      filteredCredentials = allCredentials.filter {
        $0.title.lowercased().contains(q)
          || $0.username.lowercased().contains(q)
          || $0.domains.contains(where: { $0.contains(q) })
      }
    }
    tableView.reloadData()
  }

  // MARK: - Helpers

  private func authenticateThen(_ completion: @escaping (_ ok: Bool, _ userVerified: Bool) -> Void) {
    let ctx = LAContext()
    var err: NSError?
    if ctx.canEvaluatePolicy(.deviceOwnerAuthentication, error: &err) {
      ctx.evaluatePolicy(
        .deviceOwnerAuthentication, localizedReason: "Unlock Liso AutoFill"
      ) { success, _ in
        DispatchQueue.main.async { completion(success, success) }
      }
    } else {
      // No passcode / login password: anyone holding the device could fill passwords or use
      // passkeys, so refuse instead of skipping verification.
      extensionContext.cancelRequest(
        withError: NSError(
          domain: ASExtensionErrorDomain, code: ASExtensionError.failed.rawValue,
          userInfo: [
            NSLocalizedDescriptionKey:
              "Set a device passcode to use Liso passwords and passkeys"
          ]))
    }
  }

  private func loadCredentials() -> [StoredMacCredential] {
    guard let data = readKeychain(account: Self.keychainAccount),
      let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]]
    else {
      return []
    }
    return arr.map { obj in
      StoredMacCredential(
        id: obj["id"] as? String ?? "",
        title: obj["title"] as? String ?? "",
        username: obj["username"] as? String ?? "",
        password: obj["password"] as? String ?? "",
        domains: (obj["domains"] as? [String]) ?? []
      )
    }
  }

  private func matchesAny(_ domains: [String], targets: [String]) -> Bool {
    for t in targets {
      for d in domains {
        if d == t || t.hasSuffix(".\(d)") || d.hasSuffix(".\(t)") {
          return true
        }
      }
    }
    return false
  }
}
