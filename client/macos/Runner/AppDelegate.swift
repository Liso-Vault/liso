import Cocoa
import FlutterMacOS
import liso_push

@main
class AppDelegate: FlutterAppDelegate {
  override func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
    return !((mainFlutterWindow as? MainFlutterWindow)?.interceptClose ?? false)
  }

  override func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
    return true
  }

  // With the quick panel on, closing the window only hides it (and the Dock icon). Opening Liso
  // again from Finder, Launchpad or Spotlight must bring the main window back.
  override func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool)
    -> Bool
  {
    if !flag, let window = mainFlutterWindow {
      NSApp.setActivationPolicy(.regular)
      if window.isMiniaturized { window.deminiaturize(nil) }
      window.makeKeyAndOrderFront(nil)
      NSApp.activate(ignoringOtherApps: true)
    }
    return true
  }

  // APNs token callbacks for agent-approval pushes (packages/liso_push). macOS has no plugin hook
  // for these, so the app delegate forwards them.
  override func application(
    _ application: NSApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data
  ) {
    LisoPushPlugin.didRegisterForRemoteNotifications(deviceToken: deviceToken)
  }

  override func application(
    _ application: NSApplication, didFailToRegisterForRemoteNotificationsWithError error: Error
  ) {
    LisoPushPlugin.didFailToRegisterForRemoteNotifications(error: error)
  }

  // Silent agent-approval "closed" pushes (`{t: "ac"}`) remove the approval's notification.
  override func application(
    _ application: NSApplication, didReceiveRemoteNotification userInfo: [String: Any]
  ) {
    if !LisoPushPlugin.didReceiveRemoteNotification(userInfo: userInfo) {
      super.application(application, didReceiveRemoteNotification: userInfo)
    }
  }
}
