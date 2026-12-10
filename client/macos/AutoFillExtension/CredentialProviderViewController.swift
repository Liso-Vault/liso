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

/// Native macOS AutoFill Credential Provider Extension (`ASCredentialProviderViewController`).
///
/// Fills logins and passkeys the Liso app synced to the shared Keychain (see
/// client/apple/AutoFillShared/LisoAutoFillStore.swift). macOS has no password-save API for
/// credential providers, so new passwords are saved from the Liso app or browser extension.
@available(macOS 11.0, *)
final class CredentialProviderViewController: ASCredentialProviderViewController,
  NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate
{
  private enum Row {
    case header(String)
    case password(LisoAutoFillCredential)
    case passkey(StoredMacPasskey)

    var isSelectable: Bool {
      if case .header = self { return false }
      return true
    }
  }

  private struct PasskeyListRequest {
    let rpId: String
    let clientDataHash: Data
    let allowedCredentials: [Data]
  }

  private var target = LisoAutoFillTarget(hosts: [])
  private var passkeyRequest: PasskeyListRequest?
  private var credentials: [LisoAutoFillCredential] = []
  private var passkeys: [StoredMacPasskey] = []
  private var rows: [Row] = []
  private var isAuthenticating = false

  private let searchField = NSSearchField()
  private let tableView = NSTableView()
  private let scrollView = NSScrollView()
  private let emptyLabel = NSTextField(wrappingLabelWithString: "")
  private let cancelButton = NSButton(title: "", target: nil, action: nil)

  override func loadView() {
    self.view = NSView(frame: NSRect(x: 0, y: 0, width: 420, height: 380))
  }

  override func viewDidLoad() {
    super.viewDidLoad()

    searchField.translatesAutoresizingMaskIntoConstraints = false
    searchField.placeholderString = LisoAutoFillText.searchPlaceholder
    searchField.delegate = self
    view.addSubview(searchField)

    let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("cred"))
    tableView.addTableColumn(column)
    tableView.headerView = nil
    tableView.style = .inset
    tableView.usesAutomaticRowHeights = true
    tableView.dataSource = self
    tableView.delegate = self
    tableView.target = self
    tableView.action = #selector(rowClicked)

    scrollView.translatesAutoresizingMaskIntoConstraints = false
    scrollView.documentView = tableView
    scrollView.hasVerticalScroller = true
    scrollView.drawsBackground = false
    view.addSubview(scrollView)

    emptyLabel.translatesAutoresizingMaskIntoConstraints = false
    emptyLabel.alignment = .center
    emptyLabel.textColor = .secondaryLabelColor
    emptyLabel.isHidden = true
    view.addSubview(emptyLabel)

    cancelButton.translatesAutoresizingMaskIntoConstraints = false
    cancelButton.title = LisoAutoFillText.cancel
    cancelButton.bezelStyle = .rounded
    cancelButton.keyEquivalent = "\u{1b}"
    cancelButton.target = self
    cancelButton.action = #selector(cancelTapped)
    view.addSubview(cancelButton)

    NSLayoutConstraint.activate([
      searchField.topAnchor.constraint(equalTo: view.topAnchor, constant: 12),
      searchField.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 12),
      searchField.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -12),

      scrollView.topAnchor.constraint(equalTo: searchField.bottomAnchor, constant: 8),
      scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      scrollView.bottomAnchor.constraint(equalTo: cancelButton.topAnchor, constant: -8),

      emptyLabel.centerYAnchor.constraint(equalTo: scrollView.centerYAnchor),
      emptyLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 24),
      emptyLabel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -24),

      cancelButton.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -12),
      cancelButton.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -12),
    ])
    reloadRows()
  }

  @objc private func cancelTapped() {
    cancel(.userCanceled)
  }

  private func cancel(_ code: ASExtensionError.Code, message: String? = nil) {
    var info: [String: Any] = [:]
    if let message = message { info[NSLocalizedDescriptionKey] = message }
    extensionContext.cancelRequest(
      withError: NSError(domain: ASExtensionErrorDomain, code: code.rawValue, userInfo: info))
  }

  // MARK: - Credential list

  override func prepareCredentialList(for serviceIdentifiers: [ASCredentialServiceIdentifier]) {
    showList(serviceIdentifiers: serviceIdentifiers, passkeyRequest: nil)
  }

  @available(macOS 14.0, *)
  override func prepareCredentialList(
    for serviceIdentifiers: [ASCredentialServiceIdentifier],
    requestParameters: ASPasskeyCredentialRequestParameters
  ) {
    let rpId = requestParameters.relyingPartyIdentifier
      .trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    var ids = serviceIdentifiers
    if !rpId.isEmpty {
      ids.append(ASCredentialServiceIdentifier(identifier: rpId, type: .domain))
    }
    showList(
      serviceIdentifiers: ids,
      passkeyRequest: PasskeyListRequest(
        rpId: rpId, clientDataHash: requestParameters.clientDataHash,
        allowedCredentials: requestParameters.allowedCredentials))
  }

  private func showList(
    serviceIdentifiers: [ASCredentialServiceIdentifier], passkeyRequest: PasskeyListRequest?
  ) {
    target = LisoAutoFillTarget(serviceIdentifiers: serviceIdentifiers)
    self.passkeyRequest = passkeyRequest
    credentials = LisoAutoFillStore.fillableCredentials()
    if let req = passkeyRequest, !req.rpId.isEmpty {
      let allowed = Set(req.allowedCredentials)
      passkeys = loadPasskeys().filter {
        $0.rpId == req.rpId && (allowed.isEmpty || allowed.contains($0.credentialId))
      }
    } else {
      passkeys = []
    }
    DispatchQueue.main.async { self.reloadRows() }
  }

  private func reloadRows() {
    guard isViewLoaded else { return }
    let q = searchField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    func matchesQuery(_ c: LisoAutoFillCredential) -> Bool {
      q.isEmpty || c.title.lowercased().contains(q) || c.username.lowercased().contains(q)
        || c.domains.contains(where: { $0.contains(q) })
        || c.appIds.contains(where: { $0.lowercased().contains(q) })
    }
    func byTitle(_ a: LisoAutoFillCredential, _ b: LisoAutoFillCredential) -> Bool {
      let order = a.displayTitle.localizedCaseInsensitiveCompare(b.displayTitle)
      if order != .orderedSame { return order == .orderedAscending }
      return a.username.localizedCaseInsensitiveCompare(b.username) == .orderedAscending
    }

    var suggested: [(LisoAutoFillCredential, LisoAutoFillMatch)] = []
    var others: [LisoAutoFillCredential] = []
    for c in credentials where matchesQuery(c) {
      if let m = c.match(target) { suggested.append((c, m)) } else { others.append(c) }
    }
    suggested.sort { a, b in a.1 != b.1 ? a.1 < b.1 : byTitle(a.0, b.0) }
    others.sort(by: byTitle)
    let keys = passkeys.filter {
      q.isEmpty || $0.userName.lowercased().contains(q) || $0.rpId.contains(q)
    }

    var out: [Row] = []
    if !keys.isEmpty {
      out.append(.header(LisoAutoFillText.sectionPasskeys))
      out.append(contentsOf: keys.map { .passkey($0) })
    }
    if !suggested.isEmpty {
      out.append(.header(LisoAutoFillText.sectionSuggested))
      out.append(contentsOf: suggested.map { .password($0.0) })
    }
    if !others.isEmpty {
      out.append(.header(out.isEmpty ? LisoAutoFillText.sectionAll : LisoAutoFillText.sectionOther))
      out.append(contentsOf: others.map { .password($0) })
    }
    rows = out
    emptyLabel.stringValue =
      credentials.isEmpty && passkeys.isEmpty
      ? LisoAutoFillText.emptyNoLogins : LisoAutoFillText.emptyNoResults
    emptyLabel.isHidden = !rows.isEmpty
    tableView.reloadData()
  }

  // MARK: - NSTableView

  func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

  func tableView(_ tableView: NSTableView, isGroupRow row: Int) -> Bool {
    !rows[row].isSelectable
  }

  func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
    rows[row].isSelectable
  }

  func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int)
    -> NSView?
  {
    switch rows[row] {
    case .header(let title):
      let label = NSTextField(labelWithString: title)
      label.font = .systemFont(ofSize: NSFont.smallSystemFontSize, weight: .semibold)
      label.textColor = .secondaryLabelColor
      return label
    case .password(let c):
      var detail = c.username.isEmpty ? LisoAutoFillText.noUsername : c.username
      if c.isPending || c.hasPendingUpdate { detail += " · " + LisoAutoFillText.pendingNote }
      return makeCell(title: c.displayTitle, detail: detail, symbol: "key.fill")
    case .passkey(let pk):
      return makeCell(
        title: pk.userName.isEmpty ? LisoAutoFillText.noUsername : pk.userName, detail: pk.rpId,
        symbol: "person.badge.key.fill")
    }
  }

  private func makeCell(title: String, detail: String, symbol: String) -> NSView {
    let cell = NSTableCellView()
    let titleLabel = NSTextField(labelWithString: title)
    titleLabel.font = .systemFont(ofSize: NSFont.systemFontSize, weight: .medium)
    titleLabel.lineBreakMode = .byTruncatingTail
    let detailLabel = NSTextField(labelWithString: detail)
    detailLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
    detailLabel.textColor = .secondaryLabelColor
    detailLabel.lineBreakMode = .byTruncatingTail
    let text = NSStackView(views: [titleLabel, detailLabel])
    text.orientation = .vertical
    text.alignment = .leading
    text.spacing = 2
    let icon = NSImageView()
    icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
    icon.contentTintColor = .secondaryLabelColor
    icon.setContentHuggingPriority(.required, for: .horizontal)
    let stack = NSStackView(views: [icon, text])
    stack.orientation = .horizontal
    stack.alignment = .centerY
    stack.spacing = 8
    stack.edgeInsets = NSEdgeInsets(top: 6, left: 4, bottom: 6, right: 4)
    stack.translatesAutoresizingMaskIntoConstraints = false
    cell.addSubview(stack)
    NSLayoutConstraint.activate([
      stack.leadingAnchor.constraint(equalTo: cell.leadingAnchor),
      stack.trailingAnchor.constraint(equalTo: cell.trailingAnchor),
      stack.topAnchor.constraint(equalTo: cell.topAnchor),
      stack.bottomAnchor.constraint(equalTo: cell.bottomAnchor),
    ])
    return cell
  }

  /// A click picks the row. Selection alone (arrow keys) never fills; Return does.
  @objc private func rowClicked() {
    let row = tableView.clickedRow
    guard row >= 0 else { return }
    activate(row: row)
  }

  private func activate(row: Int) {
    guard row >= 0, row < rows.count, rows[row].isSelectable else { return }
    let picked = rows[row]
    authenticate { [weak self] in
      guard let self = self else { return }
      switch picked {
      case .password(let c):
        self.extensionContext.completeRequest(
          withSelectedCredential: ASPasswordCredential(user: c.username, password: c.password),
          completionHandler: nil)
      case .passkey(let pk):
        guard #available(macOS 14.0, *), let req = self.passkeyRequest,
          let assertion = self.buildPasskeyAssertion(
            pk, clientDataHash: req.clientDataHash, userVerified: true)
        else {
          self.cancel(.failed)
          return
        }
        self.extensionContext.completeAssertionRequest(using: assertion, completionHandler: nil)
      case .header:
        break
      }
    }
  }

  // MARK: - Search field keys

  func controlTextDidChange(_ obj: Notification) {
    reloadRows()
  }

  func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
    switch selector {
    case #selector(NSResponder.moveDown(_:)):
      moveSelection(by: 1)
      return true
    case #selector(NSResponder.moveUp(_:)):
      moveSelection(by: -1)
      return true
    case #selector(NSResponder.insertNewline(_:)):
      let selected = tableView.selectedRow
      activate(row: selected >= 0 ? selected : (rows.firstIndex { $0.isSelectable } ?? -1))
      return true
    case #selector(NSResponder.cancelOperation(_:)):
      cancelTapped()
      return true
    default:
      return false
    }
  }

  private func moveSelection(by delta: Int) {
    guard !rows.isEmpty else { return }
    var i = tableView.selectedRow
    repeat {
      i += delta
    } while i >= 0 && i < rows.count && !rows[i].isSelectable
    guard i >= 0, i < rows.count else { return }
    tableView.selectRowIndexes(IndexSet(integer: i), byExtendingSelection: false)
    tableView.scrollRowToVisible(i)
  }

  // MARK: - Filling a chosen suggestion

  /// A QuickType suggestion the user tapped: fill it straight away. The system already guards
  /// these with its own AutoFill authentication (iOS: Settings → Face ID & Passcode → Password
  /// AutoFill; macOS: Touch ID for AutoFill), so asking here too would mean two prompts.
  /// Picking from Liso's list and passkeys still ask for Touch ID or the login password.
  /// A record that no longer exists (deleted, or a save Liso already imported) is reported so
  /// the system drops the suggestion.
  override func provideCredentialWithoutUserInteraction(
    for credentialIdentity: ASPasswordCredentialIdentity
  ) {
    guard let id = credentialIdentity.recordIdentifier, let cred = credential(withId: id) else {
      cancel(.credentialIdentityNotFound)
      return
    }
    extensionContext.completeRequest(
      withSelectedCredential: ASPasswordCredential(user: cred.username, password: cred.password),
      completionHandler: nil)
  }

  override func prepareInterfaceToProvideCredential(
    for credentialIdentity: ASPasswordCredentialIdentity
  ) {
    fillPassword(recordId: credentialIdentity.recordIdentifier)
  }

  @available(macOS 14.0, *)
  override func provideCredentialWithoutUserInteraction(for credentialRequest: ASCredentialRequest) {
    if let passkeyReq = credentialRequest as? ASPasskeyCredentialRequest {
      guard let identity = passkeyReq.credentialIdentity as? ASPasskeyCredentialIdentity,
        passkey(for: identity) != nil
      else {
        cancel(.credentialIdentityNotFound)
        return
      }
      // A passkey assertion claims user verification, so it is only made after Touch ID or the
      // login password.
      cancel(.userInteractionRequired)
      return
    }
    if let pwdReq = credentialRequest as? ASPasswordCredentialRequest,
      let pwdId = pwdReq.credentialIdentity as? ASPasswordCredentialIdentity
    {
      provideCredentialWithoutUserInteraction(for: pwdId)
      return
    }
    cancel(.userInteractionRequired)
  }

  @available(macOS 14.0, *)
  override func prepareInterfaceToProvideCredential(for credentialRequest: ASCredentialRequest) {
    if let passkeyReq = credentialRequest as? ASPasskeyCredentialRequest,
      let identity = passkeyReq.credentialIdentity as? ASPasskeyCredentialIdentity
    {
      guard let pk = passkey(for: identity) else {
        cancel(.credentialIdentityNotFound)
        return
      }
      authenticate(onFailure: { [weak self] in self?.cancel(.userCanceled) }) { [weak self] in
        guard let self = self,
          let assertion = self.buildPasskeyAssertion(
            pk, clientDataHash: passkeyReq.clientDataHash, userVerified: true)
        else {
          self?.cancel(.failed)
          return
        }
        self.extensionContext.completeAssertionRequest(using: assertion, completionHandler: nil)
      }
      return
    }
    if let pwdReq = credentialRequest as? ASPasswordCredentialRequest,
      let pwdId = pwdReq.credentialIdentity as? ASPasswordCredentialIdentity
    {
      fillPassword(recordId: pwdId.recordIdentifier)
      return
    }
    cancel(.failed)
  }

  private func fillPassword(recordId: String?) {
    guard let id = recordId, credential(withId: id) != nil else {
      cancel(.credentialIdentityNotFound)
      return
    }
    authenticate(onFailure: { [weak self] in self?.cancel(.userCanceled) }) { [weak self] in
      guard let self = self else { return }
      guard let cred = self.credential(withId: id) else {
        self.cancel(.credentialIdentityNotFound)
        return
      }
      self.extensionContext.completeRequest(
        withSelectedCredential: ASPasswordCredential(user: cred.username, password: cred.password),
        completionHandler: nil)
    }
  }

  private func credential(withId id: String) -> LisoAutoFillCredential? {
    LisoAutoFillStore.fillableCredentials().first { $0.id == id }
  }

  @available(macOS 14.0, *)
  private func passkey(for identity: ASPasskeyCredentialIdentity) -> StoredMacPasskey? {
    let rp = identity.relyingPartyIdentifier.lowercased()
    return loadPasskeys().first {
      ($0.id == identity.recordIdentifier || $0.credentialId == identity.credentialID)
        && $0.rpId == rp
    }
  }

  @available(macOS 14.0, *)
  private func buildPasskeyAssertion(
    _ pk: StoredMacPasskey,
    clientDataHash: Data,
    userVerified: Bool
  ) -> ASPasskeyAssertionCredential? {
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

  private func loadPasskeys() -> [StoredMacPasskey] {
    LisoAutoFillKeychain.readArray(account: LisoAutoFillKeychain.passkeysAccount).compactMap { obj in
      guard let id = obj["id"] as? String,
        let rpId = obj["rpId"] as? String,
        !rpId.isEmpty,
        let credId = LisoBase64Url.decode(obj["credentialId"] as? String ?? ""),
        !credId.isEmpty,
        let userHandle = LisoBase64Url.decode(obj["userHandle"] as? String ?? ""),
        let privKey = LisoBase64Url.decode(obj["privateKey"] as? String ?? ""),
        !privKey.isEmpty
      else { return nil }
      return StoredMacPasskey(
        id: id,
        rpId: rpId.lowercased(),
        userName: obj["userName"] as? String ?? "",
        userHandle: userHandle,
        credentialId: credId,
        privateKey: privKey,
        signCount: UInt32((obj["signCount"] as? NSNumber)?.uint32Value ?? 0)
      )
    }
  }

  // MARK: - Authentication

  /// Touch ID or the login password. Refuses on a Mac without a login password.
  private func authenticate(onFailure: (() -> Void)? = nil, _ success: @escaping () -> Void) {
    guard !isAuthenticating else { return }
    let ctx = LAContext()
    var err: NSError?
    guard ctx.canEvaluatePolicy(.deviceOwnerAuthentication, error: &err) else {
      cancel(.failed, message: LisoAutoFillText.passcodeRequired)
      return
    }
    isAuthenticating = true
    ctx.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: LisoAutoFillText.authReason) {
      ok, _ in
      DispatchQueue.main.async {
        self.isAuthenticating = false
        if ok {
          success()
        } else {
          self.tableView.deselectAll(nil)
          onFailure?()
        }
      }
    }
  }
}
