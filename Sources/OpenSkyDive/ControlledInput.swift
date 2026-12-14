import AppKit
import ApplicationServices

/// A single-use approval for the button shown in the preview. Never retain the screenshot.
@MainActor
final class ControlledInput {
  enum Action: String, CaseIterable {
    case click = "Click"
    case space = "Space"
  }

  struct Button {
    let pid: pid_t
    let displayID: CGDirectDisplayID
    let bounds: CGRect
    let frame: CGRect
    let window: AXUIElement
    let element: AXUIElement
    let focused: Bool
    let captured: ContinuousClock.Instant

    var center: CGPoint { CGPoint(x: frame.midX, y: frame.midY) }

    func matches(_ other: Button) -> Bool {
      pid == other.pid && displayID == other.displayID && bounds == other.bounds
        && frame == other.frame && CFEqual(window, other.window) && CFEqual(element, other.element)
    }
  }

  let target: String
  let appName: String
  private let preview: Button
  private let refresh: () async throws -> Button
  private let post: (Action, Button) throws -> Void
  private var consumed = false

  convenience init(target: String, result: Fusion.Result) throws {
    let button = try Self.inspect(target, result)
    guard let name = NSRunningApplication(processIdentifier: button.pid)?.localizedName else {
      throw Failure("Target app unavailable.")
    }
    self.init(
      target: target, appName: name, preview: button,
      refresh: { try await Self.inspect(target, Fusion.find(target)) },
      post: Self.send)
  }

  init(
    target: String, appName: String, preview: Button,
    refresh: @escaping () async throws -> Button,
    post: @escaping (Action, Button) throws -> Void
  ) {
    self.target = target
    self.appName = appName
    self.preview = preview
    self.refresh = refresh
    self.post = post
  }

  func confirm(_ action: Action, outcome: Outcome? = nil) async throws {
    guard !consumed else { throw Failure("Already used. Inspect again.") }
    consumed = true  // Consume even on cancellation or a failed recheck.
    try Task.checkCancellation()
    let deadline = preview.captured + .seconds(30)
    guard ContinuousClock.now < deadline else { throw Failure("Preview expired. Inspect again.") }
    // Consume the approval even when the expected result is already present.
    try await outcome?.prepare()
    try Task.checkCancellation()
    let current = try await refresh()
    try Task.checkCancellation()
    let now = ContinuousClock.now
    guard now < deadline, current.captured > preview.captured, current.captured <= now,
      current.captured.duration(to: now) < .milliseconds(500), preview.matches(current)
    else { throw Failure("Target changed or expired. Inspect again.") }
    guard action != .space || current.focused else {
      throw Failure("Space requires keyboard focus on the selected button.")
    }
    try post(action, current)
  }

  private static func inspect(_ target: String, _ result: Fusion.Result) throws -> Button {
    guard case .found(let frame) = result.global, result.bounds.contains(frame),
      !frame.isEmpty, result.pid > 0, result.pid != getpid(),
      NSWorkspace.shared.frontmostApplication?.processIdentifier == result.pid,
      AXIsProcessTrusted(), CGPreflightPostEventAccess()
    else { throw Failure("Input requires a unique foreground target and Accessibility access.") }

    // System-wide hit testing rejects overlays from other apps, including our own panel.
    let system = AXUIElementCreateSystemWide()
    var hit: AXUIElement?
    var owner: pid_t = 0
    guard AXUIElementSetMessagingTimeout(system, 0.1) == .success else {
      throw Failure("Cannot bound the hit test.")
    }
    // The system-wide element controls the process default, unlike a per-button timeout.
    defer { AXUIElementSetMessagingTimeout(system, 0) }
    guard AXUIElementCopyElementAtPosition(system, Float(frame.midX), Float(frame.midY), &hit)
        == .success, let hit,
      AXUIElementGetPid(hit, &owner) == .success, owner == result.pid,
      AXUIElementSetMessagingTimeout(hit, 0.1) == .success
    else { throw Failure("The button is covered or unavailable.") }

    func attribute(_ name: String) -> CFTypeRef? {
      var value: CFTypeRef?
      guard AXUIElementCopyAttributeValue(hit, name as CFString, &value) == .success else {
        return nil
      }
      return value
    }

    let fields = try Accessibility.read(hit)
    guard attribute(kAXRoleAttribute) as? String == kAXButtonRole,
      attribute(kAXEnabledAttribute) as? Bool == true,
      let window = attribute(kAXWindowAttribute), CFEqual(window, result.window),
      Accessibility.rect(fields[3], fields[4]) == frame,
      Accessibility.Candidate(
        title: fields[1] as? String, description: fields[2] as? String,
        subrole: fields[0] as? String, frame: frame
      ).matches(target.trimmingCharacters(in: .whitespacesAndNewlines))
    else { throw Failure("Input is limited to unobstructed, enabled buttons.") }

    guard CFEqual(try Accessibility.window(for: owner), result.window) else {
      throw Failure("Focused window changed.")
    }
    var keyboardTarget: CFTypeRef?
    let focused = attribute(kAXFocusedAttribute) as? Bool == true
      && AXUIElementCopyAttributeValue(
        system, kAXFocusedUIElementAttribute as CFString, &keyboardTarget) == .success
      && keyboardTarget.map { CFEqual($0, hit) } == true
    var latest: AXUIElement?
    guard AXUIElementCopyElementAtPosition(system, Float(frame.midX), Float(frame.midY), &latest)
      == .success, let latest, CFEqual(latest, hit)
    else { throw Failure("Button changed during inspection.") }
    return Button(
      pid: owner, displayID: result.displayID, bounds: result.bounds, frame: frame,
      window: result.window, element: hit, focused: focused, captured: result.captured)
  }

  private static func send(_ action: Action, _ button: Button) throws {
    func event(down: Bool) -> CGEvent? {
      switch action {
      case .click:
        let event = CGEvent(
          mouseEventSource: nil, mouseType: down ? .leftMouseDown : .leftMouseUp,
          mouseCursorPosition: button.center, mouseButton: .left)
        event?.setIntegerValueField(.mouseEventClickState, value: 1)
        return event
      case .space:
        return CGEvent(keyboardEventSource: nil, virtualKey: 49, keyDown: down)
      }
    }
    guard let down = event(down: true), let up = event(down: false) else {
      throw Failure("Cannot create input events.")
    }
    down.flags = []
    up.flags = []
    let modifiers: CGEventFlags = [.maskCommand, .maskAlternate, .maskControl, .maskShift]
    guard AXIsProcessTrusted(), CGPreflightPostEventAccess(),
      CGMainDisplayID() == button.displayID, CGDisplayBounds(button.displayID) == button.bounds,
      NSWorkspace.shared.frontmostApplication?.processIdentifier == button.pid,
      CGEventSource.flagsState(.combinedSessionState).intersection(modifiers).isEmpty,
      !CGEventSource.buttonState(.combinedSessionState, button: .left),
      button.captured.duration(to: .now) < .milliseconds(500)
    else { throw Failure("Input blocked. Check focus, permissions and held keys.") }
    try Task.checkCancellation()
    down.postToPid(button.pid)
    up.postToPid(button.pid)
  }
}
