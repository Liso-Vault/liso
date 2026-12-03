import Cocoa
import FlutterMacOS

class MainFlutterWindow: NSWindow {
  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    let windowFrame = self.frame
    self.contentViewController = flutterViewController
    self.setFrame(windowFrame, display: true)

    RegisterGeneratedPlugins(registry: flutterViewController)
    LisoSecurePlugin.register(with: flutterViewController.registrar(forPlugin: "LisoSecurePlugin"))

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
