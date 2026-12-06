// SPDX-License-Identifier: AGPL-3.0-only
//
// Agent approvals on the Lock Screen and in the Dynamic Island, like the Mac notch. Shows only
// what the push carried (the AI app's name and the expiry). Review opens Liso on the approval
// sheet; Deny opens Liso, which sends the deny right after the unlock (answers are signed by
// the unlocked device, and Liso locks with the phone).

import ActivityKit
import SwiftUI
import WidgetKit

private let lisoAccent = Color(red: 1.0, green: 0.62, blue: 0.24)
private let dangerRed = Color(red: 1.0, green: 0.45, blue: 0.42)

private func L(_ key: String) -> String {
  NSLocalizedString(key, comment: "")
}

private func reviewURL(_ id: String) -> URL {
  URL(string: "liso://approval/\(id)") ?? URL(string: "liso://approval")!
}

private func denyURL(_ id: String) -> URL {
  URL(string: "liso://approval/\(id)?deny=1") ?? URL(string: "liso://approval")!
}

struct ApprovalLiveActivity: Widget {
  var body: some WidgetConfiguration {
    ActivityConfiguration(for: ApprovalActivityAttributes.self) { context in
      LockScreenView(context: context)
        .activityBackgroundTint(Color.black.opacity(0.82))
        .activitySystemActionForegroundColor(.white)
        .widgetURL(reviewURL(context.attributes.approvalId))
    } dynamicIsland: { context in
      DynamicIsland {
        DynamicIslandExpandedRegion(.leading) {
          Image(systemName: "key.fill")
            .font(.system(size: 18, weight: .semibold))
            .foregroundColor(lisoAccent)
            .padding(.leading, 4)
        }
        DynamicIslandExpandedRegion(.trailing) {
          Countdown(state: context.state, stale: context.isStale)
            .font(.system(size: 13, weight: .semibold).monospacedDigit())
            .padding(.trailing, 4)
        }
        DynamicIslandExpandedRegion(.center) {
          VStack(spacing: 2) {
            Text(title(context.state))
              .font(.system(size: 15, weight: .semibold))
              .lineLimit(1)
            Text(subtitle(context.state, stale: context.isStale))
              .font(.system(size: 12))
              .foregroundColor(.white.opacity(0.65))
              .lineLimit(1)
          }
        }
        DynamicIslandExpandedRegion(.bottom) {
          Actions(context: context)
            .padding(.top, 6)
        }
      } compactLeading: {
        Image(systemName: "key.fill").foregroundColor(lisoAccent)
      } compactTrailing: {
        if context.state.denied == true {
          Image(systemName: "xmark").foregroundColor(dangerRed)
        } else {
          Countdown(state: context.state, stale: context.isStale)
            .font(.system(size: 12, weight: .semibold).monospacedDigit())
            .frame(maxWidth: 44)
        }
      } minimal: {
        Image(systemName: "key.fill").foregroundColor(lisoAccent)
      }
      .widgetURL(reviewURL(context.attributes.approvalId))
      .keylineTint(lisoAccent)
    }
  }
}

private func title(_ s: ApprovalActivityAttributes.ContentState) -> String {
  let name = s.client.trimmingCharacters(in: .whitespacesAndNewlines)
  return name.isEmpty ? L("la_agent") : name
}

private func subtitle(_ s: ApprovalActivityAttributes.ContentState, stale: Bool) -> String {
  if s.denied == true { return L("la_denied") }
  if stale || s.expiry <= Date() { return L("la_expired") }
  if s.waiting > 1 { return String(format: L("la_waiting_more"), s.waiting - 1) }
  return L("la_asking")
}

private struct LockScreenView: View {
  let context: ActivityViewContext<ApprovalActivityAttributes>

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack(alignment: .center, spacing: 10) {
        ZStack {
          Circle().fill(lisoAccent.opacity(0.18)).frame(width: 36, height: 36)
          Image(systemName: "key.fill")
            .font(.system(size: 16, weight: .semibold))
            .foregroundColor(lisoAccent)
        }
        VStack(alignment: .leading, spacing: 2) {
          Text(title(context.state))
            .font(.system(size: 15, weight: .semibold))
            .foregroundColor(.white)
            .lineLimit(1)
          Text(subtitle(context.state, stale: context.isStale))
            .font(.system(size: 12))
            .foregroundColor(.white.opacity(0.65))
            .lineLimit(1)
        }
        Spacer(minLength: 8)
        if context.state.denied != true {
          Countdown(state: context.state, stale: context.isStale)
            .font(.system(size: 13, weight: .semibold).monospacedDigit())
        }
      }
      Actions(context: context)
    }
    .padding(14)
  }
}

private struct Countdown: View {
  let state: ApprovalActivityAttributes.ContentState
  let stale: Bool

  var body: some View {
    let end = state.expiry
    let now = Date()
    if stale || end <= now {
      Text("0:00").foregroundColor(.white.opacity(0.45))
    } else {
      Text(timerInterval: now...end, countsDown: true)
        .multilineTextAlignment(.trailing)
        .foregroundColor(end.timeIntervalSince(now) <= 15 ? dangerRed : .white.opacity(0.7))
    }
  }
}

private struct Actions: View {
  let context: ActivityViewContext<ApprovalActivityAttributes>

  var body: some View {
    let s = context.state
    let open = s.denied != true && !context.isStale && s.expiry > Date()
    if open {
      HStack(spacing: 10) {
        Link(destination: denyURL(context.attributes.approvalId)) {
          Text(L("la_deny"))
            .font(.system(size: 14, weight: .semibold))
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
            .foregroundColor(dangerRed)
            .background(Capsule().fill(Color.white.opacity(0.14)))
        }

        Link(destination: reviewURL(context.attributes.approvalId)) {
          Text(L("la_review"))
            .font(.system(size: 14, weight: .semibold))
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
            .foregroundColor(.black)
            .background(Capsule().fill(Color.white))
        }
      }
    }
  }
}
