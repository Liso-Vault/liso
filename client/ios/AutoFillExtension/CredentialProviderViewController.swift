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

/// Native iOS AutoFill Credential Provider Extension (`ASCredentialProviderViewController`).
///
/// Fills logins and passkeys the Liso app synced to the shared Keychain (see
/// client/apple/AutoFillShared/LisoAutoFillStore.swift), creates passkeys, and on iOS 26.2+
/// saves new or changed passwords for the app to import into the vault.
final class CredentialProviderViewController: ASCredentialProviderViewController,
  UITableViewDataSource, UITableViewDelegate, UISearchBarDelegate
{
  // Matches `LISO_AAGUID` in apps/extension/src/lib/webauthn.ts ("liso-passkey-v2\0").
  private static let lisoAaguid: [UInt8] = [
    0x6c, 0x69, 0x73, 0x6f, 0x2d, 0x70, 0x61, 0x73,
    0x73, 0x6b, 0x65, 0x79, 0x2d, 0x76, 0x32, 0x00,
  ]
  /// Liso's own account site: its passkeys and master password never go into the vault.
  private static let lisoSite = "lisovault.com"

  private enum Row {
    case password(LisoAutoFillCredential)
    case passkey(StoredAutoFillPasskey)
  }

  private struct Section {
    let title: String?
    let rows: [Row]
  }

  /// The list a passkey request (`prepareCredentialList(for:requestParameters:)`) asks for.
  private struct PasskeyListRequest {
    let rpId: String
    let clientDataHash: Data
    let allowedCredentials: [Data]
  }

  // List state.
  private var target = LisoAutoFillTarget(hosts: [])
  private var passkeyRequest: PasskeyListRequest?
  private var credentials: [LisoAutoFillCredential] = []
  private var passkeys: [StoredAutoFillPasskey] = []
  private var sections: [Section] = []
  private var searchText = ""
  private var isAuthenticating = false

  // Views.
  private let navBar = UINavigationBar()
  private let searchBar = UISearchBar()
  private let tableView = UITableView(frame: .zero, style: .insetGrouped)
  private let emptyLabel = UILabel()
  private let busyIndicator = UIActivityIndicatorView(style: .large)
  private let saveStack = UIStackView()
  private let saveTitleLabel = UILabel()
  private let saveMessageLabel = UILabel()

  private enum Mode {
    /// Picking a login or passkey.
    case list
    /// Working on a request with nothing to choose (authenticating, saving).
    case busy
    /// Asking whether a changed password should replace the saved one.
    case saveConfirm
  }

  private var mode: Mode = .busy {
    didSet { applyMode() }
  }

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = .systemGroupedBackground

    navBar.translatesAutoresizingMaskIntoConstraints = false
    let navItem = UINavigationItem(title: LisoAutoFillText.title)
    navItem.leftBarButtonItem = UIBarButtonItem(
      barButtonSystemItem: .cancel, target: self, action: #selector(cancelTapped))
    navBar.items = [navItem]
    view.addSubview(navBar)

    searchBar.translatesAutoresizingMaskIntoConstraints = false
    searchBar.placeholder = LisoAutoFillText.searchPlaceholder
    searchBar.searchBarStyle = .minimal
    searchBar.autocapitalizationType = .none
    searchBar.autocorrectionType = .no
    searchBar.delegate = self
    view.addSubview(searchBar)

    tableView.translatesAutoresizingMaskIntoConstraints = false
    tableView.dataSource = self
    tableView.delegate = self
    tableView.keyboardDismissMode = .onDrag
    view.addSubview(tableView)

    emptyLabel.translatesAutoresizingMaskIntoConstraints = false
    emptyLabel.textColor = .secondaryLabel
    emptyLabel.textAlignment = .center
    emptyLabel.numberOfLines = 0
    emptyLabel.isHidden = true
    view.addSubview(emptyLabel)

    busyIndicator.translatesAutoresizingMaskIntoConstraints = false
    busyIndicator.hidesWhenStopped = true
    view.addSubview(busyIndicator)

    buildSaveConfirmView()

    NSLayoutConstraint.activate([
      navBar.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
      navBar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      navBar.trailingAnchor.constraint(equalTo: view.trailingAnchor),

      searchBar.topAnchor.constraint(equalTo: navBar.bottomAnchor),
      searchBar.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 8),
      searchBar.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -8),

      tableView.topAnchor.constraint(equalTo: searchBar.bottomAnchor),
      tableView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      tableView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      tableView.bottomAnchor.constraint(equalTo: view.bottomAnchor),

      emptyLabel.centerYAnchor.constraint(equalTo: tableView.centerYAnchor),
      emptyLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 24),
      emptyLabel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -24),

      busyIndicator.centerXAnchor.constraint(equalTo: view.centerXAnchor),
      busyIndicator.centerYAnchor.constraint(equalTo: view.centerYAnchor),

      saveStack.topAnchor.constraint(equalTo: navBar.bottomAnchor, constant: 24),
      saveStack.leadingAnchor.constraint(
        equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 24),
      saveStack.trailingAnchor.constraint(
        equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -24),
    ])
    applyMode()
    reloadList()
  }

  private func buildSaveConfirmView() {
    saveStack.translatesAutoresizingMaskIntoConstraints = false
    saveStack.axis = .vertical
    saveStack.spacing = 12
    saveStack.alignment = .fill

    let icon = UIImageView(image: UIImage(systemName: "key.fill"))
    icon.tintColor = .systemBlue
    icon.contentMode = .scaleAspectFit
    icon.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 36, weight: .semibold)
    saveStack.addArrangedSubview(icon)

    saveTitleLabel.font = UIFont.preferredFont(forTextStyle: .title2).withTraits(.traitBold)
    saveTitleLabel.adjustsFontForContentSizeCategory = true
    saveTitleLabel.textAlignment = .center
    saveTitleLabel.numberOfLines = 0
    saveTitleLabel.text = LisoAutoFillText.updateTitle
    saveStack.addArrangedSubview(saveTitleLabel)

    saveMessageLabel.font = UIFont.preferredFont(forTextStyle: .body)
    saveMessageLabel.adjustsFontForContentSizeCategory = true
    saveMessageLabel.textColor = .secondaryLabel
    saveMessageLabel.textAlignment = .center
    saveMessageLabel.numberOfLines = 0
    saveStack.addArrangedSubview(saveMessageLabel)
    saveStack.setCustomSpacing(24, after: saveMessageLabel)

    saveStack.addArrangedSubview(
      makeButton(LisoAutoFillText.updateButton, filled: true, action: #selector(updateTapped)))
    saveStack.addArrangedSubview(
      makeButton(LisoAutoFillText.saveAsNewButton, filled: false, action: #selector(saveNewTapped)))
    saveStack.addArrangedSubview(
      makeButton(LisoAutoFillText.notNowButton, filled: false, action: #selector(cancelTapped)))
    view.addSubview(saveStack)
  }

  private func makeButton(_ title: String, filled: Bool, action: Selector) -> UIButton {
    var config: UIButton.Configuration = filled ? .filled() : .gray()
    config.title = title
    config.cornerStyle = .large
    config.buttonSize = .large
    let button = UIButton(configuration: config)
    button.addTarget(self, action: action, for: .touchUpInside)
    return button
  }

  private func applyMode() {
    guard isViewLoaded else { return }
    let list = mode == .list
    searchBar.isHidden = !list
    tableView.isHidden = !list
    emptyLabel.isHidden = !list || !sections.isEmpty
    saveStack.isHidden = mode != .saveConfirm
    if mode == .busy { busyIndicator.startAnimating() } else { busyIndicator.stopAnimating() }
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

  @available(iOS 17.0, *)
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
        $0.rpId.lowercased() == req.rpId && (allowed.isEmpty || allowed.contains($0.credentialId))
      }
    } else {
      passkeys = []
    }
    DispatchQueue.main.async {
      self.mode = .list
      self.reloadList()
    }
  }

  private func reloadList() {
    guard isViewLoaded else { return }
    let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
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

    var out: [Section] = []
    if !keys.isEmpty {
      out.append(Section(title: LisoAutoFillText.sectionPasskeys, rows: keys.map { .passkey($0) }))
    }
    if !suggested.isEmpty {
      out.append(
        Section(title: LisoAutoFillText.sectionSuggested, rows: suggested.map { .password($0.0) }))
    }
    if !others.isEmpty {
      let title = out.isEmpty ? LisoAutoFillText.sectionAll : LisoAutoFillText.sectionOther
      out.append(Section(title: title, rows: others.map { .password($0) }))
    }
    sections = out
    emptyLabel.text =
      credentials.isEmpty && passkeys.isEmpty
      ? LisoAutoFillText.emptyNoLogins : LisoAutoFillText.emptyNoResults
    emptyLabel.isHidden = mode != .list || !sections.isEmpty
    tableView.reloadData()
  }

  func searchBar(_ searchBar: UISearchBar, textDidChange searchText: String) {
    self.searchText = searchText
    reloadList()
  }

  func searchBarSearchButtonClicked(_ searchBar: UISearchBar) {
    searchBar.resignFirstResponder()
  }

  func numberOfSections(in tableView: UITableView) -> Int { sections.count }

  func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
    sections[section].title
  }

  func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
    sections[section].rows.count
  }

  func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
    let cell =
      tableView.dequeueReusableCell(withIdentifier: "cred")
      ?? UITableViewCell(style: .subtitle, reuseIdentifier: "cred")
    cell.detailTextLabel?.textColor = .secondaryLabel
    cell.detailTextLabel?.numberOfLines = 2
    switch sections[indexPath.section].rows[indexPath.row] {
    case .password(let c):
      cell.textLabel?.text = c.displayTitle
      var detail = c.username.isEmpty ? LisoAutoFillText.noUsername : c.username
      if c.isPending || c.hasPendingUpdate { detail += "\n" + LisoAutoFillText.pendingNote }
      cell.detailTextLabel?.text = detail
      cell.imageView?.image = UIImage(systemName: "key.fill")
    case .passkey(let pk):
      cell.textLabel?.text = pk.userName.isEmpty ? LisoAutoFillText.noUsername : pk.userName
      cell.detailTextLabel?.text = pk.rpId
      cell.imageView?.image = UIImage(systemName: "person.badge.key.fill")
    }
    cell.imageView?.tintColor = .secondaryLabel
    return cell
  }

  func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
    tableView.deselectRow(at: indexPath, animated: true)
    let row = sections[indexPath.section].rows[indexPath.row]
    authenticate { [weak self] in
      guard let self = self else { return }
      switch row {
      case .password(let c):
        self.extensionContext.completeRequest(
          withSelectedCredential: ASPasswordCredential(user: c.username, password: c.password),
          completionHandler: nil)
      case .passkey(let pk):
        guard #available(iOS 17.0, *), let req = self.passkeyRequest,
          let assertion = self.buildPasskeyAssertion(
            pk, clientDataHash: req.clientDataHash, userVerified: true)
        else {
          self.cancel(.failed)
          return
        }
        self.extensionContext.completeAssertionRequest(using: assertion, completionHandler: nil)
      }
    }
  }

  // MARK: - Filling a chosen QuickType suggestion

  /// A QuickType suggestion the user tapped: fill it straight away. The system already guards
  /// these with its own AutoFill authentication (iOS: Settings → Face ID & Passcode → Password
  /// AutoFill; macOS: Touch ID for AutoFill), so asking here too would mean two prompts.
  /// Picking from Liso's list and passkeys still ask for Face ID, Touch ID or the device passcode.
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
    mode = .busy
    fillPassword(recordId: credentialIdentity.recordIdentifier)
  }

  @available(iOS 17.0, *)
  override func provideCredentialWithoutUserInteraction(for credentialRequest: ASCredentialRequest) {
    if let passkeyReq = credentialRequest as? ASPasskeyCredentialRequest {
      guard let identity = passkeyReq.credentialIdentity as? ASPasskeyCredentialIdentity,
        passkey(for: identity) != nil
      else {
        cancel(.credentialIdentityNotFound)
        return
      }
      // A passkey assertion claims user verification, so it is only made after Face ID,
      // Touch ID or the passcode.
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

  @available(iOS 17.0, *)
  override func prepareInterfaceToProvideCredential(for credentialRequest: ASCredentialRequest) {
    mode = .busy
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
      // Read again after unlocking: a save may have changed the password meanwhile.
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

  @available(iOS 17.0, *)
  private func passkey(for identity: ASPasskeyCredentialIdentity) -> StoredAutoFillPasskey? {
    let rp = identity.relyingPartyIdentifier.lowercased()
    return loadPasskeys().first {
      ($0.id == identity.recordIdentifier || $0.credentialId == identity.credentialID)
        && $0.rpId.lowercased() == rp
    }
  }

  // MARK: - Saving passwords (iOS 26.2+)

  private enum SaveDecision {
    /// Nothing to save: the same password is already saved, or the save is not allowed.
    case nothing
    /// A login Liso does not have yet.
    case saveNew
    /// Would replace the password of [existing].
    case update(existing: LisoAutoFillCredential)
  }

  /// The request being confirmed in the save sheet.
  private var confirmingSave: LisoPendingPasswordSave?

  @available(iOS 26.2, *)
  override func performWithoutUserInteractionIfPossible(
    savePasswordRequest request: ASSavePasswordRequest
  ) {
    guard let save = makeSave(from: request) else {
      finishSave()
      return
    }
    switch request.event {
    case .generatedPasswordFilled:
      // The form is not submitted yet: keep the password as a draft for this form session and
      // wait for the follow-up save event.
      LisoAutoFillStore.saveDraft(save, sessionID: request.sessionID)
      finishSave()
    case .userInitiated:
      let merged = mergeDraft(into: save, sessionID: request.sessionID)
      switch decide(merged) {
      case .nothing: finishSave()
      case .saveNew, .update: persist(merged, asNew: false)
      }
    default:  // .formDidDisappear and future events: never overwrite a password silently.
      let merged = mergeDraft(into: save, sessionID: request.sessionID)
      switch decide(merged) {
      case .nothing: finishSave()
      case .saveNew: persist(merged, asNew: false)
      case .update:
        // Keep the merged draft so the confirmation sheet sees the same credential.
        LisoAutoFillStore.saveDraft(merged, sessionID: request.sessionID)
        cancel(.userInteractionRequired)
      }
    }
  }

  @available(iOS 26.2, *)
  override func prepareInterface(for savePasswordRequest: ASSavePasswordRequest) {
    mode = .busy
    guard let save = makeSave(from: savePasswordRequest) else {
      finishSave()
      return
    }
    if savePasswordRequest.event == .generatedPasswordFilled {
      LisoAutoFillStore.saveDraft(save, sessionID: savePasswordRequest.sessionID)
      finishSave()
      return
    }
    let merged = mergeDraft(into: save, sessionID: savePasswordRequest.sessionID)
    switch decide(merged) {
    case .nothing:
      finishSave()
    case .saveNew:
      persist(merged, asNew: false)
    case .update(let existing):
      if savePasswordRequest.event == .userInitiated {
        persist(merged, asNew: false)
        return
      }
      confirmingSave = merged
      let site = existing.domains.first(where: { merged.domain == $0 }) ?? merged.domain
        ?? (merged.title.isEmpty ? existing.displayTitle : merged.title)
      saveMessageLabel.text =
        merged.username.isEmpty
        ? LisoAutoFillText.updateMessageNoUser(site: site)
        : LisoAutoFillText.updateMessage(user: merged.username, site: site)
      DispatchQueue.main.async { self.mode = .saveConfirm }
    }
  }

  @objc private func updateTapped() {
    guard let save = confirmingSave else { return }
    confirmingSave = nil
    mode = .busy
    persist(save, asNew: false)
  }

  @objc private func saveNewTapped() {
    guard let save = confirmingSave else { return }
    confirmingSave = nil
    mode = .busy
    persist(save, asNew: true)
  }

  @available(iOS 26.2, *)
  private func makeSave(from request: ASSavePasswordRequest) -> LisoPendingPasswordSave? {
    let sid = request.serviceIdentifier
    let host = LisoAutoFillHost.host(of: sid)
    let appId = LisoAutoFillHost.appId(of: sid)
    guard host != nil || appId != nil else { return nil }
    // Never keep the Liso account password on the device or in the vault it unlocks.
    if let host = host, host == Self.lisoSite || host.hasSuffix(".\(Self.lisoSite)") {
      return nil
    }
    let requestTitle = request.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    let appName = sid.displayName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    let title = !requestTitle.isEmpty ? requestTitle : (appId != nil && !appName.isEmpty ? appName : (host ?? appId ?? ""))
    return LisoPendingPasswordSave(
      title: title,
      username: request.credential.user,
      password: request.credential.password,
      domain: host,
      packageName: host == nil ? appId : nil)
  }

  /// A follow-up event for a form that had a generated password filled in: the draft is used
  /// (and removed) and the follow-up's own values win where present.
  private func mergeDraft(into save: LisoPendingPasswordSave, sessionID: String)
    -> LisoPendingPasswordSave
  {
    guard let draft = LisoAutoFillStore.takeDraft(sessionID: sessionID) else { return save }
    var merged = save
    if merged.username.isEmpty { merged.username = draft.username }
    if merged.password.isEmpty { merged.password = draft.password }
    if merged.title.isEmpty { merged.title = draft.title }
    return merged
  }

  /// New vs update against what Liso can fill now (synced logins plus queued saves): exactly the
  /// same website (or app) and the same username, ignoring case.
  private func decide(_ save: LisoPendingPasswordSave) -> SaveDecision {
    if save.password.isEmpty { return .nothing }
    if let existing = LisoAutoFillStore.fillableCredentials().first(where: { save.matches($0) }) {
      return existing.password == save.password ? .nothing : .update(existing: existing)
    }
    return .saveNew
  }

  private func persist(_ save: LisoPendingPasswordSave, asNew: Bool) {
    var entry = save
    entry.saveAsNew = asNew
    guard LisoAutoFillStore.enqueue(entry) else {
      cancel(.failed)
      return
    }
    // The login is fillable right away: refresh QuickType before reporting success.
    LisoAutoFillIdentities.rebuild { _ in
      DispatchQueue.main.async { self.finishSave() }
    }
  }

  private func finishSave() {
    if #available(iOS 26.2, *) {
      extensionContext.completeSavePasswordRequest(completionHandler: nil)
    } else {
      cancel(.failed)
    }
  }

  // MARK: - Generating passwords (iOS 26.2+)

  @available(iOS 26.2, *)
  override func performWithoutUserInteraction(generatePasswordsRequest: ASGeneratePasswordsRequest) {
    let rules = LisoPasswordRules(
      generatePasswordsRequest.passwordFieldPasswordRules
        ?? generatePasswordsRequest.passwordRulesFromQuirks)
    var results: [ASGeneratedPassword] = []
    if let strong = LisoPasswordGenerator.generate(rules: rules, allowSymbols: true) {
      results.append(ASGeneratedPassword(kind: .strong, value: strong))
    }
    if let plain = LisoPasswordGenerator.generate(rules: rules, allowSymbols: false) {
      results.append(ASGeneratedPassword(kind: .alphanumeric, value: plain))
    }
    guard !results.isEmpty else {
      cancel(.failed)
      return
    }
    extensionContext.completeGeneratePasswordRequest(results: results, completionHandler: nil)
  }

  // MARK: - Passkey registration

  @available(iOS 17.0, *)
  override func prepareInterface(forPasskeyRegistration registrationRequest: ASCredentialRequest) {
    mode = .busy
    guard let passkeyReq = registrationRequest as? ASPasskeyCredentialRequest,
      let identity = passkeyReq.credentialIdentity as? ASPasskeyCredentialIdentity
    else {
      cancel(.failed)
      return
    }
    if identity.relyingPartyIdentifier
      .trimmingCharacters(in: .whitespacesAndNewlines)
      .lowercased() == Self.lisoSite
    {
      cancel(.failed)
      return
    }
    if !passkeyReq.supportedAlgorithms.isEmpty
      && !passkeyReq.supportedAlgorithms.contains(.ES256)
    {
      cancel(.failed)
      return
    }
    // WebAuthn excludeCredentials: the site already has one of these passkeys for this account.
    if #available(iOS 18.0, *), !passkeyReq.excludedCredentials.isNilOrEmpty {
      let rp = identity.relyingPartyIdentifier
        .trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
      let have = Set(loadPasskeys().filter { $0.rpId.lowercased() == rp }.map(\.credentialId))
      if passkeyReq.excludedCredentials?.contains(where: { have.contains($0.credentialID) }) == true {
        cancel(.matchedExcludedCredential)
        return
      }
    }
    authenticate(onFailure: { [weak self] in self?.cancel(.userCanceled) }) { [weak self] in
      guard let self = self else { return }
      guard let result = self.createPasskeyRegistration(
        for: identity, clientDataHash: passkeyReq.clientDataHash, userVerified: true)
      else {
        self.cancel(.failed)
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
      "userHandle": LisoBase64Url.encode(userHandle),
      "credentialId": LisoBase64Url.encode(credentialId),
      "privateKey": LisoBase64Url.encode(pkcs8Der),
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
      "userHandle": LisoBase64Url.encode(userHandle),
      "credentialId": LisoBase64Url.encode(credentialId),
      "privateKey": LisoBase64Url.encode(pkcs8Der),
      "algorithm": -7,
      "signCount": 0,
      "createdAtMs": Int64(Date().timeIntervalSince1970 * 1000),
    ]

    guard appendKeychainArray(pendingEntry, account: LisoAutoFillKeychain.pendingPasskeySavesAccount),
      appendKeychainArray(activeEntry, account: LisoAutoFillKeychain.passkeysAccount)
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
    _ pk: StoredAutoFillPasskey,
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

  private func loadPasskeys() -> [StoredAutoFillPasskey] {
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
      return StoredAutoFillPasskey(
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

  private func appendKeychainArray(_ entry: [String: Any], account: String) -> Bool {
    var existing = LisoAutoFillKeychain.readArray(account: account)
    existing.append(entry)
    return LisoAutoFillKeychain.writeArray(existing, account: account)
  }

  // MARK: - Authentication

  /// Face ID, Touch ID or the device passcode. Refuses outright on a device without a passcode:
  /// anyone holding it could otherwise fill passwords and use passkeys.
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
        if ok { success() } else { onFailure?() }
      }
    }
  }
}

private extension Optional where Wrapped: Collection {
  var isNilOrEmpty: Bool { self?.isEmpty ?? true }
}

private extension UIFont {
  func withTraits(_ traits: UIFontDescriptor.SymbolicTraits) -> UIFont {
    guard let descriptor = fontDescriptor.withSymbolicTraits(traits) else { return self }
    return UIFont(descriptor: descriptor, size: 0)
  }
}
