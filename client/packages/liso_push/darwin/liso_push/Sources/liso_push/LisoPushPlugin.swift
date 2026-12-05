// SPDX-License-Identifier: AGPL-3.0-only
//
// APNs wake-ups for Liso agent approvals on iOS, iPadOS and macOS, without Firebase
// (plan 2026-12-04 §6.5). Pushes carry only `{t: "aa", id: "<approval_id>"}` next to `aps`; the
// alert text is the app bundle's localized `agent_approval_notif` string (loc-key), so nothing
// from the vault ever reaches Apple or the lock screen.
//
// Channel "liso/push" (see lib/src/method_channel.dart for the Dart side):
//   isSupported -> Bool
//   requestPermission / permission -> "granted" | "denied" | "provisional" | "notDetermined"
//   register -> {provider: "apns", token: <hex>, env: "prod" | "sandbox"}
//   unregister
//   initialMessage -> {t, id}? (the notification that launched the app; cleared once read)
//   showLocal {id, title, body, t?}   t defaults to "aa"; the macOS desktop app uses "al"
//   cancelLocal {id}   removes delivered/pending notifications for that approval
// Native -> Dart: onMessage {t, id}, onOpened {t, id}, onToken {registration}.
//   listDelivered -> [String]   approval ids of delivered Liso notifications
//
// `{t: "ac", id}` is a silent background push (approval closed elsewhere, cancelled or
// expired): the plugin removes that approval's notification natively, even when no Flutter
// engine is running, then tells Dart with onMessage if one is. iOS needs UIBackgroundModes
// `remote-notification`; iOS app delegates using an implicit engine forward
// `application(_:didReceiveRemoteNotification:fetchCompletionHandler:)` with
// LisoPushPlugin.didReceiveRemoteNotification(userInfo:completion:), and macOS app delegates
// forward `application(_:didReceiveRemoteNotification:)` the same way.
//
// macOS has no plugin hook for the APNs token callbacks: the app delegate forwards them with
// LisoPushPlugin.didRegisterForRemoteNotifications(deviceToken:) and
// LisoPushPlugin.didFailToRegisterForRemoteNotifications(error:).
// Nothing secret is logged; the device token is never logged.

import Foundation
import UserNotifications

#if os(iOS)
  import Flutter
  import UIKit
#elseif os(macOS)
  import AppKit
  import FlutterMacOS
#endif

public class LisoPushPlugin: NSObject, FlutterPlugin, UNUserNotificationCenterDelegate {
  private static weak var shared: LisoPushPlugin?

  private let channel: FlutterMethodChannel
  /// The center's delegate before us; non-Liso notifications are passed on to it.
  private weak var previousDelegate: UNUserNotificationCenterDelegate?

  private var pendingRegister: [FlutterResult] = []
  private var registerTimeout: DispatchWorkItem?
  private var lastToken: String?

  /// A tap that arrived before Dart asked for initialMessage.
  private var pendingInitial: [String: String]?
  private var dartAskedInitial = false

  init(channel: FlutterMethodChannel) {
    self.channel = channel
    super.init()
  }

  public static func register(with registrar: FlutterPluginRegistrar) {
    #if os(iOS)
      let messenger = registrar.messenger()
    #else
      let messenger = registrar.messenger
    #endif
    let channel = FlutterMethodChannel(name: "liso/push", binaryMessenger: messenger)
    let instance = LisoPushPlugin(channel: channel)
    registrar.addMethodCallDelegate(instance, channel: channel)
    registrar.addApplicationDelegate(instance)
    let center = UNUserNotificationCenter.current()
    if let early = center.delegate as? LisoPushEarlyDelegate {
      instance.previousDelegate = early.previous
      instance.pendingInitial = early.launchPayload
      center.delegate = instance
    } else if center.delegate !== instance {
      instance.previousDelegate = center.delegate
      center.delegate = instance
    }
    shared = instance
  }

  /// Call from `application(_:didFinishLaunchingWithOptions:)` before `super` on iOS. The
  /// notification center delegate must be set before launch finishes, or the tap that launched
  /// the app is lost; with an implicit (scene-based) Flutter engine the plugin may register
  /// later than that. The early delegate keeps the tap until the plugin takes over.
  public static func installEarly() {
    let center = UNUserNotificationCenter.current()
    guard shared == nil, !(center.delegate is LisoPushEarlyDelegate) else { return }
    let early = LisoPushEarlyDelegate()
    early.previous = center.delegate
    LisoPushEarlyDelegate.retained = early
    center.delegate = early
  }

  // MARK: - Method channel

  public func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    let args = call.arguments as? [String: Any]
    switch call.method {
    case "isSupported":
      result(true)
    case "permission":
      UNUserNotificationCenter.current().getNotificationSettings { settings in
        DispatchQueue.main.async { result(Self.permissionString(settings.authorizationStatus)) }
      }
    case "requestPermission":
      let center = UNUserNotificationCenter.current()
      center.requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in
        center.getNotificationSettings { settings in
          DispatchQueue.main.async { result(Self.permissionString(settings.authorizationStatus)) }
        }
      }
    case "register":
      startRegister(result)
    case "unregister":
      lastToken = nil
      #if os(iOS)
        UIApplication.shared.unregisterForRemoteNotifications()
      #else
        NSApplication.shared.unregisterForRemoteNotifications()
      #endif
      result(nil)
    case "initialMessage":
      dartAskedInitial = true
      let m = pendingInitial
      pendingInitial = nil
      result(m)
    case "showLocal":
      guard let id = args?["id"] as? String, Self.validId(id) else {
        result(FlutterError(code: "bad-args", message: "id", details: nil))
        return
      }
      let type = args?["t"] as? String ?? "aa"
      guard Self.validType(type) else {
        result(FlutterError(code: "bad-args", message: "t", details: nil))
        return
      }
      showLocal(
        id: id, type: type, title: args?["title"] as? String ?? "",
        body: args?["body"] as? String ?? "", result: result)
    case "cancelLocal":
      guard let id = args?["id"] as? String, Self.validId(id) else {
        result(FlutterError(code: "bad-args", message: "id", details: nil))
        return
      }
      Self.cancel(id: id)
      result(nil)
    case "listDelivered":
      UNUserNotificationCenter.current().getDeliveredNotifications { delivered in
        let ids = delivered.compactMap { n -> String? in
          guard let p = Self.lisoPayload(n.request.content.userInfo), p["t"] == "aa" else {
            return nil
          }
          return p["id"]
        }
        DispatchQueue.main.async { result(Array(Set(ids))) }
      }
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private static func permissionString(_ s: UNAuthorizationStatus) -> String {
    switch s {
    case .authorized: return "granted"
    case .denied: return "denied"
    case .provisional: return "provisional"
    case .notDetermined: return "notDetermined"
    #if os(iOS)
      case .ephemeral: return "provisional"
    #endif
    @unknown default: return "notDetermined"
    }
  }

  private static func validId(_ id: String) -> Bool {
    guard !id.isEmpty, id.count <= 128 else { return false }
    let allowed = CharacterSet(
      charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_.:-")
    return id.unicodeScalars.allSatisfy { allowed.contains($0) }
  }

  private static func validType(_ t: String) -> Bool {
    guard !t.isEmpty, t.count <= 16 else { return false }
    let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789_")
    return t.unicodeScalars.allSatisfy { allowed.contains($0) }
  }

  // MARK: - Registration

  private func startRegister(_ result: @escaping FlutterResult) {
    pendingRegister.append(result)
    guard pendingRegister.count == 1 else { return }
    let timeout = DispatchWorkItem { [weak self] in
      self?.finishRegister(
        FlutterError(code: "failed", message: "APNs registration timed out", details: nil))
    }
    registerTimeout = timeout
    DispatchQueue.main.asyncAfter(deadline: .now() + 30, execute: timeout)
    #if os(iOS)
      UIApplication.shared.registerForRemoteNotifications()
    #else
      NSApplication.shared.registerForRemoteNotifications()
    #endif
  }

  private func finishRegister(_ value: Any?) {
    registerTimeout?.cancel()
    registerTimeout = nil
    let waiting = pendingRegister
    pendingRegister = []
    waiting.forEach { $0(value) }
  }

  private func registration(token: String) -> [String: String] {
    return ["provider": "apns", "token": token, "env": Self.apsEnvironment]
  }

  fileprivate func onToken(_ deviceToken: Data) {
    let hex = deviceToken.map { String(format: "%02x", $0) }.joined()
    let changed = lastToken != nil && lastToken != hex
    lastToken = hex
    let reg = registration(token: hex)
    if pendingRegister.isEmpty || changed {
      channel.invokeMethod("onToken", arguments: reg)
    }
    if !pendingRegister.isEmpty { finishRegister(reg) }
  }

  fileprivate func onTokenError(_ error: Error) {
    guard !pendingRegister.isEmpty else { return }
    // No aps-environment entitlement or no network: Dart treats "failed" as not available now.
    finishRegister(FlutterError(code: "failed", message: error.localizedDescription, details: nil))
  }

  /// `prod` or `sandbox`, from the embedded provisioning profile when there is one (development
  /// and ad-hoc builds), else from the build configuration. App Store and TestFlight builds have
  /// no development profile and use production.
  static let apsEnvironment: String = {
    if let fromProfile = profileApsEnvironment() {
      return fromProfile == "development" ? "sandbox" : "prod"
    }
    #if DEBUG
      return "sandbox"
    #else
      return "prod"
    #endif
  }()

  private static func profileApsEnvironment() -> String? {
    #if os(iOS)
      let url: URL? = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision")
      let key = "aps-environment"
    #else
      let url: URL? = Bundle.main.bundleURL.appendingPathComponent(
        "Contents/embedded.provisionprofile")
      let key = "com.apple.developer.aps-environment"
    #endif
    guard let url = url, let data = try? Data(contentsOf: url),
      let start = data.range(of: Data("<?xml".utf8)),
      let end = data.range(of: Data("</plist>".utf8), in: start.lowerBound..<data.endIndex)
    else { return nil }
    let plistData = data.subdata(in: start.lowerBound..<end.upperBound)
    guard
      let plist = try? PropertyListSerialization.propertyList(from: plistData, format: nil)
        as? [String: Any],
      let ent = plist["Entitlements"] as? [String: Any]
    else { return nil }
    return ent[key] as? String
  }

  // MARK: - Messages

  fileprivate static func lisoPayload(_ userInfo: [AnyHashable: Any]) -> [String: String]? {
    guard let t = userInfo["t"] as? String, let id = userInfo["id"] as? String,
      validType(t), validId(id)
    else { return nil }
    return ["t": t, "id": id]
  }

  private func deliverOpened(_ payload: [String: String]) {
    // Notifications the running app posted itself (not "aa") always go straight to Dart: their
    // listener does not ask for initialMessage, which belongs to the push flow.
    if dartAskedInitial || payload["t"] != "aa" {
      channel.invokeMethod("onOpened", arguments: payload)
    } else {
      pendingInitial = payload
    }
  }

  // Foreground: tell Dart, and still show the banner (the app may be locked or on another
  // screen; the sheet removes it with cancelLocal once handled).
  public func userNotificationCenter(
    _ center: UNUserNotificationCenter, willPresent notification: UNNotification,
    withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
  ) {
    guard let payload = Self.lisoPayload(notification.request.content.userInfo) else {
      if let prev = previousDelegate,
        prev.responds(
          to: #selector(
            UNUserNotificationCenterDelegate.userNotificationCenter(_:willPresent:withCompletionHandler:)))
      {
        prev.userNotificationCenter?(
          center, willPresent: notification, withCompletionHandler: completionHandler)
      } else {
        completionHandler([])
      }
      return
    }
    channel.invokeMethod("onMessage", arguments: payload)
    if #available(iOS 14.0, macOS 11.0, *) {
      completionHandler([.banner, .list, .sound])
    } else {
      completionHandler([.alert, .sound])
    }
  }

  public func userNotificationCenter(
    _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
    withCompletionHandler completionHandler: @escaping () -> Void
  ) {
    guard let payload = Self.lisoPayload(response.notification.request.content.userInfo) else {
      if let prev = previousDelegate,
        prev.responds(
          to: #selector(
            UNUserNotificationCenterDelegate.userNotificationCenter(_:didReceive:withCompletionHandler:)))
      {
        prev.userNotificationCenter?(
          center, didReceive: response, withCompletionHandler: completionHandler)
      } else {
        completionHandler()
      }
      return
    }
    #if os(macOS)
      // Bring the app forward; Dart shows the (possibly hidden) window and the sheet.
      NSApplication.shared.activate(ignoringOtherApps: true)
    #endif
    deliverOpened(payload)
    completionHandler()
  }

  // MARK: - Local notifications

  private func showLocal(
    id: String, type: String, title: String, body: String, result: @escaping FlutterResult
  ) {
    let content = UNMutableNotificationContent()
    content.title = title
    content.body = body
    content.sound = .default
    content.threadIdentifier = "agent_approvals"
    content.userInfo = ["t": type, "id": id]
    let request = UNNotificationRequest(identifier: id, content: content, trigger: nil)
    UNUserNotificationCenter.current().add(request) { error in
      DispatchQueue.main.async {
        if let error = error {
          result(FlutterError(code: "failed", message: error.localizedDescription, details: nil))
        } else {
          result(nil)
        }
      }
    }
  }

  /// Removes every delivered or pending notification for approval [id]. APNs requests use the
  /// approval id as `apns-collapse-id`, which becomes the request identifier; the payload `id`
  /// is checked too. [done] runs once the removal was requested.
  fileprivate static func cancel(id: String, done: (() -> Void)? = nil) {
    let center = UNUserNotificationCenter.current()
    center.removePendingNotificationRequests(withIdentifiers: [id])
    center.getDeliveredNotifications { delivered in
      let ids = delivered.filter { n in
        n.request.identifier == id || (n.request.content.userInfo["id"] as? String) == id
      }.map { $0.request.identifier }
      var all = Set(ids)
      all.insert(id)
      center.removeDeliveredNotifications(withIdentifiers: Array(all))
      done?()
    }
  }

  /// Handles a Liso background push. Returns false for anything else (the caller passes it on).
  /// `ac` removes the approval's notification and tells Dart when an engine is running; [done]
  /// runs when the work is finished (the fetch completion handler on iOS).
  @discardableResult
  public static func didReceiveRemoteNotification(
    userInfo: [AnyHashable: Any], completion done: ((Bool) -> Void)? = nil
  ) -> Bool {
    guard let payload = lisoPayload(userInfo) else { return false }
    guard payload["t"] == "ac", let id = payload["id"] else {
      // `aa` arrives as an alert; willPresent/didReceive handle it.
      done?(false)
      return true
    }
    cancel(id: id) {
      DispatchQueue.main.async {
        shared?.channel.invokeMethod("onMessage", arguments: payload)
        done?(true)
      }
    }
    return true
  }

  // MARK: - App delegate hooks

  #if os(iOS)
    public func application(
      _ application: UIApplication,
      didFinishLaunchingWithOptions launchOptions: [AnyHashable: Any] = [:]
    ) -> Bool {
      if let info = launchOptions[UIApplication.LaunchOptionsKey.remoteNotification]
        as? [AnyHashable: Any], let payload = Self.lisoPayload(info)
      {
        pendingInitial = payload
      }
      return true
    }

    public func application(
      _ application: UIApplication,
      didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data
    ) {
      onToken(deviceToken)
    }

    public func application(
      _ application: UIApplication,
      didReceiveRemoteNotification userInfo: [AnyHashable: Any],
      fetchCompletionHandler completionHandler: @escaping (UIBackgroundFetchResult) -> Void
    ) -> Bool {
      return Self.didReceiveRemoteNotification(userInfo: userInfo) { changed in
        completionHandler(changed ? .newData : .noData)
      }
    }

    public func application(
      _ application: UIApplication,
      didFailToRegisterForRemoteNotificationsWithError error: Error
    ) {
      onTokenError(error)
    }
  #else
    @objc public func handleDidFinishLaunching(_ notification: Notification) {
      if let response = notification.userInfo?[NSApplication.launchUserNotificationUserInfoKey]
        as? UNNotificationResponse,
        let payload = Self.lisoPayload(response.notification.request.content.userInfo)
      {
        pendingInitial = payload
      }
    }
  #endif

  /// macOS app delegates call this from
  /// `application(_:didRegisterForRemoteNotificationsWithDeviceToken:)` (no plugin hook exists
  /// on macOS). Harmless on iOS, where the plugin gets the callback itself.
  public static func didRegisterForRemoteNotifications(deviceToken: Data) {
    shared?.onToken(deviceToken)
  }

  /// macOS app delegates call this from
  /// `application(_:didFailToRegisterForRemoteNotificationsWithError:)`.
  public static func didFailToRegisterForRemoteNotifications(error: Error) {
    shared?.onTokenError(error)
  }
}

#if os(macOS)
  extension LisoPushPlugin: FlutterAppLifecycleDelegate {}
#endif

/// Holds the launch tap between `installEarly()` and plugin registration (iOS).
final class LisoPushEarlyDelegate: NSObject, UNUserNotificationCenterDelegate {
  /// The center keeps its delegate weakly.
  static var retained: LisoPushEarlyDelegate?

  weak var previous: UNUserNotificationCenterDelegate?
  var launchPayload: [String: String]?

  func userNotificationCenter(
    _ center: UNUserNotificationCenter, willPresent notification: UNNotification,
    withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
  ) {
    if #available(iOS 14.0, macOS 11.0, *) {
      completionHandler([.banner, .list, .sound])
    } else {
      completionHandler([.alert, .sound])
    }
  }

  func userNotificationCenter(
    _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
    withCompletionHandler completionHandler: @escaping () -> Void
  ) {
    if let payload = LisoPushPlugin.lisoPayload(response.notification.request.content.userInfo) {
      launchPayload = payload
    }
    completionHandler()
  }
}
