import AuthenticationServices
import CryptoKit
import LocalAuthentication
import Security
import UIKit

private struct StoredAutoFillPasskey {
  let id: String
  let rpId: String
  let userName: String
  let userHandle: Data
  let credentialId: Data
  let privateKey: Data
  let signCount: UInt32
}

private struct StoredAutoFillCredential {
  let id: String
  let title: String
  let username: String
  let password: String
  let domains: [String]
}

/// Native iOS AutoFill Credential Provider Extension (`ASCredentialProviderViewController`).
final class CredentialProviderViewController: ASCredentialProviderViewController,
  UITableViewDataSource, UITableViewDelegate, UISearchResultsUpdating
{
  private static let appGroup = "group.com.liso.app"
  private static let keychainService = "com.liso.app.autofill"
  private static let keychainAccount = "credentials_v1"
  private static let passkeyAccount = "passkeys_v1"
  private static let pendingPasskeyAccount = "pending_passkey_saves_v1"
  private static let defaultsKey = "liso_autofill_credentials_v1"
  // Matches `LISO_AAGUID` in apps/extension/src/lib/webauthn.ts ("liso-passkey-v2\0").
  private static let lisoAaguid: [UInt8] = [
    0x6c, 0x69, 0x73, 0x6f, 0x2d, 0x70, 0x61, 0x73,
    0x73, 0x6b, 0x65, 0x79, 0x2d, 0x76, 0x32, 0x00,
  ]

  private var allCredentials: [StoredAutoFillCredential] = []
  private var filteredCredentials: [StoredAutoFillCredential] = []
  private let tableView = UITableView(frame: .zero, style: .insetGrouped)
  private let searchController = UISearchController(searchResultsController: nil)
  private let emptyLabel = UILabel()

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = .systemGroupedBackground

    let navBar = UINavigationBar()
    navBar.translatesAutoresizingMaskIntoConstraints = false
    let navItem = UINavigationItem(title: "Liso AutoFill")
    navItem.leftBarButtonItem = UIBarButtonItem(
      barButtonSystemItem: .cancel, target: self, action: #selector(cancelTapped))
    navBar.items = [navItem]
    view.addSubview(navBar)

    let searchBar = searchController.searchBar
    searchBar.translatesAutoresizingMaskIntoConstraints = false
    searchBar.placeholder = "Search logins"
    searchController.searchResultsUpdater = self
    searchController.obscuresBackgroundDuringPresentation = false
    view.addSubview(searchBar)

    tableView.translatesAutoresizingMaskIntoConstraints = false
    tableView.dataSource = self
    tableView.delegate = self
    view.addSubview(tableView)

    emptyLabel.translatesAutoresizingMaskIntoConstraints = false
    emptyLabel.text = "No synced logins. Open Liso and unlock your vault to sync credentials."
    emptyLabel.textColor = .secondaryLabel
    emptyLabel.textAlignment = .center
    emptyLabel.numberOfLines = 0
    emptyLabel.isHidden = true
    view.addSubview(emptyLabel)

    NSLayoutConstraint.activate([
      navBar.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
      navBar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      navBar.trailingAnchor.constraint(equalTo: view.trailingAnchor),

      searchBar.topAnchor.constraint(equalTo: navBar.bottomAnchor),
      searchBar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      searchBar.trailingAnchor.constraint(equalTo: view.trailingAnchor),

      tableView.topAnchor.constraint(equalTo: searchBar.bottomAnchor),
      tableView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      tableView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      tableView.bottomAnchor.constraint(equalTo: view.bottomAnchor),

      emptyLabel.centerYAnchor.constraint(equalTo: tableView.centerYAnchor),
      emptyLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 24),
      emptyLabel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -24),
    ])
  }

  @objc private func cancelTapped() {
    extensionContext.cancelRequest(
      withError: NSError(
        domain: ASExtensionErrorDomain, code: ASExtensionError.userCanceled.rawValue))
  }

  // MARK: - ASCredentialProviderViewController

  override func prepareCredentialList(
    for serviceIdentifiers: [ASCredentialServiceIdentifier]
  ) {
    let loaded = loadCredentials()
    let domains = serviceIdentifiers.map { Self.extractDomain(from: $0) }
    let sorted = loaded.sorted { a, b in
      let aMatch = matchesAny(a.domains, targets: domains)
      let bMatch = matchesAny(b.domains, targets: domains)
      if aMatch != bMatch { return aMatch }
      return a.title.localizedCaseInsensitiveCompare(b.title) == .orderedAscending
    }
    allCredentials = sorted
    filteredCredentials = sorted
    DispatchQueue.main.async {
      self.emptyLabel.isHidden = !self.filteredCredentials.isEmpty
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

  @available(iOS 17.0, *)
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

  @available(iOS 17.0, *)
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

  @available(iOS 17.0, *)
  override func prepareInterface(forPasskeyRegistration registrationRequest: ASCredentialRequest) {
    guard let passkeyReq = registrationRequest as? ASPasskeyCredentialRequest,
      let identity = passkeyReq.credentialIdentity as? ASPasskeyCredentialIdentity
    else {
      cancelTapped()
      return
    }
    if identity.relyingPartyIdentifier
      .trimmingCharacters(in: .whitespacesAndNewlines)
      .lowercased() == "lisovault.com"
    {
      failRequest()
      return
    }
    if !passkeyReq.supportedAlgorithms.isEmpty
      && !passkeyReq.supportedAlgorithms.contains(.ES256)
    {
      failRequest()
      return
    }
    // WebAuthn excludeCredentials: the site already has one of these passkeys for this account.
    if #available(iOS 18.0, *), !passkeyReq.excludedCredentials.isNilOrEmpty {
      let rp = identity.relyingPartyIdentifier
        .trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
      let have = Set(loadPasskeys().filter { $0.rpId.lowercased() == rp }.map(\.credentialId))
      if passkeyReq.excludedCredentials?.contains(where: { have.contains($0.credentialID) }) == true {
        extensionContext.cancelRequest(
          withError: NSError(
            domain: ASExtensionErrorDomain,
            code: ASExtensionError.matchedExcludedCredential.rawValue))
        return
      }
    }
    authenticateThen { [weak self] ok, uv in
      guard let self = self else { return }
      guard ok else {
        self.cancelTapped()
        return
      }
      guard let result = self.createPasskeyRegistration(
        for: identity, clientDataHash: passkeyReq.clientDataHash, userVerified: uv)
      else {
        self.failRequest()
        return
      }
      ASCredentialIdentityStore.shared.saveCredentialIdentities([result.identity]) { _, _ in
        DispatchQueue.main.async {
          self.extensionContext.completeRegistrationRequest(
            using: result.credential, completionHandler: nil)
        }
      }
    }
  }

  private func failRequest() {
    extensionContext.cancelRequest(
      withError: NSError(
        domain: ASExtensionErrorDomain, code: ASExtensionError.failed.rawValue))
  }

  @available(iOS 17.0, *)
  private func createPasskeyRegistration(
    for identity: ASPasskeyCredentialIdentity,
    clientDataHash: Data,
    userVerified: Bool
  ) -> (credential: ASPasskeyRegistrationCredential, identity: ASPasskeyCredentialIdentity)? {
    let rpId = identity.relyingPartyIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)
      .lowercased()
    guard !rpId.isEmpty else { return nil }

    var credIdBytes = [UInt8](repeating: 0, count: 32)
    guard SecRandomCopyBytes(kSecRandomDefault, credIdBytes.count, &credIdBytes) == errSecSuccess
    else { return nil }
    let credentialId = Data(credIdBytes)

    let privKey = P256.Signing.PrivateKey()
    let rawPub = privKey.publicKey.rawRepresentation
    guard rawPub.count == 64 else { return nil }
    let xCoord = rawPub.prefix(32)
    let yCoord = rawPub.suffix(32)

    let cosePubKey = Self.buildCoseEc2P256PublicKey(x: xCoord, y: yCoord)

    var authData = Data(SHA256.hash(data: Data(rpId.utf8)))
    let flags: UInt8 = userVerified ? 0x5d : 0x59  // UP | (UV?) | BE | BS | AT
    authData.append(flags)
    authData.append(contentsOf: [0x00, 0x00, 0x00, 0x00])  // signCount = 0 (synced passkey)
    authData.append(contentsOf: Self.lisoAaguid)
    var credIdLenBE = UInt16(credentialId.count).bigEndian
    authData.append(Data(bytes: &credIdLenBE, count: 2))
    authData.append(credentialId)
    authData.append(cosePubKey)

    let attestationObject = Self.buildNoneAttestationObject(authData: authData)

    let recordId = "pending:\(UUID().uuidString.lowercased())"
    let userName = identity.userName
    let userHandle = identity.userHandle
    let pkcs8Der = privKey.derRepresentation

    let activeEntry: [String: Any] = [
      "id": recordId,
      "title": rpId,
      "rpId": rpId,
      "userName": userName,
      "userHandle": Self.encodeBase64Url(userHandle),
      "credentialId": Self.encodeBase64Url(credentialId),
      "privateKey": Self.encodeBase64Url(pkcs8Der),
      "algorithm": -7,
      "signCount": 0,
    ]
    let pendingEntry: [String: Any] = [
      "kind": "passkey",
      "id": recordId,
      "title": rpId,
      "rpId": rpId,
      "userName": userName,
      "username": userName,
      "domain": rpId,
      "userHandle": Self.encodeBase64Url(userHandle),
      "credentialId": Self.encodeBase64Url(credentialId),
      "privateKey": Self.encodeBase64Url(pkcs8Der),
      "algorithm": -7,
      "signCount": 0,
      "createdAtMs": Int64(Date().timeIntervalSince1970 * 1000),
    ]

    guard appendKeychainArray(pendingEntry, account: Self.pendingPasskeyAccount),
      appendKeychainArray(activeEntry, account: Self.passkeyAccount)
    else {
      return nil
    }

    let regCred = ASPasskeyRegistrationCredential(
      relyingParty: rpId,
      clientDataHash: clientDataHash,
      credentialID: credentialId,
      attestationObject: attestationObject
    )
    let newIdentity = ASPasskeyCredentialIdentity(
      relyingPartyIdentifier: rpId,
      userName: userName,
      credentialID: credentialId,
      userHandle: userHandle,
      recordIdentifier: recordId
    )
    return (credential: regCred, identity: newIdentity)
  }

  private static func buildCoseEc2P256PublicKey(x: Data, y: Data) -> Data {
    var out = Data()
    out.append(0xa5)  // CBOR map(5)
    out.append(contentsOf: [0x01, 0x02])  // 1 (kty): 2 (EC2)
    out.append(contentsOf: [0x03, 0x26])  // 3 (alg): -7 (ES256)
    out.append(contentsOf: [0x20, 0x01])  // -1 (crv): 1 (P-256)
    out.append(0x21)  // -2 (x)
    out.append(cborBytes(x))
    out.append(0x22)  // -3 (y)
    out.append(cborBytes(y))
    return out
  }

  private static func buildNoneAttestationObject(authData: Data) -> Data {
    var out = Data()
    out.append(0xa3)  // CBOR map(3)
    out.append(cborText("fmt"))
    out.append(cborText("none"))
    out.append(cborText("attStmt"))
    out.append(0xa0)  // empty map {}
    out.append(cborText("authData"))
    out.append(cborBytes(authData))
    return out
  }

  private static func cborText(_ text: String) -> Data {
    let utf8 = Data(text.utf8)
    return cborHeader(majorType: 3, length: utf8.count) + utf8
  }

  private static func cborBytes(_ bytes: Data) -> Data {
    return cborHeader(majorType: 2, length: bytes.count) + bytes
  }

  private static func cborHeader(majorType: UInt8, length: Int) -> Data {
    let prefix = majorType << 5
    if length < 24 {
      return Data([prefix | UInt8(length)])
    } else if length < 256 {
      return Data([prefix | 24, UInt8(length)])
    } else {
      var lenBE = UInt16(length).bigEndian
      var out = Data([prefix | 25])
      out.append(Data(bytes: &lenBE, count: 2))
      return out
    }
  }

  @available(iOS 17.0, *)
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

  private func loadPasskeys() -> [StoredAutoFillPasskey] {
    guard let data = readKeychain(account: Self.passkeyAccount),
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
      return StoredAutoFillPasskey(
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

  private func appendKeychainArray(_ entry: [String: Any], account: String) -> Bool {
    var existing: [[String: Any]] = []
    if let data = readKeychain(account: account),
      let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]]
    {
      existing = arr
    }
    existing.append(entry)
    guard let encoded = try? JSONSerialization.data(withJSONObject: existing, options: []) else {
      return false
    }
    return writeKeychain(encoded, account: account)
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

  private static func decodeBase64Url(_ raw: String) -> Data? {
    var s = raw.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
    while s.count % 4 != 0 { s.append("=") }
    return Data(base64Encoded: s)
  }

  private static func encodeBase64Url(_ data: Data) -> String {
    data.base64EncodedString()
      .replacingOccurrences(of: "+", with: "-")
      .replacingOccurrences(of: "/", with: "_")
      .replacingOccurrences(of: "=", with: "")
  }

  // MARK: - UITableViewDataSource / Delegate

  func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
    filteredCredentials.count
  }

  func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
    let cell =
      tableView.dequeueReusableCell(withIdentifier: "cred")
      ?? UITableViewCell(style: .subtitle, reuseIdentifier: "cred")
    let cred = filteredCredentials[indexPath.row]
    cell.textLabel?.text = cred.title.isEmpty ? cred.username : cred.title
    cell.detailTextLabel?.text = cred.username
    cell.detailTextLabel?.textColor = .secondaryLabel
    return cell
  }

  func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
    tableView.deselectRow(at: indexPath, animated: true)
    let cred = filteredCredentials[indexPath.row]
    authenticateThen { [weak self] ok, _ in
      guard let self = self else { return }
      guard ok else { return }
      let passwordCred = ASPasswordCredential(user: cred.username, password: cred.password)
      self.extensionContext.completeRequest(
        withSelectedCredential: passwordCred, completionHandler: nil)
    }
  }

  // MARK: - Search

  func updateSearchResults(for searchController: UISearchController) {
    let q = (searchController.searchBar.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
      .lowercased()
    if q.isEmpty {
      filteredCredentials = allCredentials
    } else {
      filteredCredentials = allCredentials.filter {
        $0.title.lowercased().contains(q)
          || $0.username.lowercased().contains(q)
          || $0.domains.contains(where: { $0.contains(q) })
      }
    }
    emptyLabel.isHidden = !filteredCredentials.isEmpty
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

  private func loadCredentials() -> [StoredAutoFillCredential] {
    guard let data = readKeychain(account: Self.keychainAccount),
      let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]]
    else {
      return []
    }
    return arr.map { obj in
      StoredAutoFillCredential(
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

private extension Optional where Wrapped: Collection {
  var isNilOrEmpty: Bool { self?.isEmpty ?? true }
}
