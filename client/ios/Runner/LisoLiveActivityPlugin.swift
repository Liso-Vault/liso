// SPDX-License-Identifier: AGPL-3.0-only
//
// `com.liso.app/live_activity`: agent approvals as a Live Activity (iOS 17.2+).
//
// Dart → native:
//   `start` → the push-to-start token (hex) or nil; token changes arrive as `token` later
//   `end` {id} / `endAll` → closes the activity of a settled request
//   `takePending` → {deny: [ids], open: id?} queued before Dart listened
// Native → Dart:
//   `token` {token}         new push-to-start token (re-register with the server)
//   `deny` {id}             Deny tapped (liso://approval/<id>?deny=1)
//   `open` {id}             Review tapped (liso://approval/<id>)

import ActivityKit
import Flutter
import Foundation
import UIKit

final class LisoLiveActivityPlugin: NSObject, FlutterPlugin, FlutterSceneLifeCycleDelegate {
  private static weak var current: LisoLiveActivityPlugin?
  /// A Review link that arrived before the engine (cold launch from the activity).
  private static var pendingOpen: String?

  private let channel: FlutterMethodChannel
  private var tokenTask: Task<Void, Never>?
  private var lastToken: String?

  static func register(with registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(
      name: "com.liso.app/live_activity", binaryMessenger: registrar.messenger())
    let plugin = LisoLiveActivityPlugin(channel: channel)
    registrar.addMethodCallDelegate(plugin, channel: channel)
    registrar.addSceneDelegate(plugin)
    current = plugin
  }

  init(channel: FlutterMethodChannel) {
    self.channel = channel
    super.init()
    NotificationCenter.default.addObserver(
      self, selector: #selector(inboxChanged), name: LiveActivityInbox.changed, object: nil)
  }

  deinit {
    tokenTask?.cancel()
    NotificationCenter.default.removeObserver(self)
  }

  // MARK: deep link

  func scene(
    _ scene: UIScene, willConnectTo session: UISceneSession,
    options connectionOptions: UIScene.ConnectionOptions?
  ) -> Bool {
    // Only peeks at the URL: the scene still connects the usual way.
    for ctx in connectionOptions?.urlContexts ?? [] { Self.handle(url: ctx.url) }
    return false
  }

  func scene(_ scene: UIScene, openURLContexts URLContexts: Set<UIOpenURLContext>) -> Bool {
    var handled = false
    for ctx in URLContexts where Self.handle(url: ctx.url) { handled = true }
    return handled
  }

  /// `liso://approval/<id>` (Review) and `liso://approval/<id>?deny=1` (Deny). Returns true
  /// when the URL was ours.
  @discardableResult
  static func handle(url: URL) -> Bool {
    guard url.scheme == "liso", url.host == "approval" else { return false }
    let id = url.pathComponents.dropFirst().first?.lowercased() ?? ""
    guard isApprovalId(id) else { return true }
    let deny = URLComponents(url: url, resolvingAgainstBaseURL: false)?
      .queryItems?.contains { $0.name == "deny" && $0.value == "1" } ?? false
    if deny {
      // Held in the inbox until Dart listens (a cold launch from the activity).
      LiveActivityInbox.addDeny(id)
      return true
    }
    if let plugin = current {
      plugin.channel.invokeMethod("open", arguments: ["id": id])
    } else {
      pendingOpen = id
    }
    return true
  }

  private static func isApprovalId(_ s: String) -> Bool {
    s.count >= 8 && s.count <= 64
      && s.unicodeScalars.allSatisfy { CharacterSet(charactersIn: "0123456789abcdef-").contains($0) }
  }

  // MARK: closing from a silent push (no engine needed)

  /// Ends the activity for `{t: "ac", id}`: answered elsewhere, cancelled or expired.
  static func endActivity(id: String) {
    guard #available(iOS 16.2, *) else { return }
    let id = id.lowercased()
    Task {
      for a in Activity<ApprovalActivityAttributes>.activities where a.attributes.approvalId == id {
        await a.end(nil, dismissalPolicy: .immediate)
      }
    }
  }

  // MARK: channel

  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "start":
      startTokenUpdates(result)
    case "end":
      let id = (call.arguments as? [String: Any])?["id"] as? String ?? ""
      if !id.isEmpty { Self.endActivity(id: id) }
      result(nil)
    case "endAll":
      if #available(iOS 16.2, *) {
        Task {
          for a in Activity<ApprovalActivityAttributes>.activities {
            await a.end(nil, dismissalPolicy: .immediate)
          }
        }
      }
      result(nil)
    case "takePending":
      var out: [String: Any] = ["deny": LiveActivityInbox.takeDenies()]
      if let id = Self.pendingOpen {
        out["open"] = id
        Self.pendingOpen = nil
      }
      result(out)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private func startTokenUpdates(_ result: @escaping FlutterResult) {
    guard #available(iOS 17.2, *), ActivityAuthorizationInfo().areActivitiesEnabled else {
      result(nil)
      return
    }
    if let token = Activity<ApprovalActivityAttributes>.pushToStartToken {
      lastToken = Self.hex(token)
    }
    result(lastToken)
    guard tokenTask == nil else { return }
    tokenTask = Task { @MainActor [weak self] in
      for await data in Activity<ApprovalActivityAttributes>.pushToStartTokenUpdates {
        let hex = Self.hex(data)
        guard let self else { return }
        if hex == self.lastToken { continue }
        self.lastToken = hex
        self.channel.invokeMethod("token", arguments: ["token": hex])
      }
    }
  }

  @objc private func inboxChanged() {
    DispatchQueue.main.async { [weak self] in
      guard let self else { return }
      for id in LiveActivityInbox.takeDenies() {
        self.channel.invokeMethod("deny", arguments: ["id": id])
      }
    }
  }

  private static func hex(_ data: Data) -> String {
    data.map { String(format: "%02x", $0) }.joined()
  }
}
