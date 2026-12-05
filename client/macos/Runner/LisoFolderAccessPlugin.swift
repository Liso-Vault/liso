import Cocoa
import FlutterMacOS

/// `com.liso.app/folder_access`: the sandboxed app's access to the Liso CLI folder
/// (`~/Library/Application Support/liso`), which holds the CLI's pairing key and the approval
/// socket. The user picks the folder once; a security-scoped bookmark (app scope) keeps the
/// access across restarts, so desktop approvals keep working without picking it again.
///
/// - `pick({initial})` shows an open panel, saves the bookmark, starts access, returns the path.
/// - `restore()` resolves the saved bookmark, starts access, returns the path (or nil).
/// - `forget()` stops access and deletes the bookmark.
final class LisoFolderAccessPlugin: NSObject, FlutterPlugin {
  private static let defaultsKey = "liso.cliFolderBookmark"
  private var accessed: URL?

  static func register(with registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(
      name: "com.liso.app/folder_access", binaryMessenger: registrar.messenger)
    registrar.addMethodCallDelegate(LisoFolderAccessPlugin(), channel: channel)
  }

  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "pick":
      let initial = (call.arguments as? [String: Any])?["initial"] as? String
      pick(initial: initial, result: result)
    case "restore":
      result(restore())
    case "forget":
      stopAccess()
      UserDefaults.standard.removeObject(forKey: Self.defaultsKey)
      result(nil)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private func pick(initial: String?, result: @escaping FlutterResult) {
    let panel = NSOpenPanel()
    panel.canChooseDirectories = true
    panel.canChooseFiles = false
    panel.allowsMultipleSelection = false
    panel.canCreateDirectories = false
    panel.showsHiddenFiles = true
    if let initial = initial, !initial.isEmpty {
      panel.directoryURL = URL(fileURLWithPath: initial, isDirectory: true)
    }
    let finish: (NSApplication.ModalResponse) -> Void = { [weak self] response in
      guard response == .OK, let url = panel.url else {
        result(nil)
        return
      }
      self?.save(url)
      result(url.path)
    }
    if let window = NSApp.keyWindow ?? NSApp.mainWindow {
      panel.beginSheetModal(for: window, completionHandler: finish)
    } else {
      finish(panel.runModal())
    }
  }

  private func save(_ url: URL) {
    stopAccess()
    if let data = try? url.bookmarkData(
      options: [.withSecurityScope], includingResourceValuesForKeys: nil, relativeTo: nil)
    {
      UserDefaults.standard.set(data, forKey: Self.defaultsKey)
    }
    if url.startAccessingSecurityScopedResource() { accessed = url }
  }

  private func restore() -> String? {
    if let url = accessed { return url.path }
    guard let data = UserDefaults.standard.data(forKey: Self.defaultsKey) else { return nil }
    var stale = false
    guard
      let url = try? URL(
        resolvingBookmarkData: data, options: [.withSecurityScope], relativeTo: nil,
        bookmarkDataIsStale: &stale)
    else {
      UserDefaults.standard.removeObject(forKey: Self.defaultsKey)
      return nil
    }
    guard url.startAccessingSecurityScopedResource() else { return nil }
    accessed = url
    if stale,
      let fresh = try? url.bookmarkData(
        options: [.withSecurityScope], includingResourceValuesForKeys: nil, relativeTo: nil)
    {
      UserDefaults.standard.set(fresh, forKey: Self.defaultsKey)
    }
    return url.path
  }

  private func stopAccess() {
    accessed?.stopAccessingSecurityScopedResource()
    accessed = nil
  }
}
