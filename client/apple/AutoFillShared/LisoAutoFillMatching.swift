// SPDX-License-Identifier: AGPL-3.0-only
//
// Which saved logins belong to the site or app asking for credentials. Same rule as the app
// (`DomainMatcher` in dart/liso_packs): the same host, or the same registrable domain (eTLD+1)
// from the Public Suffix List, so a login never matches across a public suffix such as
// `github.io` or `co.uk`. IP addresses only match themselves. Used by both AutoFill extensions;
// needs `public_suffix_list.txt` in the extension bundle.

import AuthenticationServices
import Foundation

enum LisoPublicSuffixList {
  private struct Rules {
    var normal = Set<String>()
    var wildcard = Set<String>()
    var exception = Set<String>()
  }

  private static let rules: Rules = {
    var r = Rules()
    guard let url = Bundle.main.url(forResource: "public_suffix_list", withExtension: "txt"),
      let text = try? String(contentsOf: url, encoding: .utf8)
    else { return r }
    text.enumerateLines { line, _ in
      let rule = line.trimmingCharacters(in: .whitespaces)
      if rule.isEmpty || rule.hasPrefix("//") { return }
      if rule.hasPrefix("!") {
        r.exception.insert(String(rule.dropFirst()))
      } else if rule.hasPrefix("*.") {
        r.wildcard.insert(String(rule.dropFirst(2)))
      } else {
        r.normal.insert(rule)
      }
    }
    return r
  }()

  /// True once the list loaded; without it only exact host matches are made.
  static var isLoaded: Bool { !rules.normal.isEmpty }

  static func isIpLiteral(_ host: String) -> Bool {
    if host.hasPrefix("[") || host.contains(":") { return true }
    guard let last = host.split(separator: ".").last else { return false }
    let s = String(last)
    if s.hasPrefix("0x") { return s.dropFirst(2).allSatisfy { $0.isHexDigit } }
    return !s.isEmpty && s.allSatisfy { $0.isASCII && $0.isNumber }
  }

  /// eTLD+1 of [host], or nil for an IP address, a public suffix itself, or a malformed host.
  static func registrableDomain(_ host: String) -> String? {
    var h = host.trimmingCharacters(in: .whitespaces).lowercased()
    while h.hasSuffix(".") { h.removeLast() }
    guard isLoaded, !h.isEmpty, !isIpLiteral(h) else { return nil }
    let labels = h.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
    guard !labels.contains(where: { $0.isEmpty }) else { return nil }
    let n = labels.count
    var suffixLength = 1
    var matchedException = false
    for i in 0..<n where rules.exception.contains(labels[i...].joined(separator: ".")) {
      suffixLength = n - i - 1
      matchedException = true
      break
    }
    if !matchedException {
      for i in 0..<n {
        let tail = labels[i...].joined(separator: ".")
        if rules.normal.contains(tail) { suffixLength = max(suffixLength, n - i) }
        if i > 0 && rules.wildcard.contains(tail) { suffixLength = max(suffixLength, n - i + 1) }
      }
    }
    guard n > suffixLength else { return nil }
    return labels[(n - suffixLength - 1)...].joined(separator: ".")
  }
}

/// What a request is for: website hosts (most specific first) and app ids.
struct LisoAutoFillTarget {
  var hosts: [String] = []
  var appIds: [String] = []

  init(serviceIdentifiers: [ASCredentialServiceIdentifier]) {
    for sid in serviceIdentifiers {
      if let app = LisoAutoFillHost.appId(of: sid) {
        if !appIds.contains(app) { appIds.append(app) }
      } else if let host = LisoAutoFillHost.host(of: sid), !hosts.contains(host) {
        hosts.append(host)
      }
    }
  }

  init(hosts: [String], appIds: [String] = []) {
    self.hosts = hosts
    self.appIds = appIds
  }

  var isEmpty: Bool { hosts.isEmpty && appIds.isEmpty }

  /// The main host to name in the UI.
  var primaryHost: String? { hosts.first }
}

enum LisoAutoFillMatch: Int, Comparable {
  /// Same host, or the same app.
  case exact = 0
  /// Same registrable domain (sibling or parent/child subdomain).
  case sameSite = 1

  static func < (a: LisoAutoFillMatch, b: LisoAutoFillMatch) -> Bool { a.rawValue < b.rawValue }

  /// How [domains]/[appIds] of a login relate to [target]; nil when unrelated.
  static func of(domains: [String], appIds: [String], target: LisoAutoFillTarget)
    -> LisoAutoFillMatch?
  {
    if appIds.contains(where: { target.appIds.contains($0) }) { return .exact }
    var best: LisoAutoFillMatch?
    for host in target.hosts {
      let hostSite = LisoPublicSuffixList.registrableDomain(host)
      for d in domains {
        if d == host { return .exact }
        if let site = hostSite, LisoPublicSuffixList.registrableDomain(d) == site {
          best = .sameSite
        }
      }
    }
    return best
  }
}

extension LisoAutoFillCredential {
  func match(_ target: LisoAutoFillTarget) -> LisoAutoFillMatch? {
    LisoAutoFillMatch.of(domains: domains, appIds: appIds, target: target)
  }
}
