import Cocoa
import FlutterMacOS
import SwiftUI

// MARK: - Agent approvals in the Mac's notch
//
// A borderless, non-activating panel around the camera notch (or hanging from the top centre
// on a display without one) that shows waiting AI-agent approval requests with Approve, Deny and
// the longer choices, whatever app is in front. Native code only draws and reports clicks: Dart
// (client/lib/features/agents/approval_island.dart) owns the queue, re-authenticates and
// answers. Everything goes over `com.liso.app/island`: `state` in, `action` out; words come
// from Dart too. Item titles and client names are the agent's own text: drawn as plain text,
// one line, never acted on.

/// One waiting request, as Dart sends it (IslandRequest.toJson).
struct IslandRequest: Identifiable, Equatable {
  let id: String
  let headline: String
  let subtitle: String
  let dangerous: Bool
  let expiresAt: Date
  let grantable: Bool
  let trust: [Int]
  let canPause: Bool
  let busy: Bool
  let error: String?
  /// The item, vault › folder and field, on one line.
  let item: String
  /// The agent's own words (not verified), and what the call will do.
  let reason: String
  let what: String
  /// `Profile "x" · tool`.
  let profileTool: String

  init?(_ d: [String: Any]) {
    guard let id = d["id"] as? String, let headline = d["headline"] as? String else { return nil }
    self.id = id
    self.headline = headline
    self.subtitle = d["subtitle"] as? String ?? ""
    self.dangerous = d["dangerous"] as? Bool ?? false
    let ms = (d["expires_at"] as? NSNumber)?.doubleValue ?? (Date().timeIntervalSince1970 * 1000 + 120_000)
    self.expiresAt = Date(timeIntervalSince1970: ms / 1000)
    self.grantable = d["grantable"] as? Bool ?? false
    self.trust = (d["trust"] as? [NSNumber] ?? []).map { $0.intValue }
    self.canPause = d["can_pause"] as? Bool ?? false
    self.busy = d["busy"] as? Bool ?? false
    self.error = (d["error"] as? String).flatMap { $0.isEmpty ? nil : $0 }
    self.item = d["item"] as? String ?? ""
    self.reason = d["reason"] as? String ?? ""
    self.what = d["what"] as? String ?? ""
    self.profileTool = d["profile_tool"] as? String ?? ""
  }

  var hasActions: Bool { grantable || !trust.isEmpty || canPause }
  var hasMore: Bool { hasActions || !what.isEmpty || !profileTool.isEmpty }

  /// Row height, closed and open (the panel is sized from these; the view uses the same).
  var height: CGFloat {
    ApprovalIslandController.rowHeight + (item.isEmpty ? 0 : 18) + (reason.isEmpty ? 0 : 46)
  }

  var moreHeight: CGFloat {
    (what.isEmpty ? 0 : 62) + (profileTool.isEmpty ? 0 : 20) + (hasActions ? ApprovalIslandController.moreHeight : 0)
  }
}

enum IslandMode: Equatable {
  /// Nothing waiting: the shape sits behind the notch, or the panel is off screen.
  case hidden
  /// Something waits: the notch widens a little on each side.
  case compact
  /// The requests with their buttons: on a new request, a click or hover.
  case open
}

final class IslandModel: ObservableObject {
  @Published var requests: [IslandRequest] = []
  @Published var labels: [String: String] = [:]
  @Published var mode: IslandMode = .hidden
  /// The black shape's size; the panel's frame follows it.
  @Published var shape = CGSize(width: 0, height: 0)
  @Published var notchWidth: CGFloat = 0
  @Published var notchHeight: CGFloat = 32
  /// The request whose longer choices (15 min, trust, pause) are showing.
  @Published var expanded: String?

  func label(_ key: String) -> String { labels[key] ?? "" }
}

/// The notch's place on a screen. A display without one gets the same shape hanging from the
/// top centre, as tall as the menu bar.
struct IslandGeometry {
  let midX: CGFloat
  let top: CGFloat
  let width: CGFloat
  let height: CGFloat
  let hasNotch: Bool

  static func current() -> IslandGeometry? {
    let notched = NSScreen.screens.first { $0.safeAreaInsets.top > 0 }
    guard let screen = notched ?? NSScreen.main ?? NSScreen.screens.first else { return nil }
    let frame = screen.frame
    if screen.safeAreaInsets.top > 0, let left = screen.auxiliaryTopLeftArea, let right = screen.auxiliaryTopRightArea {
      let minX = frame.minX + left.width
      let maxX = frame.maxX - right.width
      return IslandGeometry(midX: (minX + maxX) / 2, top: frame.maxY, width: max(0, maxX - minX), height: screen.safeAreaInsets.top, hasNotch: true)
    }
    return IslandGeometry(midX: frame.midX, top: frame.maxY, width: 0, height: max(24, NSStatusBar.system.thickness), hasNotch: false)
  }
}

final class IslandPanel: NSPanel {
  init() {
    super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    isFloatingPanel = true
    // One level above the menu bar, on every Space and over full-screen apps.
    level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 1)
    collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
    backgroundColor = .clear
    isOpaque = false
    hasShadow = false
    hidesOnDeactivate = false
    isMovable = false
    isReleasedWhenClosed = false
    becomesKeyOnlyIfNeeded = true
    // Cmd+H hides Liso's window, not a request that is waiting.
    canHide = false
    // Left out of screenshots and screen recordings.
    sharingType = .none
    title = ""
    isExcludedFromWindowsMenu = true
  }

  override var canBecomeKey: Bool { false }
  override var canBecomeMain: Bool { false }
}

/// Takes the first click, so a button works without the panel being key; reports the pointer.
final class IslandHostingView<Content: View>: NSHostingView<Content> {
  var onHover: ((Bool) -> Void)?
  private var area: NSTrackingArea?

  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let area = area { removeTrackingArea(area) }
    let a = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil)
    addTrackingArea(a)
    area = a
  }

  override func mouseEntered(with event: NSEvent) { onHover?(true) }
  override func mouseExited(with event: NSEvent) { onHover?(false) }
}

final class ApprovalIslandController: NSObject {
  static let shared = ApprovalIslandController()

  static let hoverDelay = 0.3
  static let settle = 0.4
  static let wing: CGFloat = 64
  static let width: CGFloat = 500
  static let rowHeight: CGFloat = 96
  static let moreHeight: CGFloat = 40
  static let maxRows = 3

  let model = IslandModel()
  private var channel: FlutterMethodChannel?
  private var panel: IslandPanel?
  private var seen = Set<String>()
  private var autoOpened = false
  private var hovering = false
  private var hoverWork: DispatchWorkItem?
  private var shrinkWork: DispatchWorkItem?
  private var monitors: [Any] = []

  func attach(_ messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(name: "com.liso.app/island", binaryMessenger: messenger)
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self = self else { return result(nil) }
      switch call.method {
      case "state":
        self.apply(call.arguments as? [String: Any] ?? [:])
        // Whether the island can show on this Mac, so Dart skips the notification and window.
        result(IslandGeometry.current() != nil)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
    self.channel = channel
    DispatchQueue.main.async {
      self.installMonitors()
      NotificationCenter.default.addObserver(self, selector: #selector(self.screensChanged), name: NSApplication.didChangeScreenParametersNotification, object: nil)
    }
  }

  // MARK: Actions

  private func send(_ kind: String, _ args: [String: Any] = [:]) {
    var payload = args
    payload["kind"] = kind
    channel?.invokeMethod("action", arguments: payload)
  }

  func approve(_ r: IslandRequest, grant: Bool = false, trust: Int = 0) {
    model.expanded = nil
    send("answer", ["id": r.id, "decision": "approve", "grant": grant, "trust": trust])
  }

  func deny(_ r: IslandRequest, pause: Bool = false) {
    model.expanded = nil
    send("answer", ["id": r.id, "decision": "deny", "pause": pause])
  }

  func toggleMore(_ r: IslandRequest) {
    model.expanded = model.expanded == r.id ? nil : r.id
    if model.mode == .open { setMode(.open) }
  }

  func openApp(_ r: IslandRequest?) {
    closeList()
    let window = NSApp.windows.first { $0 is MainFlutterWindow }
    if let window = window {
      if window.isMiniaturized { window.deminiaturize(nil) }
      window.makeKeyAndOrderFront(nil)
    }
    NSApp.activate(ignoringOtherApps: true)
    send("open", ["id": r?.id ?? ""])
  }

  func clicked() {
    hoverWork?.cancel()
    if model.mode == .open { closeList() } else if !model.requests.isEmpty { setMode(.open) }
  }

  // MARK: State

  private func apply(_ state: [String: Any]) {
    let requests = (state["requests"] as? [Any] ?? []).compactMap { ($0 as? [String: Any]).flatMap(IslandRequest.init) }
    if let labels = state["labels"] as? [String: String] { model.labels = labels }
    let fresh = requests.filter { !seen.contains($0.id) }
    seen = Set(requests.map { $0.id }).union(seen.filter { id in requests.contains { $0.id == id } })
    model.requests = requests
    if let e = model.expanded, !requests.contains(where: { $0.id == e }) { model.expanded = nil }
    if requests.isEmpty {
      autoOpened = false
      setMode(.hidden)
      return
    }
    // A new request opens the notch by itself unless Liso's window is in front (its sheet asks
    // there).
    let mainInFront = NSApp.isActive && (NSApp.windows.first { $0 is MainFlutterWindow }?.isVisible ?? false)
    if !fresh.isEmpty, !mainInFront {
      autoOpened = true
      setMode(.open)
      return
    }
    setMode(model.mode == .open ? .open : .compact)
  }

  private func closeList() {
    autoOpened = false
    hoverWork?.cancel()
    model.expanded = nil
    if model.mode == .open { setMode(model.requests.isEmpty ? .hidden : .compact) }
  }

  // MARK: Hover, clicks elsewhere

  private func hover(_ inside: Bool) {
    hovering = inside
    hoverWork?.cancel()
    if inside {
      guard model.mode == .compact else { return }
      let work = DispatchWorkItem { [weak self] in
        guard let self = self, self.hovering, self.model.mode == .compact else { return }
        self.setMode(.open)
      }
      hoverWork = work
      DispatchQueue.main.asyncAfter(deadline: .now() + Self.hoverDelay, execute: work)
    } else if model.mode == .open, !autoOpened {
      // Opened by hover: a short grace, then back. Opened by a new request: it stays until
      // answered, a click elsewhere or Esc.
      let work = DispatchWorkItem { [weak self] in
        guard let self = self, !self.hovering, !self.autoOpened else { return }
        self.closeList()
      }
      hoverWork = work
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: work)
    }
  }

  private func installMonitors() {
    // A click anywhere else folds the list back. Mouse monitors need no permission.
    if let m = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown], handler: { [weak self] _ in
      self?.closeList()
    }) { monitors.append(m) }
    if let m = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .keyDown], handler: { [weak self] event in
      guard let self = self else { return event }
      if event.type == .keyDown {
        if event.keyCode == 53, self.model.mode == .open { self.closeList() }
      } else if event.window !== self.panel {
        self.closeList()
      }
      return event
    }) { monitors.append(m) }
  }

  @objc private func screensChanged() {
    setMode(model.mode)
  }

  // MARK: Layout

  private func size(for mode: IslandMode, _ g: IslandGeometry) -> CGSize {
    let compactWidth = g.width + 2 * Self.wing
    switch mode {
    case .hidden:
      return CGSize(width: g.width, height: g.height)
    case .compact:
      return CGSize(width: compactWidth, height: g.height)
    case .open:
      let shown = model.requests.prefix(Self.maxRows)
      let rows = shown.reduce(CGFloat(0)) { $0 + $1.height + (model.expanded == $1.id ? $1.moreHeight : 0) }
      let extra: CGFloat = model.requests.count > Self.maxRows ? 22 : 0
      return CGSize(width: max(compactWidth, Self.width), height: g.height + rows + extra + 8)
    }
  }

  /// At rest the panel stays behind a real notch (black on black). Without a notch there is
  /// nothing to rest behind, and it leaves the screen.
  private func rests(_ g: IslandGeometry) -> Bool { g.hasNotch }

  private func frame(_ size: CGSize, _ g: IslandGeometry) -> NSRect {
    NSRect(x: (g.midX - size.width / 2).rounded(), y: g.top - size.height, width: size.width, height: size.height)
  }

  private func ensurePanel() -> IslandPanel {
    if let panel = panel { return panel }
    let panel = IslandPanel()
    let view = IslandHostingView(rootView: IslandView(model: model, controller: self))
    view.onHover = { [weak self] inside in self?.hover(inside) }
    panel.contentView = view
    self.panel = panel
    return panel
  }

  /// Moves to [mode]. The panel grows at once and the shape springs out inside it; it shrinks
  /// after the shape has sprung back, so nothing outside the shape swallows a menu bar click.
  private func setMode(_ mode: IslandMode) {
    guard let g = IslandGeometry.current() else { return }
    model.mode = mode
    model.notchWidth = g.width
    model.notchHeight = g.height
    let target = size(for: mode, g)
    if mode == .hidden && self.panel == nil { return }
    let panel = ensurePanel()
    shrinkWork?.cancel()
    if mode == .hidden {
      guard panel.isVisible else { return }
      model.shape = target
      let work = DispatchWorkItem { [weak self] in
        guard let self = self, self.model.mode == .hidden else { return }
        // Nothing waits: no panel on screen at all (not even behind the notch).
        panel.orderOut(nil)
      }
      shrinkWork = work
      DispatchQueue.main.asyncAfter(deadline: .now() + Self.settle, execute: work)
      return
    }
    if !panel.isVisible {
      model.shape = CGSize(width: g.width, height: g.height)
      panel.setFrame(frame(CGSize(width: max(target.width, g.width), height: target.height), g), display: false)
      panel.orderFrontRegardless()
    } else {
      let grown = CGSize(width: max(target.width, model.shape.width), height: max(target.height, model.shape.height))
      panel.setFrame(frame(grown, g), display: true)
    }
    DispatchQueue.main.async { self.model.shape = target }
    let work = DispatchWorkItem { [weak self] in
      guard let self = self, self.model.mode == mode else { return }
      panel.setFrame(self.frame(target, g), display: true)
    }
    shrinkWork = work
    DispatchQueue.main.asyncAfter(deadline: .now() + Self.settle, execute: work)
  }
}

// MARK: - Views

struct IslandShape: Shape {
  var radius: CGFloat
  var animatableData: CGFloat {
    get { radius }
    set { radius = newValue }
  }

  func path(in rect: CGRect) -> Path {
    let r = min(radius, rect.height / 2, rect.width / 2)
    var p = Path()
    p.move(to: CGPoint(x: rect.minX, y: rect.minY))
    p.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
    p.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - r))
    p.addQuadCurve(to: CGPoint(x: rect.maxX - r, y: rect.maxY), control: CGPoint(x: rect.maxX, y: rect.maxY))
    p.addLine(to: CGPoint(x: rect.minX + r, y: rect.maxY))
    p.addQuadCurve(to: CGPoint(x: rect.minX, y: rect.maxY - r), control: CGPoint(x: rect.minX, y: rect.maxY))
    p.closeSubpath()
    return p
  }
}

private let lisoAccent = Color(red: 1.0, green: 0.62, blue: 0.24)
private let dangerRed = Color(red: 1.0, green: 0.45, blue: 0.42)

struct IslandPill: View {
  let title: String
  var symbol: String?
  var prominent = false
  var destructive = false
  var disabled = false
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      HStack(spacing: 4) {
        if let symbol = symbol { Image(systemName: symbol).font(.system(size: 10, weight: .bold)) }
        if !title.isEmpty { Text(title).font(.system(size: 12, weight: .semibold)).lineLimit(1).fixedSize() }
      }
      .padding(.horizontal, title.isEmpty ? 8 : 12)
      .padding(.vertical, 6)
      .background(Capsule().fill(prominent ? (destructive ? dangerRed : Color.white) : Color.white.opacity(0.14)))
      .foregroundColor(prominent ? .black : (destructive ? dangerRed : .white))
      .contentShape(Capsule())
    }
    .buttonStyle(.plain)
    .disabled(disabled)
    .opacity(disabled ? 0.45 : 1)
  }
}

/// Time left, red in the last 15 seconds.
struct IslandCountdown: View {
  let until: Date
  var body: some View {
    TimelineView(.periodic(from: .now, by: 1)) { ctx in
      let left = max(0, Int(until.timeIntervalSince(ctx.date).rounded(.up)))
      Text(String(format: "%d:%02d", left / 60, left % 60))
        .font(.system(size: 11, weight: .semibold).monospacedDigit())
        .foregroundColor(left <= 15 ? dangerRed : .white.opacity(0.6))
    }
  }
}

struct IslandRow: View {
  let request: IslandRequest
  @ObservedObject var model: IslandModel
  let controller: ApprovalIslandController

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack(alignment: .top, spacing: 10) {
        ZStack {
          Circle().fill(request.dangerous ? dangerRed.opacity(0.22) : lisoAccent.opacity(0.22))
          Image(systemName: request.dangerous ? "exclamationmark.shield.fill" : "lock.shield.fill")
            .font(.system(size: 14, weight: .semibold))
            .foregroundColor(request.dangerous ? dangerRed : lisoAccent)
        }
        .frame(width: 30, height: 30)
        VStack(alignment: .leading, spacing: 2) {
          Text(request.headline)
            .font(.system(size: 13, weight: .semibold))
            .foregroundColor(.white)
            .lineLimit(1)
            .truncationMode(.tail)
          if let error = request.error {
            Text(error).font(.system(size: 11)).foregroundColor(dangerRed).lineLimit(1)
          } else if !request.subtitle.isEmpty {
            Text(request.subtitle).font(.system(size: 11)).foregroundColor(.white.opacity(0.65)).lineLimit(1).truncationMode(.middle)
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .onTapGesture { controller.openApp(request) }
        IslandCountdown(until: request.expiresAt)
      }
      if !request.item.isEmpty {
        HStack(spacing: 6) {
          Image(systemName: "key.fill").font(.system(size: 9, weight: .semibold)).foregroundColor(.white.opacity(0.5))
          Text(request.item).font(.system(size: 11, weight: .medium)).foregroundColor(.white.opacity(0.85))
            .lineLimit(1).truncationMode(.middle)
        }
        .padding(.leading, 40)
        .frame(height: 10)
      }
      if !request.reason.isEmpty {
        VStack(alignment: .leading, spacing: 2) {
          Text(model.label("reason_label")).font(.system(size: 10, weight: .semibold)).foregroundColor(.white.opacity(0.45))
          Text("\u{201C}\(request.reason)\u{201D}").font(.system(size: 11).italic()).foregroundColor(.white.opacity(0.85))
            .lineLimit(2).truncationMode(.tail).fixedSize(horizontal: false, vertical: true)
            .help(request.reason)
        }
        .padding(.horizontal, 10).padding(.vertical, 5)
        .frame(maxWidth: .infinity, maxHeight: 38, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.white.opacity(0.07)))
        .padding(.leading, 40)
      }
      HStack(spacing: 6) {
        if request.hasMore {
          IslandPill(title: "", symbol: model.expanded == request.id ? "chevron.up" : "ellipsis", disabled: request.busy) {
            controller.toggleMore(request)
          }
          .help(model.label("more"))
        }
        IslandPill(title: model.label("open"), disabled: request.busy) { controller.openApp(request) }
        Spacer(minLength: 0)
        IslandPill(title: model.label("deny"), destructive: true, disabled: request.busy) { controller.deny(request) }
        IslandPill(title: model.label("approve"), prominent: true, destructive: request.dangerous, disabled: request.busy) {
          controller.approve(request)
        }
      }
      if model.expanded == request.id && !request.what.isEmpty {
        VStack(alignment: .leading, spacing: 2) {
          Text(model.label("what_label")).font(.system(size: 10, weight: .semibold)).foregroundColor(.white.opacity(0.45))
          Text(request.what).font(.system(size: 11, design: .monospaced)).foregroundColor(.white.opacity(0.85))
            .lineLimit(3).truncationMode(.tail).textSelection(.enabled)
        }
        .padding(.horizontal, 10).padding(.vertical, 5)
        .frame(maxWidth: .infinity, maxHeight: 54, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.white.opacity(0.07)))
        .padding(.leading, 40)
      }
      if model.expanded == request.id && !request.profileTool.isEmpty {
        Text(request.profileTool).font(.system(size: 10)).foregroundColor(.white.opacity(0.5))
          .lineLimit(1).truncationMode(.middle)
          .padding(.leading, 40)
          .frame(height: 12)
      }
      if model.expanded == request.id && request.hasActions {
        ScrollView(.horizontal, showsIndicators: false) {
          HStack(spacing: 6) {
            if request.grantable {
              IslandPill(title: model.label("approve_for"), disabled: request.busy) { controller.approve(request, grant: true) }
            }
            ForEach(request.trust, id: \.self) { secs in
              IslandPill(title: model.label("trust_\(secs)"), symbol: "checkmark.shield", disabled: request.busy) {
                controller.approve(request, trust: secs)
              }
            }
            if request.canPause {
              IslandPill(title: model.label("deny_pause"), symbol: "pause.fill", destructive: true, disabled: request.busy) {
                controller.deny(request, pause: true)
              }
            }
          }
        }
        .frame(height: ApprovalIslandController.moreHeight - 8)
      }
    }
    .padding(.horizontal, 14)
    .padding(.vertical, 10)
    .frame(
      height: request.height + (model.expanded == request.id ? request.moreHeight : 0),
      alignment: .top
    )
    .accessibilityElement(children: .contain)
    .accessibilityLabel(request.headline)
  }
}

struct IslandView: View {
  @ObservedObject var model: IslandModel
  let controller: ApprovalIslandController
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    VStack(spacing: 0) {
      ZStack(alignment: .top) {
        IslandShape(radius: model.mode == .open ? 20 : 10).fill(Color.black)
        content.clipped()
      }
      .frame(width: model.shape.width, height: model.shape.height)
      .contentShape(Rectangle())
      .onTapGesture { if model.mode != .open { controller.clicked() } }
      Spacer(minLength: 0)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    .animation(reduceMotion ? .easeInOut(duration: 0.2) : .spring(response: 0.36, dampingFraction: 0.82), value: model.shape)
  }

  @ViewBuilder private var content: some View {
    switch model.mode {
    case .hidden:
      EmptyView()
    case .compact:
      compact
    case .open:
      VStack(spacing: 0) {
        Color.clear.frame(height: model.notchHeight)
        ForEach(model.requests.prefix(ApprovalIslandController.maxRows)) { r in
          IslandRow(request: r, model: model, controller: controller)
        }
        if model.requests.count > ApprovalIslandController.maxRows {
          Text(model.label("more_waiting"))
            .font(.system(size: 11))
            .foregroundColor(.white.opacity(0.6))
            .frame(height: 18)
        }
      }
      .transition(.opacity)
    }
  }

  private var compact: some View {
    let lead = model.requests.first
    return HStack(spacing: 0) {
      HStack {
        Image(systemName: lead?.dangerous == true ? "exclamationmark.shield.fill" : "lock.shield.fill")
          .font(.system(size: 13, weight: .semibold))
          .foregroundColor(lead?.dangerous == true ? dangerRed : lisoAccent)
        Spacer(minLength: 0)
      }
      .padding(.leading, 12)
      .frame(width: ApprovalIslandController.wing)
      Color.clear.frame(width: model.notchWidth)
      HStack(spacing: 4) {
        Spacer(minLength: 0)
        if model.requests.count > 1 {
          Text("\(model.requests.count)")
            .font(.system(size: 11, weight: .bold))
            .foregroundColor(.black)
            .padding(.horizontal, 6)
            .background(Capsule().fill(lisoAccent))
        } else if let lead = lead {
          IslandCountdown(until: lead.expiresAt)
        }
      }
      .padding(.trailing, 12)
      .frame(width: ApprovalIslandController.wing)
    }
    .frame(height: model.notchHeight)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(lead?.headline ?? "Liso")
    .accessibilityAddTraits(.isButton)
    .accessibilityAction { controller.clicked() }
  }
}
