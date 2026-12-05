import AuthenticationServices
import Flutter
import Security
import UIKit
import liso_push

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    // Agent-approval pushes: the notification delegate must exist before launch finishes so a
    // tap that launched the app reaches Dart (packages/liso_push).
    LisoPushPlugin.installEarly()
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  // Silent agent-approval "closed" pushes (`{t: "ac"}`) remove the approval's notification
  // natively: a background launch may have no Flutter engine (or plugin) yet.
  override func application(
    _ application: UIApplication,
    didReceiveRemoteNotification userInfo: [AnyHashable: Any],
    fetchCompletionHandler completionHandler: @escaping (UIBackgroundFetchResult) -> Void
  ) {
    // The approval's Live Activity closes too (LisoLiveActivityPlugin).
    if userInfo["t"] as? String == "ac", let id = userInfo["id"] as? String {
      LisoLiveActivityPlugin.endActivity(id: id)
    }
    let handled = LisoPushPlugin.didReceiveRemoteNotification(userInfo: userInfo) { changed in
      completionHandler(changed ? .newData : .noData)
    }
    if !handled {
      super.application(
        application, didReceiveRemoteNotification: userInfo,
        fetchCompletionHandler: completionHandler)
    }
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "LisoSecurePlugin") {
      LisoSecurePlugin.register(with: registrar)
    }
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "LisoAutoFillPlugin") {
      LisoAutoFillPlugin.register(with: registrar)
    }
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "LisoLiveActivityPlugin") {
      LisoLiveActivityPlugin.register(with: registrar)
    }
  }
}

/// `com.liso.app/secure` on iOS (L3): sensitive copies that stay on this device and expire
/// even while the app is suspended, and a clear-if-ours check by `changeCount`, which does not
/// trigger the paste permission prompt (reading the contents would).
final class LisoSecurePlugin: NSObject, FlutterPlugin {
  static func register(with registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(
      name: "com.liso.app/secure", binaryMessenger: registrar.messenger())
    registrar.addMethodCallDelegate(LisoSecurePlugin(), channel: channel)
  }

  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    let board = UIPasteboard.general
    switch call.method {
    case "copySensitive":
      let args = call.arguments as? [String: Any]
      let text = args?["text"] as? String ?? ""
      let seconds = (args?["clearAfterSeconds"] as? NSNumber)?.doubleValue ?? 0
      var options: [UIPasteboard.OptionsKey: Any] = [.localOnly: true]
      if seconds > 0 {
        options[.expirationDate] = Date().addingTimeInterval(seconds)
      }
      board.setItems([["public.utf8-plain-text": text]], options: options)
      result(board.changeCount)
    case "clearIfOurs":
      let token = (call.arguments as? NSNumber)?.intValue ?? -1
      if board.changeCount == token {
        board.setItems([], options: [:])
        result(true)
      } else {
        result(false)
      }
    default:
      result(FlutterMethodNotImplemented)
    }
  }
}
