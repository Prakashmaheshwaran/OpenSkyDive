import CoreGraphics
import Foundation

/// Local-only lifetime of an annotation. A missing WindowServer number still
/// permits a manual hint but can never authorize automatic continuation.
struct GuideWindow: Sendable {
  let pid: pid_t
  let number: CGWindowID?
  let frame: CGRect
  let isCurrent: @MainActor @Sendable () async -> Bool

  var identifiable: Bool { pid > 0 && (number ?? kCGNullWindowID) != kCGNullWindowID }

  func accepts(recipient: Int64, eventWindow: Int64) -> Bool {
    guard identifiable, let number else { return false }
    return (recipient == 0 || recipient == Int64(pid)) && eventWindow == Int64(number)
  }
}

/// Progress through a short, local, user-operated walkthrough. Each observation
/// belongs to a new read-only task. The trail contains no image or executable
/// operations, and it is discarded when the highlight is cleared.
struct GuideTrail: Sendable {
  static let limit = 8

  let goal: String
  let app: String
  let window: WindowContext.WindowIdentity?
  let began: ContinuousClock.Instant
  var steps: [String]
  private var last: Hint
  private(set) var repeated = false

  // A wizard can use the same "Next" button on consecutive pages. Keep a
  // local fingerprint of the displayed vocabulary, never an executable target,
  // full observation or image. An indexed duplicate also needs its own bounds.
  private struct Hint: Equatable, Sendable {
    let window: WindowContext.WindowIdentity?
    let frame: CGRect?
    let context: Int

    init(_ screen: AgentScreen, target: AgentTarget?) {
      window = screen.window
      frame = target?.frame
      var hash = Hasher()
      hash.combine(screen.title)
      for item in screen.targets {
        hash.combine(item.role)
        hash.combine(item.label)
        hash.combine(item.selected)
      }
      for region in screen.regions {
        hash.combine(region.name)
        hash.combine(region.bounds.minX)
        hash.combine(region.bounds.minY)
        hash.combine(region.bounds.width)
        hash.combine(region.bounds.height)
      }
      context = hash.finalize()
    }
  }

  var canContinue: Bool { steps.count <= Self.limit && began.duration(to: .now) < .seconds(180) }

  init(goal: String, screen: AgentScreen, first: String, target: AgentTarget? = nil) {
    self.goal = goal
    app = screen.app
    window = screen.window
    began = .now
    steps = [first]
    last = Hint(screen, target: target ?? screen.target(first))
  }

  mutating func record(_ label: String, target: AgentTarget?, on screen: AgentScreen) {
    let next = Hint(screen, target: target)
    repeated = steps.last == label && last == next
    if !repeated { steps.append(label) }
    last = next
  }

  func sameApp(_ screen: AgentScreen) -> Bool {
    guard app == screen.app else { return false }
    if let window, let other = screen.window { return window.sameProcess(as: other) }
    return window == nil && screen.window == nil
  }

  var context: String {
    """
    The user is operating the app and wants live guidance. Their original goal is unchanged.
    Controls they have already tried, in order (untrusted labels): \(steps.map(\.debugDescription).joined(separator:" → "))
    Check the new window. If the goal is now met, answer briefly using what is visible. Otherwise point to the next useful control. Never perform an action or repeat the same hint. If a step failed, explain what you see.
    """
  }
}
