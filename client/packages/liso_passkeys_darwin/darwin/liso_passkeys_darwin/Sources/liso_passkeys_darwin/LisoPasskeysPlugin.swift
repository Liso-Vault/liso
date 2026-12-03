// SPDX-License-Identifier: AGPL-3.0-only
//
// Passkey unlock for Liso (crypto-spec §4.6) on iOS 18+ and macOS 15+: platform passkeys through
// ASAuthorization with the WebAuthn PRF extension. The class itself has no availability
// restriction, so apps with lower deployment targets still register it; every PRF call is gated
// at runtime and reports "unsupported" on older systems.
//
// Channel "liso/passkeys":
//   isAvailable -> Bool
//   create {rpId, challenge, userId, userName, prfSalt, exclude: [bytes]}
//     -> {credentialId: bytes, prfSupported: Bool?, prfFirst: bytes?}
//   assert {rpId, challenge, allow: [{id: bytes, salt: bytes}]}
//     -> {credentialId: bytes, prfFirst: bytes?}
//   cancel
// Errors: "cancelled" (user cancelled), "unsupported", "bad-args", "failed".
// Nothing secret is logged.

import AuthenticationServices
import Foundation

#if os(iOS)
  import Flutter
  import UIKit
#elseif os(macOS)
  import AppKit
  import FlutterMacOS
#endif

public class LisoPasskeysPlugin: NSObject, FlutterPlugin {
  private var inFlight: LisoPasskeyOperation?

  public static func register(with registrar: FlutterPluginRegistrar) {
    #if os(iOS)
      let messenger = registrar.messenger()
    #else
      let messenger = registrar.messenger
    #endif
    let channel = FlutterMethodChannel(name: "liso/passkeys", binaryMessenger: messenger)
    registrar.addMethodCallDelegate(LisoPasskeysPlugin(), channel: channel)
  }

  public func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "isAvailable":
      if #available(iOS 18.0, macOS 15.0, *) {
        result(true)
      } else {
        result(false)
      }
    case "create", "assert":
      guard #available(iOS 18.0, macOS 15.0, *) else {
        result(
          FlutterError(code: "unsupported", message: "PRF needs iOS 18 or macOS 15", details: nil))
        return
      }
      guard let args = call.arguments as? [String: Any] else {
        result(FlutterError(code: "bad-args", message: "arguments", details: nil))
        return
      }
      let request: ASAuthorizationRequest
      do {
        request =
          call.method == "create"
          ? try Self.registrationRequest(args) : try Self.assertionRequest(args)
      } catch {
        result(FlutterError(code: "bad-args", message: "\(error)", details: nil))
        return
      }
      inFlight?.cancel()
      let op = LisoPasskeyOperation(result: result) { [weak self] in self?.inFlight = nil }
      inFlight = op
      op.start(request)
    case "cancel":
      inFlight?.cancel()
      result(nil)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  struct ArgError: Error, CustomStringConvertible {
    let description: String
  }

  static func string(_ a: [String: Any], _ k: String) throws -> String {
    guard let v = a[k] as? String, !v.isEmpty else { throw ArgError(description: k) }
    return v
  }

  static func bytes(_ a: [String: Any], _ k: String) throws -> Data {
    guard let v = a[k] as? FlutterStandardTypedData else { throw ArgError(description: k) }
    return v.data
  }

  @available(iOS 18.0, macOS 15.0, *)
  static func registrationRequest(_ a: [String: Any]) throws -> ASAuthorizationRequest {
    let provider = ASAuthorizationPlatformPublicKeyCredentialProvider(
      relyingPartyIdentifier: try string(a, "rpId"))
    let r = provider.createCredentialRegistrationRequest(
      challenge: try bytes(a, "challenge"),
      name: try string(a, "userName"),
      userID: try bytes(a, "userId"))
    r.userVerificationPreference = .required
    let exclude = (a["exclude"] as? [FlutterStandardTypedData]) ?? []
    if !exclude.isEmpty {
      r.excludedCredentials = exclude.map {
        ASAuthorizationPlatformPublicKeyCredentialDescriptor(credentialID: $0.data)
      }
    }
    r.prf = .inputValues(
      ASAuthorizationPublicKeyCredentialPRFAssertionInput.InputValues(
        saltInput1: try bytes(a, "prfSalt")))
    return r
  }

  @available(iOS 18.0, macOS 15.0, *)
  static func assertionRequest(_ a: [String: Any]) throws -> ASAuthorizationRequest {
    let provider = ASAuthorizationPlatformPublicKeyCredentialProvider(
      relyingPartyIdentifier: try string(a, "rpId"))
    let r = provider.createCredentialAssertionRequest(challenge: try bytes(a, "challenge"))
    r.userVerificationPreference = .required
    guard let allow = a["allow"] as? [[String: Any]], !allow.isEmpty else {
      throw ArgError(description: "allow")
    }
    var ids: [Data] = []
    var perCredential: [Data: ASAuthorizationPublicKeyCredentialPRFAssertionInput.InputValues] =
      [:]
    for entry in allow {
      let id = try bytes(entry, "id")
      ids.append(id)
      perCredential[id] = .init(saltInput1: try bytes(entry, "salt"))
    }
    r.allowedCredentials = ids.map {
      ASAuthorizationPlatformPublicKeyCredentialDescriptor(credentialID: $0)
    }
    let salts = Set(perCredential.values.map { $0.saltInput1 })
    if salts.count == 1, let only = perCredential.values.first {
      r.prf = .inputValues(only)
    } else {
      r.prf = .perCredentialInputValues(perCredential)
    }
    return r
  }
}

/// One ASAuthorizationController run; answers the Flutter result exactly once.
final class LisoPasskeyOperation: NSObject, ASAuthorizationControllerDelegate,
  ASAuthorizationControllerPresentationContextProviding
{
  private var result: FlutterResult?
  private var controller: ASAuthorizationController?
  private let onFinish: () -> Void

  init(result: @escaping FlutterResult, onFinish: @escaping () -> Void) {
    self.result = result
    self.onFinish = onFinish
  }

  func start(_ request: ASAuthorizationRequest) {
    DispatchQueue.main.async {
      let c = ASAuthorizationController(authorizationRequests: [request])
      c.delegate = self
      c.presentationContextProvider = self
      self.controller = c
      c.performRequests()
    }
  }

  func cancel() {
    if #available(iOS 16.0, macOS 13.0, *) {
      controller?.cancel()
    }
    finish(FlutterError(code: "cancelled", message: "cancelled", details: nil))
  }

  private func finish(_ value: Any?) {
    guard let r = result else { return }
    result = nil
    controller = nil
    r(value)
    onFinish()
  }

  private static func typed(_ d: Data) -> FlutterStandardTypedData {
    FlutterStandardTypedData(bytes: d)
  }

  func authorizationController(
    controller: ASAuthorizationController,
    didCompleteWithAuthorization authorization: ASAuthorization
  ) {
    if #available(iOS 18.0, macOS 15.0, *) {
      if let reg = authorization.credential
        as? ASAuthorizationPlatformPublicKeyCredentialRegistration
      {
        var out: [String: Any] = ["credentialId": Self.typed(reg.credentialID)]
        if let prf = reg.prf {
          out["prfSupported"] = prf.isSupported
          if let first = prf.first {
            out["prfFirst"] = Self.typed(first.withUnsafeBytes { Data($0) })
          }
        }
        finish(out)
        return
      }
      if let asr = authorization.credential
        as? ASAuthorizationPlatformPublicKeyCredentialAssertion
      {
        var out: [String: Any] = ["credentialId": Self.typed(asr.credentialID)]
        if let prf = asr.prf {
          out["prfFirst"] = Self.typed(prf.first.withUnsafeBytes { Data($0) })
        }
        finish(out)
        return
      }
    }
    finish(FlutterError(code: "failed", message: "unexpected credential type", details: nil))
  }

  func authorizationController(
    controller: ASAuthorizationController, didCompleteWithError error: Error
  ) {
    if let e = error as? ASAuthorizationError, e.code == .canceled {
      finish(FlutterError(code: "cancelled", message: "cancelled", details: nil))
      return
    }
    let ns = error as NSError
    finish(
      FlutterError(
        code: "failed", message: "\(ns.domain) \(ns.code)", details: ns.localizedDescription))
  }

  func presentationAnchor(for controller: ASAuthorizationController) -> ASPresentationAnchor {
    #if os(iOS)
      let windows = UIApplication.shared.connectedScenes
        .compactMap { $0 as? UIWindowScene }
        .flatMap { $0.windows }
      return windows.first { $0.isKeyWindow } ?? windows.first ?? ASPresentationAnchor()
    #else
      return NSApplication.shared.keyWindow ?? NSApplication.shared.windows.first
        ?? ASPresentationAnchor()
    #endif
  }
}
