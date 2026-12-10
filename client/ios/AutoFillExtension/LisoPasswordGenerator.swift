// SPDX-License-Identifier: AGPL-3.0-only
//
// Passwords for iOS 26.2 `ASGeneratePasswordsRequest`, honoring the site's `passwordrules`
// (https://developer.apple.com/password-rules/): required, allowed, max-consecutive, minlength
// and maxlength. Randomness comes from SecRandomCopyBytes only.

import Foundation
import Security

struct LisoPasswordRules {
  /// Each set needs at least one character in the password.
  var required: [Set<Character>] = []
  /// Characters that may appear (the union of `allowed` and `required`); nil means any.
  var allowed: Set<Character>?
  var maxConsecutive: Int?
  var minLength: Int?
  var maxLength: Int?

  static let upper = Set("ABCDEFGHIJKLMNOPQRSTUVWXYZ")
  static let lower = Set("abcdefghijklmnopqrstuvwxyz")
  static let digit = Set("0123456789")
  /// Apple's `special` class without the space.
  static let special = Set("-~!@#$%^&*_+=`|(){}[:;\"'<>,.?]/")
  static let asciiPrintable = upper.union(lower).union(digit).union(special)

  init(_ raw: String?) {
    guard let raw = raw, !raw.isEmpty else { return }
    var allowedUnion = Set<Character>()
    var sawAllowed = false
    for part in raw.split(separator: ";") {
      let pieces = part.split(separator: ":", maxSplits: 1).map {
        $0.trimmingCharacters(in: .whitespaces)
      }
      guard pieces.count == 2 else { continue }
      let name = pieces[0].lowercased()
      let value = pieces[1]
      switch name {
      case "required":
        let set = Self.parseClasses(value)
        if !set.isEmpty {
          required.append(set)
          allowedUnion.formUnion(set)
        }
      case "allowed":
        sawAllowed = true
        allowedUnion.formUnion(Self.parseClasses(value))
      case "max-consecutive":
        if let n = Int(value), n > 0 { maxConsecutive = min(maxConsecutive ?? n, n) }
      case "minlength":
        if let n = Int(value), n >= 0 { minLength = max(minLength ?? n, n) }
      case "maxlength":
        if let n = Int(value), n > 0 { maxLength = min(maxLength ?? n, n) }
      default:
        continue
      }
    }
    if sawAllowed || !required.isEmpty { allowed = allowedUnion }
  }

  /// Parses `upper, digit, [-_.]` into the characters it names.
  private static func parseClasses(_ value: String) -> Set<Character> {
    var out = Set<Character>()
    var rest = Substring(value)
    while !rest.isEmpty {
      rest = rest.drop(while: { $0 == " " || $0 == "," })
      if rest.isEmpty { break }
      if rest.first == "[" {
        // A custom class: `]` may come first inside the brackets.
        var body = rest.dropFirst()
        var chars: [Character] = []
        if body.first == "]" {
          chars.append("]")
          body = body.dropFirst()
        }
        guard let close = body.firstIndex(of: "]") else { break }
        chars.append(contentsOf: body[..<close])
        out.formUnion(chars.filter { asciiPrintable.contains($0) })
        rest = body[body.index(after: close)...]
      } else {
        let end = rest.firstIndex(of: ",") ?? rest.endIndex
        switch rest[..<end].trimmingCharacters(in: .whitespaces).lowercased() {
        case "upper": out.formUnion(upper)
        case "lower": out.formUnion(lower)
        case "digit": out.formUnion(digit)
        case "special": out.formUnion(special)
        case "ascii-printable", "unicode": out.formUnion(asciiPrintable)
        default: break
        }
        rest = rest[end...]
      }
    }
    return out
  }
}

enum LisoPasswordGenerator {
  static let defaultLength = 20

  /// A password that satisfies [rules], or nil when that is impossible (for example a rule that
  /// requires a symbol when [allowSymbols] is false).
  static func generate(rules: LisoPasswordRules, allowSymbols: Bool) -> String? {
    var pool = rules.allowed ?? LisoPasswordRules.asciiPrintable
    let alphanumeric = LisoPasswordRules.upper.union(LisoPasswordRules.lower)
      .union(LisoPasswordRules.digit)
    if !allowSymbols { pool.formIntersection(alphanumeric) }
    var required = rules.required.map { $0.intersection(pool) }
    if required.contains(where: { $0.isEmpty }) { return nil }
    if rules.required.isEmpty {
      // No rules: mix every kind the pool offers.
      required = [LisoPasswordRules.upper, LisoPasswordRules.lower, LisoPasswordRules.digit]
        .map { $0.intersection(pool) }
      if allowSymbols { required.append(LisoPasswordRules.special.intersection(pool)) }
      required.removeAll { $0.isEmpty }
    }
    guard !pool.isEmpty else { return nil }

    var length = max(defaultLength, rules.minLength ?? 0)
    if let maxLength = rules.maxLength { length = min(length, maxLength) }
    length = min(length, 128)
    guard length >= max(required.count, 1) else { return nil }

    let poolChars = Array(pool)
    for _ in 0..<200 {
      var chars: [Character] = []
      for set in required {
        guard let c = randomElement(Array(set)) else { return nil }
        chars.append(c)
      }
      while chars.count < length {
        guard let c = randomElement(poolChars) else { return nil }
        chars.append(c)
      }
      guard shuffle(&chars) else { return nil }
      if let maxRun = rules.maxConsecutive, longestRun(chars) > maxRun { continue }
      return String(chars)
    }
    return nil
  }

  private static func longestRun(_ chars: [Character]) -> Int {
    var best = 0
    var run = 0
    var last: Character?
    for c in chars {
      run = (c == last) ? run + 1 : 1
      last = c
      best = max(best, run)
    }
    return best
  }

  /// Uniform index in 0..<upperBound by rejection sampling over secure random bytes.
  private static func randomIndex(_ upperBound: Int) -> Int? {
    guard upperBound > 0 else { return nil }
    let bound = UInt32(upperBound)
    let limit = UInt32.max - (UInt32.max % bound)
    while true {
      var value: UInt32 = 0
      let status = withUnsafeMutableBytes(of: &value) {
        SecRandomCopyBytes(kSecRandomDefault, MemoryLayout<UInt32>.size, $0.baseAddress!)
      }
      guard status == errSecSuccess else { return nil }
      if value < limit { return Int(value % bound) }
    }
  }

  private static func randomElement(_ chars: [Character]) -> Character? {
    guard let i = randomIndex(chars.count) else { return nil }
    return chars[i]
  }

  private static func shuffle(_ chars: inout [Character]) -> Bool {
    guard chars.count > 1 else { return true }
    for i in stride(from: chars.count - 1, to: 0, by: -1) {
      guard let j = randomIndex(i + 1) else { return false }
      chars.swapAt(i, j)
    }
    return true
  }
}
