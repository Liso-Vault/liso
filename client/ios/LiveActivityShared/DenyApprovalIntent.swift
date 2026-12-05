// SPDX-License-Identifier: AGPL-3.0-only
//
// The Deny button on the Live Activity. A LiveActivityIntent runs in the app's process (the
// system launches it in the background when needed), so the answer is signed by the app like
// any other. The activity shows "Denied" right away; the signed answer goes out as soon as the
// vault is unlocked in memory (otherwise on the next unlock, if the request is still open).

import ActivityKit
import AppIntents
import Foundation

@available(iOS 17.0, *)
struct DenyApprovalIntent: LiveActivityIntent {
  static var title: LocalizedStringResource = "Deny"
  static var isDiscoverable: Bool = false

  @Parameter(title: "Approval")
  var approvalId: String

  init() {}

  init(approvalId: String) {
    self.approvalId = approvalId
  }

  func perform() async throws -> some IntentResult {
    let id = approvalId.lowercased()
    LiveActivityInbox.addDeny(id)
    for activity in Activity<ApprovalActivityAttributes>.activities
    where activity.attributes.approvalId == id {
      var state = activity.content.state
      state.denied = true
      await activity.end(
        ActivityContent(state: state, staleDate: nil),
        dismissalPolicy: .after(Date().addingTimeInterval(4)))
    }
    return .result()
  }
}
