import Cocoa
import FlutterMacOS
import liso_push

@main
class AppDelegate: FlutterAppDelegate {
  override func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
    return true
  }

  override func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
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
