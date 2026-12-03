import Cocoa
import FlutterMacOS

class MainFlutterWindow: NSWindow {
  private static let frameName = "LisoMainWindow"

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

    RegisterGeneratedPlugins(registry: flutterViewController)
    LisoSecurePlugin.register(with: flutterViewController.registrar(forPlugin: "LisoSecurePlugin"))
    LisoAutoFillPlugin.register(
      with: flutterViewController.registrar(forPlugin: "LisoAutoFillPlugin"))

    super.awakeFromNib()
  }
}

/// `com.liso.app/secure` on macOS (L3): copies marked with the nspasteboard.org concealed and
/// transient types (clipboard managers and history tools skip them), cleared by Dart's timer
/// through a clear-if-ours check on `changeCount`.
final class LisoSecurePlugin: NSObject, FlutterPlugin {
  private static let concealed = NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")
  private static let transient = NSPasteboard.PasteboardType("org.nspasteboard.TransientType")

  static func register(with registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(
      name: "com.liso.app/secure", binaryMessenger: registrar.messenger)
    registrar.addMethodCallDelegate(LisoSecurePlugin(), channel: channel)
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
