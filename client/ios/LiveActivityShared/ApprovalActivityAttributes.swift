// SPDX-License-Identifier: AGPL-3.0-only
//
// Shared by Runner and LiveActivityExtension. The server starts this activity with an APNs
// push-to-start (crypto-spec §15.11, transport notes): `attributes-type` must match the struct name and
// the JSON keys must match the property names. The push carries only the AI app's name and the
// expiry; the request itself stays end-to-end encrypted.

import ActivityKit
import Foundation

@available(iOS 16.1, *)
struct ApprovalActivityAttributes: ActivityAttributes {
  struct ContentState: Codable, Hashable {
    /// The AI app's name as the agent reported it ("Claude Code"), or "" when unknown. Not
    /// authenticated: the sheet in the app shows the verified details.
    var client: String
    /// Unix seconds. A plain number on purpose: ActivityKit decodes `Date` as seconds since
    /// 2001, which the server would have to know about.
    var expiresAt: Double
    /// How many requests wait (1 for a single one).
    var waiting: Int
    /// Set on this device after Deny, shown briefly before the activity closes.
    var denied: Bool?
  }

  /// The approval request id (lowercase uuid).
  var approvalId: String
}

@available(iOS 16.1, *)
extension ApprovalActivityAttributes.ContentState {
  var expiry: Date { Date(timeIntervalSince1970: expiresAt) }
}

/// Deny taps from the Live Activity, waiting for Dart. `DenyApprovalIntent` runs in the app's
/// process; when no Flutter engine listens yet, the id stays here until `LisoLiveActivityPlugin`
/// drains it.
enum LiveActivityInbox {
  static let key = "liso.liveActivity.pendingDeny"
  static let changed = Notification.Name("LisoLiveActivityInboxChanged")

  static func addDeny(_ id: String) {
    let d = UserDefaults.standard
    var ids = d.stringArray(forKey: key) ?? []
    if !ids.contains(id) { ids.append(id) }
    d.set(ids, forKey: key)
    NotificationCenter.default.post(name: changed, object: nil)
  }

  static func takeDenies() -> [String] {
    let d = UserDefaults.standard
    let ids = d.stringArray(forKey: key) ?? []
    d.removeObject(forKey: key)
    return ids
  }
}
