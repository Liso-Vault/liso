import Cocoa
import FlutterMacOS

class MainFlutterWindow: NSWindow, NSWindowDelegate {
  private static let frameName = "LisoMainWindow"
  private var windowChannel: FlutterMethodChannel?

  /// When true, closing the window (red close button or Cmd+W) hides Liso to the menu bar instead
  /// of closing the window and terminating the app. Controlled from Dart (`setInterceptClose`).
  var interceptClose = false

  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    var windowFrame = self.frame
    // First launch: sized for the sidebar, list and detail panels on this screen's usable area
    // (menu bar and dock excluded), centered. After that macOS restores where it was left, and
    // keeps it on a screen that's still connected.
    self.minSize = NSSize(width: 420, height: 560)
    if self.setFrameUsingName(Self.frameName) {
      windowFrame = self.frame
    } else if let area = NSScreen.main?.visibleFrame {
      let width = min(min(max(area.width - 80, 960), 1440), area.width)
      let height = min(min(max(area.height - 60, 640), 960), area.height)
      windowFrame = NSRect(
        x: area.midX - width / 2, y: area.midY - height / 2, width: width, height: height)
    }
    self.contentViewController = flutterViewController
    self.setFrame(windowFrame, display: true)
    self.setFrameAutosaveName(Self.frameName)
    self.delegate = self

    let windowChannel = FlutterMethodChannel(
      name: "com.liso.app/window", binaryMessenger: flutterViewController.engine.binaryMessenger)
    self.windowChannel = windowChannel
    windowChannel.setMethodCallHandler { [weak self] call, result in
      switch call.method {
      case "orderMainWindowBack":
        if let window = self, window.isVisible {
          window.orderBack(nil)
        }
        result(nil)
      case "setInterceptClose":
        self?.interceptClose = (call.arguments as? Bool) ?? false
        result(nil)
      default:
        result(FlutterMethodNotImplemented)
      }
    }

    RegisterGeneratedPlugins(registry: flutterViewController)
    LisoSecurePlugin.register(with: flutterViewController.registrar(forPlugin: "LisoSecurePlugin"))
    LisoAutoFillPlugin.register(
      with: flutterViewController.registrar(forPlugin: "LisoAutoFillPlugin"))
    LisoFolderAccessPlugin.register(
      with: flutterViewController.registrar(forPlugin: "LisoFolderAccessPlugin"))
    ApprovalIslandController.shared.attach(flutterViewController.engine.binaryMessenger)

    super.awakeFromNib()
  }

  func windowShouldClose(_ sender: NSWindow) -> Bool {
    guard interceptClose else { return true }
    windowChannel?.invokeMethod("windowCloseIntercepted", arguments: nil)
    return false
  }
}

/// `com.liso.app/secure` on macOS (L3 + L2b): copies marked with the nspasteboard.org concealed
/// and transient types (clipboard managers and history tools skip them), cleared by Dart's timer
/// through a clear-if-ours check on `changeCount`, plus OS screen-lock and sleep notifications.
final class LisoSecurePlugin: NSObject, FlutterPlugin {
  private static let concealed = NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")
  private static let transient = NSPasteboard.PasteboardType("org.nspasteboard.TransientType")

  private let channel: FlutterMethodChannel
  private var distributedObservers: [NSObjectProtocol] = []
  private var workspaceObservers: [NSObjectProtocol] = []

  init(channel: FlutterMethodChannel) {
    self.channel = channel
    super.init()
    let lockName = NSNotification.Name("com.apple.screenIsLocked")
    distributedObservers.append(
      DistributedNotificationCenter.default().addObserver(
        forName: lockName, object: nil, queue: .main
      ) { [weak self] _ in
        self?.notifyOsLocked()
      }
    )
    let ws = NSWorkspace.shared.notificationCenter
    for name in [NSWorkspace.screensDidSleepNotification, NSWorkspace.willSleepNotification] {
      workspaceObservers.append(
        ws.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
          self?.notifyOsLocked()
        }
      )
    }
  }

  deinit {
    let dist = DistributedNotificationCenter.default()
    for obs in distributedObservers { dist.removeObserver(obs) }
    let ws = NSWorkspace.shared.notificationCenter
    for obs in workspaceObservers { ws.removeObserver(obs) }
  }

  private func notifyOsLocked() {
    channel.invokeMethod("osLocked", arguments: nil)
  }

  static func register(with registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(
      name: "com.liso.app/secure", binaryMessenger: registrar.messenger)
    let instance = LisoSecurePlugin(channel: channel)
    registrar.addMethodCallDelegate(instance, channel: channel)
  }

  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    let board = NSPasteboard.general
    switch call.method {
    case "copySensitive":
      let args = call.arguments as? [String: Any]
      let text = args?["text"] as? String ?? ""
      board.clearContents()
      board.declareTypes([.string, Self.concealed, Self.transient], owner: nil)
      board.setString(text, forType: .string)
      board.setData(Data(), forType: Self.concealed)
      board.setData(Data(), forType: Self.transient)
      result(board.changeCount)
    case "clearIfOurs":
      let token = (call.arguments as? NSNumber)?.intValue ?? -1
      if board.changeCount == token {
        board.clearContents()
        result(true)
      } else {
        result(false)
      }
    default:
      result(FlutterMethodNotImplemented)
    }
  }
}
